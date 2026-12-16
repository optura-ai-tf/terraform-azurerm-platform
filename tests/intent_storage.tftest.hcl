# Plans the Storage Blob Data Contributor grant the `intent` workload identity
# gets on the general storage account: added by default, skipped when the entry
# already declares it or the account is off, and never on other identities.
# Run: terraform test

mock_provider "azurerm" {
  mock_data "azurerm_client_config" {
    defaults = { tenant_id = "00000000-0000-0000-0000-000000000000", object_id = "00000000-0000-0000-0000-000000000001" }
  }
}
mock_provider "azapi" {}
mock_provider "azuread" {}
mock_provider "kubernetes" {}
mock_provider "kubectl" {}
mock_provider "helm" {}
mock_provider "random" {}
mock_provider "time" {}

# The grants and outputs embed these values, so they must be known at plan.
override_resource {
  target          = azapi_resource.litellm_code_execution_pool
  override_during = plan
  values = {
    id     = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test-dev/providers/Microsoft.App/sessionPools/codeexectestdev"
    output = { properties = { poolManagementEndpoint = "https://eastus2.dynamicsessions.io/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test-dev/sessionPools/codeexectestdev" } }
  }
}
override_resource {
  target          = azurerm_storage_container.litellm_code_execution
  override_during = plan
  values = {
    id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test-dev/providers/Microsoft.Storage/storageAccounts/testdevstorage/blobServices/default/containers/litellm-gateway"
  }
}
override_resource {
  target          = azurerm_storage_account.storage
  override_during = plan
  values = {
    id                    = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test-dev/providers/Microsoft.Storage/storageAccounts/testdevstorage"
    primary_blob_endpoint = "https://testdevstorage.blob.core.windows.net/"
  }
}
override_resource {
  target          = azurerm_cognitive_account.foundry
  override_during = plan
  values = {
    id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test-dev/providers/Microsoft.CognitiveServices/accounts/test-dev-foundry"
  }
}

variables {
  subscription_id    = "00000000-0000-0000-0000-000000000000"
  environment        = "dev"
  project_name       = "test"
  access_mode        = "vpn"
  enable_cmk         = false
  aks_admin_group_id = "00000000-0000-0000-0000-000000000002"
  foundry_enabled    = true
}

run "adds_storage_to_intent" {
  command = plan

  assert {
    condition     = azurerm_role_assignment.workload["intent:intent_storage"].role_definition_name == "Storage Blob Data Contributor"
    error_message = "intent gets Storage Blob Data Contributor"
  }
  assert {
    condition     = azurerm_role_assignment.workload["intent:intent_storage"].scope == "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test-dev/providers/Microsoft.Storage/storageAccounts/testdevstorage"
    error_message = "the grant is scoped to the general storage account"
  }
  assert {
    condition     = length([for k in keys(azurerm_role_assignment.workload) : k if endswith(k, ":intent_storage")]) == 1
    error_message = "only the intent identity gets the grant"
  }
}

run "omits_storage_without_account" {
  command = plan

  variables {
    storage_general_enabled = false
  }

  assert {
    condition     = !contains(keys(azurerm_role_assignment.workload), "intent:intent_storage")
    error_message = "no grant without the general storage account"
  }
}

run "skips_when_intent_declares_it" {
  command = plan

  variables {
    workload_identities = {
      intent = {
        namespaces      = ["core"]
        service_account = "intent"
        role_assignments = [
          { scope_ref = "foundry", role_definition_name = "__foundry_user__" },
          { scope_ref = "general_storage", role_definition_name = "Storage Blob Data Contributor" },
        ]
      }
    }
  }

  assert {
    condition     = toset([for k in keys(azurerm_role_assignment.workload) : k if startswith(k, "intent:")]) == toset(["intent:0", "intent:1"])
    error_message = "an entry that already declares the role gets no second assignment"
  }
}
