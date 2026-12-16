# Changelog

All notable changes to the Azure AKS platform module are documented here. This
module is versioned independently of the rest of the repository; tags are of the
form `azure/platform/vX.Y.Z`.

## Unreleased

## 2.2.0 — 2026-12-16

### Added

- **The `intent` workload identity can read and write the general storage
  account.** The `intent` entry of `workload_identities`, default or the
  caller's, gets `Storage Blob Data Contributor` on the account (role
  assignment `intent:intent_storage`). It is skipped when the entry already
  declares that role there, and when `storage_general_enabled = false`. Only a
  new role assignment is added; the identity and its `client_id` are unchanged.

## 2.1.1 — 2026-12-16

### Added

- `litellm_code_execution_enabled` (default `false`) builds the Azure side of
  the LiteLLM gateway's native code execution for Foundry Claude: an ACA
  dynamic sessions pool (`PythonLTS`, egress off, cooldown 600 s, at most
  `litellm_code_execution_max_sessions` sessions, default 100), a
  `litellm-gateway` container in the general storage account, and grants to
  the gateway's workload identity: `Azure ContainerApps Session Executor` on
  the pool, `Storage Blob Data Contributor` on the container, and
  Foundry User on the Foundry account (skipped when the identity's
  `workload_identities` entry already declares Foundry User on that account,
  as `intent` does). A `litellm-gateway` lifecycle rule deletes blob versions 1
  day after they are made; soft delete then keeps them for
  `storage_delete_retention_days`. Requires `foundry_enabled` and
  `storage_general_enabled`.
- `litellm_code_execution_workload_identities` (default `null`) names the
  `workload_identities` entries that get the grants, such as `["intent"]`
  where the gateway runs as Intent's `core/intent` ServiceAccount. Null
  grants to a `litellm` identity federated to `core/litellm`, made by the
  existing workload identity resources only while it is a target.
- `litellm_code_execution_location` (default `null`, so `region`) places the
  pool in a region that offers ACA dynamic sessions.
- `litellm_code_execution_expiration_days` (default `null`) also deletes live
  blobs under `litellm-gateway/` that many days after they are written. The
  general storage lifecycle policy now also exists when only this or the
  switch is set.
- `foundry_model_deployments` (default `{}`) makes Foundry model
  deployments, Claude included (`format = "Anthropic"` with
  `model_provider_data`). A deployment made in the portal must be imported
  first.
- Outputs `litellm_code_execution_pool_endpoint`,
  `litellm_code_execution_blob_container_url` and `foundry_endpoint`.

### Changed

- The module requires the `Azure/azapi` provider (`>= 2.5, < 3.0`), for the
  session pool and the model deployments, which `azurerm` cannot make. It
  uses the same `ARM_*` credentials as `azurerm`. Run
  `terraform init -upgrade`.

### Fixed

- `front_door`: the origin is now created enabled. Unset, Azure created it
  disabled and refused the route.

## 2.1.0 — 2026-12-08

### Added

- `front_door`: Azure Front Door (Standard) in front of the Application
  Gateway, for post-quantum TLS (X25519MLKEM768) to clients, which the
  Application Gateway does not offer. Front Door forwards over HTTPS to the
  gateway's public IP with the request's Host header. `rate_limit_rules` move
  the per-client-IP limits to the edge. `lock_origin` adds an NSG on the
  gateway subnet that allows only Front Door, and a WAF rule that requires
  this profile's `X-Azure-FDID`. Front Door access and WAF logs go to the
  `appgw_waf_logs` account when it is set. Outputs
  `front_door_endpoint_host_name` and `front_door_validation_tokens`.
  `lock_origin` needs `appgw_frontend_type = "public"` and the gateway WAF
  on and in Prevention mode. The gateway's certificates must renew with
  DNS-01, not HTTP-01.

## 2.0.3 — 2026-12-03

### Changed

- Node pools follow `kubernetes_version` (`orchestrator_version`). Before, a
  version change upgraded only the control plane. Pools already on the
  cluster's version plan no changes. Pools behind it (a `kubernetes_version`
  bump applied with 2.0.2 or earlier) upgrade on the first apply, which
  surges and drains their nodes.
- Node image updates (`node_os_upgrade_channel = "NodeImage"`, the AKS
  default) run only in a weekly window, Sunday 02:00-06:00 UTC. Before, AKS
  could reimage nodes at any time.

## 2.0.2 — 2026-11-26

Release as **2.0.2** (Version Bump workflow, `patch`). The new inputs are
optional and default to none, so existing workspaces plan no changes. The WAF
policy moves from `azurerm_web_application_firewall_policy.main[0]` to
`main["main"]`; a `moved` block keeps it in place.

### Added

- `appgw_waf_managed_rule_sets[].rule_overrides`: disable a single managed
  rule or change its action (`Log`, `AnomalyScoring`, `Block`). Use it for a
  rule that misfires on legitimate traffic and that an exclusion can't fix,
  such as a content type the application uses.
- `appgw_waf_path_policies`: extra WAF policies, each the main policy plus
  its own exclusions, for paths such as upload routes. Attach them with the
  AGIC `appgw.ingress.kubernetes.io/waf-policy-for-path` annotation. Output
  `application_gateway_waf_path_policy_ids`. The AGIC identity gets Network
  Contributor on each path policy so it can link it.

## 2.0.1 — 2026-11-25

Release as **2.0.1** (Version Bump workflow, `patch`). The new input is
optional and defaults to no exclusions, so existing workspaces plan no changes.

### Added

- `appgw_waf_exclusions`: request parts (headers, cookies or arguments, by
  name) that the managed rules skip, optionally only for some rule groups
  (`rule_groups`). Use it for false positives such as analytics cookies whose
  values look like SQL injection.

## 2.0.0 — 2026-11-25

Release as **2.0.0** (Version Bump workflow, `major`). Every new input is
optional and defaults to the 1.1.1 behaviour, so existing workspaces plan no
changes.

### Added

- `appgw_waf_managed_rule_sets`: the managed rule sets on the WAF policy,
  previously fixed at OWASP 3.2. Use it to run the Microsoft Default Rule Set
  and the Bot Manager rule set.
- `appgw_waf_rate_limit_rules`: per-client-IP rate limits by URI prefix.
- `appgw_waf_request_body_enforcement`: set `false` to stop the WAF rejecting
  bodies over its size limit when the application enforces its own.
- `appgw_waf_log_scrubbing_rules`: mask header or cookie values in WAF logs.
- `appgw_waf_logs`: send the WAF firewall log to a storage account created for
  it, with blobs deleted after `retention_days` and a Key Vault key when
  `enable_cmk` is on. Output
  `application_gateway_waf_logs_storage_name`.

## 1.1.1 — 2026-11-13

### Added

- **`max_pods_per_node`** sets the maximum pods per node on the system pool
  and every user pool. Defaults to `null`, which keeps the AKS default (250
  with overlay, 30 without), so existing pools plan no change. Changing it
  rotates every pool through its `temporary_name_for_rotation`.

### Changed

- **The Teleport agent runs the Enterprise image** (`teleport-ent-distroless`),
  since Optura's Teleport Cloud cluster is Enterprise. The chart's `enterprise`
  flag is set, and `teleport_agent_image` now sets the chart's `enterpriseImage`.
  If you mirror the agent image, mirror `teleport-ent-distroless` and point
  `teleport_agent_image` at it.
- **`teleport_version` defaults to `18.11.7`** (was `18.5.1`), matching the
  Teleport Cloud control plane. Agents must never be newer than it. Picks up
  the Kubernetes Access RBAC bypass fix from 18.10.7. The agent pod restarts
  on apply, so Teleport access to the cluster drops for about a minute.

## 1.1.0 — 2026-11-04

Release as **1.1.0** (Version Bump workflow, `minor`). Every new input is
optional and defaults to the 1.0.0 behaviour, so existing workspaces plan no
changes, with two exceptions: the upgrade channel under Changed and the
Foundry note under Fixed.

### Added

- `existing_private_endpoint_subnet_id`: a dedicated subnet for the ACR,
  Foundry, Key Vault, and storage private endpoints. Default: the AKS subnet.
- `log_analytics_workspace_id`: Container Insights on the AKS cluster. The
  module creates the data collection rule and its association. Set
  `log_analytics_workspace_location` when the workspace is in another region.
- `azure_policy_enabled`: the Azure Policy add-on (Gatekeeper).
- `appgw_ssl_policy`: App Gateway TLS policy (predefined or `CustomV2`).
- `storage_replication_type`, `storage_delete_retention_days`,
  `key_vault_soft_delete_retention_days`: replication and soft-delete retention,
  previously fixed at `LRS` and 7 days.
- Outputs `database_server_ids` and `foundry_account_id`, so callers can attach
  diagnostic settings to every resource.
- `private_dns_zones_managed_externally` and `existing_private_dns_zone_ids`:
  use central (hub) private DNS zones for blob, Key Vault, ACR, Foundry, and
  PostgreSQL. A null zone ID skips the zone group so central policy registers
  the record. The Foundry-only inputs still work.
- `postgresql_network_mode = "private_endpoint"`: PostgreSQL over a private
  endpoint with `privatelink.postgres.database.azure.com`, no delegated subnet.
  Default `vnet_integration`.
- `aks_private_dns_zone_id` and `aks_identity_id`: a customer-owned private
  API zone (or `"None"`), with a user-assigned control-plane identity.
  `aks_identity_principal_id` covers an identity in another subscription.

### Changed

- `aks_automatic_upgrade_channel` (default `"patch"`): AKS now applies patch
  releases automatically, weekly on Sunday 02:00–06:00 UTC. Existing clusters
  plan an in-place update. Set it to `null` to keep upgrades manual.
- `kubernetes_version` must be a minor version (for example `1.35`) while the
  channel is set. If you pin a patch version (for example `1.34.7`), drop the
  patch component or set `aks_automatic_upgrade_channel = null` before you
  upgrade, or the plan fails.

### Fixed

- A private endpoint whose DNS zone is external with no zone ID no longer
  loses the zone group that central (deploy-if-not-exists) policy adds: the
  next plan removed it and broke name resolution. These endpoints are now
  separate `*_policy_dns` resources with `ignore_changes` on the zone group.
  A Foundry workspace with `foundry_private_dns_managed_externally = true` and
  no zone ID recreates its private endpoint once (new IP). To avoid this, add
  a `moved` block in the root module before you upgrade:

  ```hcl
  moved {
    from = module.<name>.azurerm_private_endpoint.foundry[0]
    to   = module.<name>.azurerm_private_endpoint.foundry_policy_dns[0]
  }
  ```

  A matching `moved` block between `<resource>` and `<resource>_policy_dns`
  (same index or key) also avoids the recreation when you later switch a DNS
  zone entry between a zone ID and `null`.
- The `availability_zones` description no longer claims East US 2 has only
  zones 1 and 3. Zone restrictions are per VM size and subscription.

## 1.0.0 — 2026-10-30

### Breaking changes

Release as **1.0.0** (Version Bump workflow, `major`). A 0.x workspace that
upgrades without changes plans to destroy and recreate its AKS cluster, because
`private_cluster_enabled` and `pod_cidr` both force a new cluster. See
[Upgrading to 1.0.0](README.md#upgrading-to-100) for the settings that keep 0.x
behaviour.

- **Private by default**. Nothing the module creates is open to the
  internet unless the caller opts in:
  - AKS API: `private_cluster_enabled` defaults to `true`. Set `false` with
    `api_server_authorized_cidrs` for a public, CIDR-restricted API.
  - Storage (logging and general): private endpoints on,
    `storage_public_network_access_enabled = false`. A public App Gateway
    frontend must set storage public, or browser presigned uploads break; plan
    time validation enforces this.
  - Key Vault (CMK): firewall `Deny` with the `AzureServices` bypass, plus a
    private endpoint and `privatelink.vaultcore.azure.net`. Terraform must reach
    the vault through the endpoint or `key_vault_allowed_ip_ranges`.
  - ACR: public access off, private endpoint and `privatelink.azurecr.io`.
    `acr_allowed_ip_ranges` allow-lists a vendor CI that pushes (Premium only).
- **Azure CNI Overlay with Cilium by default**. New `pod_cidr`, default
  `100.64.0.0/16`: pods get IPs from a range that is never routed, so the VNet
  only holds nodes and endpoints. Overlay runs the Cilium dataplane and network
  policy. `pod_cidr = null` keeps the 0.x networking (no overlay, Azure
  dataplane).
- **`node_groups` replaces `system_node_pool` and `user_node_pools`**, in the
  same shape as the AWS module. The system pool is the `system` key;
  every other key is a user pool. Field renames: `min_count` → `min_size`,
  `max_count` → `max_size`, `os_disk_size_gb` → `disk_size`, and a fixed
  `node_count = N` becomes `min_size = N, max_size = N`. Every entry needs a
  `workload-type` label, including `system`. State addresses are unchanged, so
  nothing is recreated. A pool whose `min_size` equals `max_size` now runs at a
  fixed size instead of autoscaling, which updates in place.

### Added

- `aks_outbound_type`. `loadBalancer` (default) keeps the outbound-only
  public IP. `userDefinedRouting` sends egress through the AKS subnet's route
  table, e.g. to a hub firewall, and requires `create_vnet = false`.
- `network_data_plane`. `null` follows `pod_cidr`; `"azure"` keeps
  overlay without Cilium.
- Validations for `pod_cidr` (valid CIDR, no overlap with `service_cidr`, the
  module-created VNet, or a BYO VNet) and for the App Gateway subnet size
  (/24 or smaller with overlay).
- A module-created App Gateway subnet gets the
  `Microsoft.Network/applicationGateways` delegation when overlay is on or the
  frontend is private. BYO subnets must add it themselves.

### Changed

- **Default `kubernetes_version` is now `1.35`** (was `1.34`). A cluster that
  relies on the default upgrades in place on its next apply. Pin
  `kubernetes_version = "1.34"` to stay.
- `private_cluster_enabled` no longer requires `tfc_agent_enabled`. The
  in-cluster TFC agent can't bootstrap a private cluster; run Terraform from a
  host in the VNet instead.
- The CMK keys wait on `time_sleep.key_vault_ready` (admin role, private
  endpoint and DNS link) before creation. Existing keys are not replaced.
