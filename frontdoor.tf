# ===== Azure Front Door =====
# Front Door (Standard) terminates client TLS for front_door.custom_domains and
# forwards over HTTPS to the Application Gateway's public IP, keeping the
# request's Host header so AGIC's listeners and certificates still match.

locals {
  front_door_domains = var.front_door == null ? {} : { for h in var.front_door.custom_domains : h => replace(h, ".", "-") }
  front_door_locked  = var.front_door != null && try(var.front_door.lock_origin, false)
}

resource "azurerm_cdn_frontdoor_profile" "main" {
  count               = var.front_door != null ? 1 : 0
  name                = "afd-${local.name_prefix}"
  resource_group_name = azurerm_resource_group.main.name
  sku_name            = "Standard_AzureFrontDoor"

  tags = local.common_tags
}

resource "azurerm_cdn_frontdoor_endpoint" "main" {
  count                    = var.front_door != null ? 1 : 0
  name                     = "afd-${local.name_prefix}"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.main[0].id

  tags = local.common_tags
}

# One origin, so no health probe.
resource "azurerm_cdn_frontdoor_origin_group" "appgw" {
  count                    = var.front_door != null ? 1 : 0
  name                     = "appgw"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.main[0].id

  load_balancing {}
}

# No origin_host_header: Front Door sends the request's own Host and SNI, and
# checks the gateway's certificate against it. enabled has no provider default;
# unset, Azure creates the origin disabled and the route is refused.
resource "azurerm_cdn_frontdoor_origin" "appgw" {
  count                          = var.front_door != null ? 1 : 0
  name                           = "appgw"
  cdn_frontdoor_origin_group_id  = azurerm_cdn_frontdoor_origin_group.appgw[0].id
  host_name                      = one(azurerm_public_ip.appgw[*].ip_address)
  certificate_name_check_enabled = true
  enabled                        = true
}

# Validated by a TXT record at _dnsauth.<host> (output front_door_validation_tokens).
resource "azurerm_cdn_frontdoor_custom_domain" "main" {
  for_each                 = local.front_door_domains
  name                     = each.value
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.main[0].id
  host_name                = each.key

  tls {
    certificate_type = "ManagedCertificate"
    minimum_version  = "TLS12"
  }
}

resource "azurerm_cdn_frontdoor_route" "appgw" {
  count                           = var.front_door != null ? 1 : 0
  name                            = "appgw"
  cdn_frontdoor_endpoint_id       = azurerm_cdn_frontdoor_endpoint.main[0].id
  cdn_frontdoor_origin_group_id   = azurerm_cdn_frontdoor_origin_group.appgw[0].id
  cdn_frontdoor_origin_ids        = [azurerm_cdn_frontdoor_origin.appgw[0].id]
  cdn_frontdoor_custom_domain_ids = [for d in azurerm_cdn_frontdoor_custom_domain.main : d.id]

  patterns_to_match      = ["/*"]
  supported_protocols    = ["Http", "Https"]
  https_redirect_enabled = true
  forwarding_protocol    = "HttpsOnly"
  link_to_default_domain = false
}

resource "azurerm_cdn_frontdoor_custom_domain_association" "main" {
  for_each                       = local.front_door_domains
  cdn_frontdoor_custom_domain_id = azurerm_cdn_frontdoor_custom_domain.main[each.key].id
  cdn_frontdoor_route_ids        = [azurerm_cdn_frontdoor_route.appgw[0].id]
}

# Rate limits count per client IP here, at the edge. Behind Front Door the
# gateway's WAF sees Front Door's IPs instead.
resource "azurerm_cdn_frontdoor_firewall_policy" "main" {
  count               = var.front_door != null && length(try(var.front_door.rate_limit_rules, [])) > 0 ? 1 : 0
  name                = "afdwaf${var.project_name}${var.environment}"
  resource_group_name = azurerm_resource_group.main.name
  sku_name            = "Standard_AzureFrontDoor"
  mode                = "Prevention"

  # Rate limits only; body inspection is the gateway WAF's job.
  request_body_check_enabled = false

  dynamic "custom_rule" {
    for_each = var.front_door.rate_limit_rules
    content {
      name                           = custom_rule.value.name
      priority                       = custom_rule.value.priority
      type                           = "RateLimitRule"
      action                         = custom_rule.value.action
      rate_limit_duration_in_minutes = custom_rule.value.duration == "OneMin" ? 1 : 5
      rate_limit_threshold           = custom_rule.value.threshold

      match_condition {
        match_variable = "RequestUri"
        operator       = "RegEx"
        match_values   = ["^(https?://[^/]+)?${lower(custom_rule.value.path_prefix)}"]
        transforms     = ["UrlDecode", "Lowercase"]
      }
    }
  }

  tags = local.common_tags
}

resource "azurerm_cdn_frontdoor_security_policy" "main" {
  count                    = length(azurerm_cdn_frontdoor_firewall_policy.main)
  name                     = "waf"
  cdn_frontdoor_profile_id = azurerm_cdn_frontdoor_profile.main[0].id

  security_policies {
    firewall {
      cdn_frontdoor_firewall_policy_id = azurerm_cdn_frontdoor_firewall_policy.main[0].id

      association {
        patterns_to_match = ["/*"]

        dynamic "domain" {
          for_each = azurerm_cdn_frontdoor_custom_domain.main
          content {
            cdn_frontdoor_domain_id = domain.value.id
          }
        }
      }
    }
  }
}

# Client IPs for requests the gateway's WAF matched: its log shows Front Door's
# IP, so match the request in the Front Door access log.
resource "azurerm_monitor_diagnostic_setting" "front_door" {
  count              = var.front_door != null && var.appgw_waf_logs != null ? 1 : 0
  name               = "front-door-logs"
  target_resource_id = azurerm_cdn_frontdoor_profile.main[0].id
  storage_account_id = azurerm_storage_account.appgw_waf_logs[0].id

  enabled_log {
    category = "FrontDoorAccessLog"
  }

  enabled_log {
    category = "FrontDoorWebApplicationFirewallLog"
  }
}

# ===== Origin lock (front_door.lock_origin) =====
# Only Front Door reaches the gateway. AzureFrontDoor.Backend is every Front
# Door profile's range, so the WAF also requires this profile's X-Azure-FDID
# (custom rule in appgw.tf). The NSG's default rules still allow the VNet and
# the Azure load balancer and deny the rest of the internet.
resource "azurerm_network_security_group" "appgw" {
  count               = local.front_door_locked ? 1 : 0
  name                = "nsg-appgw-${local.name_prefix}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name

  security_rule {
    name                       = "AllowGatewayManager"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "65200-65535"
    source_address_prefix      = "GatewayManager"
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "AllowFrontDoor"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = "AzureFrontDoor.Backend"
    destination_address_prefix = "*"
  }

  tags = local.common_tags
}

resource "azurerm_subnet_network_security_group_association" "appgw" {
  count                     = local.front_door_locked ? 1 : 0
  subnet_id                 = local.appgw_subnet_id
  network_security_group_id = azurerm_network_security_group.appgw[0].id
}
