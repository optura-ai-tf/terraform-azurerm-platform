# User-assigned managed identity for Application Gateway
# Used by AGIC for managing Application Gateway configuration
resource "azurerm_user_assigned_identity" "appgw" {
  name                = "id-${local.resource_names.appgw}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name

  tags = local.common_tags
}

locals {
  appgw_public_enabled  = contains(["public", "both"], var.appgw_frontend_type)
  appgw_private_enabled = contains(["private", "both"], var.appgw_frontend_type)

  # Effective static private frontend IP: explicit value wins; otherwise, when
  # the module owns the subnet (create_vnet = true), derive host .10 of the
  # App Gateway subnet prefix. BYO-subnet callers must set it explicitly
  # (enforced by the appgw_private_ip_address validation).
  appgw_private_ip = (
    var.appgw_private_ip_address != null ? var.appgw_private_ip_address :
    var.create_vnet ? cidrhost(var.appgw_subnet_address_prefix, 10) : null
  )

  # Frontend IP configurations, built per appgw_frontend_type. The public
  # frontend keeps its original name ("appgw-frontend-ip") so existing public
  # deployments aren't replaced.
  appgw_frontends = concat(
    local.appgw_public_enabled ? [{
      name                 = "appgw-frontend-ip"
      public_ip_address_id = one(azurerm_public_ip.appgw[*].id)
      subnet_id            = null
      private_ip_address   = null
    }] : [],
    local.appgw_private_enabled ? [{
      name                 = "appgw-frontend-ip-private"
      public_ip_address_id = null
      subnet_id            = local.appgw_subnet_id
      private_ip_address   = local.appgw_private_ip
    }] : []
  )

  # The bootstrap listener binds to the public frontend when present, else the
  # private one. AGIC manages the real listeners at runtime.
  appgw_primary_frontend_name = local.appgw_public_enabled ? "appgw-frontend-ip" : "appgw-frontend-ip-private"

  # The one OWASP or Microsoft_DefaultRuleSet entry (enforced by validation).
  appgw_waf_core_rule_set = one([for s in var.appgw_waf_managed_rule_sets : s if contains(["OWASP", "Microsoft_DefaultRuleSet"], s.type)])

  # WAF policies by key: "main" is attached to the gateway, the others to
  # paths (AGIC waf-policy-for-path). Each path policy is the main policy
  # plus its own exclusions.
  appgw_waf_main_exclusions = [
    for e in var.appgw_waf_exclusions : {
      match_variable = e.match_variable
      operator       = e.operator
      selector       = e.selector
      rule_groups    = e.rule_groups
    }
  ]
  appgw_waf_policies = var.appgw_sku != "WAF_v2" ? {} : merge(
    { main = local.appgw_waf_main_exclusions },
    {
      for k, p in var.appgw_waf_path_policies : k => concat(local.appgw_waf_main_exclusions, [
        for e in p.exclusions : {
          match_variable = e.match_variable
          operator       = e.operator
          selector       = e.operator == "EqualsAny" ? "*" : e.selector
          rule_groups    = e.rule_groups
        }
      ])
    }
  )
}

# State migration: the public IP gained `count`, moving its address from
# azurerm_public_ip.appgw to azurerm_public_ip.appgw[0]. The moved block keeps
# existing public deployments in place (no destroy/recreate of the IP) when they
# set appgw_frontend_type = "public"; when the frontend is private (count = 0)
# Terraform removes it, which is the intended behaviour.
moved {
  from = azurerm_public_ip.appgw
  to   = azurerm_public_ip.appgw[0]
}

# Public IP for Application Gateway (only when the frontend exposes a public IP)
resource "azurerm_public_ip" "appgw" {
  count               = local.appgw_public_enabled ? 1 : 0
  name                = local.resource_names.appgw_pip
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = var.availability_zones

  tags = local.common_tags

  lifecycle {
    # Ignore zones changes to prevent replacement when availability zones are updated
    # The Public IP will retain its original zones, which is acceptable
    ignore_changes = [zones]
  }
}

moved {
  from = azurerm_web_application_firewall_policy.main[0]
  to   = azurerm_web_application_firewall_policy.main["main"]
}

# WAF policies (WAF_v2 SKU only)
resource "azurerm_web_application_firewall_policy" "main" {
  for_each            = local.appgw_waf_policies
  name                = each.key == "main" ? "wafpolicy-${var.environment}" : "wafpolicy-${var.environment}-${each.key}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name

  policy_settings {
    enabled                     = var.appgw_waf_enabled
    mode                        = var.appgw_waf_firewall_mode
    request_body_check          = true
    request_body_enforcement    = var.appgw_waf_request_body_enforcement
    file_upload_limit_in_mb     = 100
    max_request_body_size_in_kb = 128

    dynamic "log_scrubbing" {
      for_each = length(var.appgw_waf_log_scrubbing_rules) > 0 ? [1] : []
      content {
        dynamic "rule" {
          for_each = var.appgw_waf_log_scrubbing_rules
          content {
            match_variable          = rule.value.match_variable
            selector_match_operator = rule.value.selector == null ? "EqualsAny" : "Equals"
            selector                = rule.value.selector
          }
        }
      }
    }
  }

  dynamic "custom_rules" {
    for_each = local.front_door_locked ? [1] : []
    content {
      name      = "FrontDoorOnly"
      priority  = 1
      rule_type = "MatchRule"
      action    = "Block"

      match_conditions {
        match_variables {
          variable_name = "RequestHeaders"
          selector      = "X-Azure-FDID"
        }
        operator           = "Equal"
        negation_condition = true
        match_values       = [azurerm_cdn_frontdoor_profile.main[0].resource_guid]
      }
    }
  }

  dynamic "custom_rules" {
    for_each = var.appgw_waf_rate_limit_rules
    content {
      name                 = custom_rules.value.name
      priority             = custom_rules.value.priority
      rule_type            = "RateLimitRule"
      action               = custom_rules.value.action
      rate_limit_duration  = custom_rules.value.duration
      rate_limit_threshold = custom_rules.value.threshold
      group_rate_limit_by  = "ClientAddr"

      match_conditions {
        match_variables {
          variable_name = "RequestUri"
        }
        operator     = "BeginsWith"
        match_values = [lower(custom_rules.value.path_prefix)]
        transforms   = ["UrlDecode", "Lowercase"]
      }
    }
  }

  managed_rules {
    dynamic "exclusion" {
      for_each = each.value
      content {
        match_variable          = exclusion.value.match_variable
        selector_match_operator = exclusion.value.operator
        selector                = exclusion.value.selector

        dynamic "excluded_rule_set" {
          for_each = length(exclusion.value.rule_groups) > 0 ? [local.appgw_waf_core_rule_set] : []
          content {
            type    = excluded_rule_set.value.type
            version = excluded_rule_set.value.version

            dynamic "rule_group" {
              for_each = exclusion.value.rule_groups
              content {
                rule_group_name = rule_group.value.name
                excluded_rules  = rule_group.value.rules
              }
            }
          }
        }
      }
    }

    dynamic "managed_rule_set" {
      for_each = var.appgw_waf_managed_rule_sets
      content {
        type    = managed_rule_set.value.type
        version = managed_rule_set.value.version

        dynamic "rule_group_override" {
          for_each = { for g in distinct([for o in managed_rule_set.value.rule_overrides : o.group]) : g => [for o in managed_rule_set.value.rule_overrides : o if o.group == g] }
          content {
            rule_group_name = rule_group_override.key

            dynamic "rule" {
              for_each = rule_group_override.value
              content {
                id      = rule.value.id
                enabled = rule.value.action != "Disabled"
                action  = rule.value.action == "Disabled" ? null : rule.value.action
              }
            }
          }
        }
      }
    }
  }

  tags = local.common_tags
}

# ===== WAF logs =====
# A storage account that holds only the WAF firewall log, which records the
# requests a rule matched. Blobs are deleted after retention_days.

resource "azurerm_user_assigned_identity" "appgw_waf_logs_encryption" {
  count               = var.enable_cmk && var.appgw_waf_logs != null ? 1 : 0
  name                = "${var.project_name}${var.environment}-waf-logs-encryption"
  resource_group_name = azurerm_resource_group.main.name
  location            = var.region

  tags = merge(
    local.common_tags,
    {
      Purpose = "WAF logs encryption"
    }
  )
}

resource "azurerm_role_assignment" "kv_crypto_appgw_waf_logs" {
  count                = var.enable_cmk && var.appgw_waf_logs != null ? 1 : 0
  scope                = azurerm_key_vault.main[0].id
  role_definition_name = "Key Vault Crypto Service Encryption User"
  principal_id         = azurerm_user_assigned_identity.appgw_waf_logs_encryption[0].principal_id
}

resource "azurerm_storage_account" "appgw_waf_logs" {
  count = var.appgw_waf_logs != null ? 1 : 0

  name                            = var.appgw_waf_logs.storage_account_name
  resource_group_name             = azurerm_resource_group.main.name
  location                        = var.region
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false

  dynamic "identity" {
    for_each = var.enable_cmk ? [1] : []
    content {
      type = "UserAssigned"
      identity_ids = [
        azurerm_user_assigned_identity.appgw_waf_logs_encryption[0].id
      ]
    }
  }

  dynamic "customer_managed_key" {
    for_each = var.enable_cmk ? [1] : []
    content {
      key_vault_key_id          = azurerm_key_vault_key.appgw_waf_logs[0].id
      user_assigned_identity_id = azurerm_user_assigned_identity.appgw_waf_logs_encryption[0].id
    }
  }

  # Azure Monitor writes through the trusted-services bypass. Everything else
  # is denied unless its IP is listed.
  network_rules {
    default_action = "Deny"
    bypass         = ["AzureServices"]
    ip_rules       = var.appgw_waf_logs.allowed_ip_ranges
  }

  tags = merge(
    local.common_tags,
    {
      Name    = var.appgw_waf_logs.storage_account_name
      Purpose = "WAF logs"
    }
  )

  depends_on = [
    azurerm_role_assignment.kv_crypto_appgw_waf_logs
  ]
}

resource "azurerm_storage_management_policy" "appgw_waf_logs" {
  count = var.appgw_waf_logs != null ? 1 : 0

  storage_account_id = azurerm_storage_account.appgw_waf_logs[0].id

  rule {
    name    = "waf-logs-expiry"
    enabled = true

    # Azure Monitor writes resource logs as append blobs.
    filters {
      blob_types = ["appendBlob", "blockBlob"]
    }

    actions {
      base_blob {
        delete_after_days_since_modification_greater_than = var.appgw_waf_logs.retention_days
      }
    }
  }
}

resource "azurerm_monitor_diagnostic_setting" "appgw_waf" {
  count = var.appgw_waf_logs != null ? 1 : 0

  name               = "waf-logs"
  target_resource_id = azurerm_application_gateway.main.id
  storage_account_id = azurerm_storage_account.appgw_waf_logs[0].id

  enabled_log {
    category = "ApplicationGatewayFirewallLog"
  }
}

# Application Gateway
resource "azurerm_application_gateway" "main" {
  name                = local.resource_names.appgw
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  zones               = var.availability_zones

  # SKU configuration
  sku {
    name = var.appgw_sku
    tier = var.appgw_sku
  }

  # Autoscaling configuration
  autoscale_configuration {
    min_capacity = var.appgw_capacity_min
    max_capacity = var.appgw_capacity_max
  }

  # TLS policy; Azure default when null
  dynamic "ssl_policy" {
    for_each = var.appgw_ssl_policy != null ? [var.appgw_ssl_policy] : []
    content {
      policy_type          = ssl_policy.value.policy_type
      policy_name          = ssl_policy.value.policy_name
      min_protocol_version = ssl_policy.value.min_protocol_version
      cipher_suites        = ssl_policy.value.cipher_suites
    }
  }

  # Managed identity for AGIC integration
  identity {
    type = "UserAssigned"
    identity_ids = [
      azurerm_user_assigned_identity.appgw.id
    ]
  }

  # Gateway IP configuration
  gateway_ip_configuration {
    name      = "appgw-ip-config"
    subnet_id = local.appgw_subnet_id
  }

  # Frontend IP configuration(s) — public, private, or both per appgw_frontend_type
  dynamic "frontend_ip_configuration" {
    for_each = local.appgw_frontends
    content {
      name                          = frontend_ip_configuration.value.name
      public_ip_address_id          = frontend_ip_configuration.value.public_ip_address_id
      subnet_id                     = frontend_ip_configuration.value.subnet_id
      private_ip_address            = frontend_ip_configuration.value.private_ip_address
      private_ip_address_allocation = frontend_ip_configuration.value.private_ip_address != null ? "Static" : null
    }
  }

  # Frontend ports
  frontend_port {
    name = "http-port"
    port = 80
  }

  frontend_port {
    name = "https-port"
    port = 443
  }

  # Default backend pool (AGIC will manage actual pools)
  backend_address_pool {
    name = "default-backend-pool"
  }

  # Default backend HTTP settings (AGIC will manage actual settings)
  backend_http_settings {
    name                  = "default-http-settings"
    cookie_based_affinity = "Disabled"
    port                  = 80
    protocol              = "Http"
    request_timeout       = 20
  }

  # Default HTTP listener (AGIC will manage actual listeners). Bound to the
  # primary frontend at CREATE time. Because http_listener is in ignore_changes
  # below (AGIC owns listeners at runtime), this binding is NOT updated in place
  # if appgw_frontend_type later changes — a stale listener could reference a
  # removed frontend and fail the apply. Switching frontend type on an existing
  # gateway therefore requires a recreate (terraform apply -replace=...main).
  http_listener {
    name                           = "default-listener"
    frontend_ip_configuration_name = local.appgw_primary_frontend_name
    frontend_port_name             = "http-port"
    protocol                       = "Http"
  }

  # Default routing rule (low priority so AGIC rules take precedence)
  request_routing_rule {
    name                       = "default-routing-rule"
    rule_type                  = "Basic"
    http_listener_name         = "default-listener"
    backend_address_pool_name  = "default-backend-pool"
    backend_http_settings_name = "default-http-settings"
    priority                   = 10000
  }

  # Enable HTTP/2
  http2_enabled = var.appgw_enable_http2

  # WAF Policy (if WAF_v2)
  firewall_policy_id = var.appgw_sku == "WAF_v2" ? azurerm_web_application_firewall_policy.main["main"].id : null

  tags = local.common_tags

  lifecycle {
    # AGIC and cert-manager manage these resources dynamically
    ignore_changes = [
      backend_address_pool,
      backend_http_settings,
      frontend_port,
      http_listener,
      probe,
      request_routing_rule,
      url_path_map,
      redirect_configuration,
      ssl_certificate, # Managed by cert-manager via AGIC
      tags["ingress-for-aks-cluster-id"],
      tags["managed-by-k8s-ingress"]
    ]
  }
}
