# The grants merge into local.wi_entries targets (workload_identities plus the
# default `litellm` entry) in workload-identity.tf.

locals {
  # The gateway's OPTURA_CODE_EXECUTION_AZURE_BLOB_CONTAINER_URL container; the expiry rule uses it.
  litellm_code_execution_container = "litellm-gateway"

  litellm_code_execution_lifecycle_rule = var.litellm_code_execution_enabled || var.litellm_code_execution_expiration_days != null

  litellm_code_execution_targets = var.litellm_code_execution_enabled ? coalesce(var.litellm_code_execution_workload_identities, ["litellm"]) : []

  # String keys stay stable when an entry's own role_assignments list changes.
  litellm_code_execution_roles = var.litellm_code_execution_enabled ? {
    ce_pool = {
      scope                = azapi_resource.litellm_code_execution_pool[0].id
      role_definition_name = "Azure ContainerApps Session Executor"
      role_definition_id   = null
    }
    ce_blob = {
      scope                = azurerm_storage_container.litellm_code_execution[0].id
      role_definition_name = "Storage Blob Data Contributor"
      role_definition_id   = null
    }
    ce_foundry = {
      scope                = azurerm_cognitive_account.foundry[0].id
      role_definition_name = null
      role_definition_id   = local.wi_foundry_user_role_id
    }
  } : {}
}

# No private endpoint exists for a PythonLTS pool: the gateway reaches
# https://<region>.dynamicsessions.io through AKS egress, with an Entra token.
resource "azapi_resource" "litellm_code_execution_pool" {
  count     = var.litellm_code_execution_enabled ? 1 : 0
  type      = "Microsoft.App/sessionPools@2025-07-01"
  name      = "codeexec${var.project_name}${var.environment}"
  parent_id = azurerm_resource_group.main.id
  location  = coalesce(var.litellm_code_execution_location, var.region)

  body = {
    properties = {
      containerType      = "PythonLTS"
      poolManagementType = "Dynamic"
      dynamicPoolConfiguration = {
        lifecycleConfiguration = {
          lifecycleType           = "Timed"
          cooldownPeriodInSeconds = 600
        }
      }
      sessionNetworkConfiguration = {
        status = "EgressDisabled"
      }
      scaleConfiguration = {
        maxConcurrentSessions = var.litellm_code_execution_max_sessions
      }
    }
  }

  response_export_values = ["properties.poolManagementEndpoint"]

  tags = local.common_tags

  lifecycle {
    precondition {
      condition = alltrue([
        for k in local.litellm_code_execution_targets :
        local.wi_entries[k].requires == null || lookup(local.wi_scope_available, local.wi_entries[k].requires, false)
      ])
      error_message = "Each litellm_code_execution_workload_identities entry must have its workload_identities `requires` target on."
    }
  }
}
