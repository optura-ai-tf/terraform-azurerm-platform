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

run "off_by_default" {
  command = plan

  assert {
    condition     = length(azapi_resource.litellm_code_execution_pool) == 0 && length(azurerm_storage_container.litellm_code_execution) == 0
    error_message = "The switch is off: no pool and no container."
  }
  assert {
    condition     = !contains(keys(azurerm_user_assigned_identity.workload), "litellm")
    error_message = "The switch is off: no litellm identity."
  }
  assert {
    condition     = toset(keys(azurerm_role_assignment.workload)) == toset(["documents:0", "documents-processing:0", "documents-processing:1", "intent:0", "intent:intent_storage", "logging:0"])
    error_message = "The switch is off: role assignments must not change."
  }
  assert {
    condition     = output.litellm_code_execution_pool_endpoint == null && output.litellm_code_execution_blob_container_url == null
    error_message = "Outputs are null when the switch is off."
  }
}

run "general_storage_off_gates_identities" {
  command = plan

  variables {
    storage_general_enabled = false
  }

  assert {
    condition     = toset(keys(azurerm_user_assigned_identity.workload)) == toset(["logging", "intent"])
    error_message = "Without general storage only logging and intent survive the gate."
  }
}

run "location_needs_switch" {
  command = plan

  variables {
    litellm_code_execution_location = "swedencentral"
  }

  expect_failures = [var.litellm_code_execution_location]
}

run "foundry_endpoint_off" {
  command = plan

  variables {
    foundry_enabled = false
  }

  assert {
    condition     = output.foundry_endpoint == null
    error_message = "The Foundry endpoint is null without Foundry."
  }
}

run "litellm_identity_by_default" {
  command = plan

  variables {
    litellm_code_execution_enabled = true
  }

  assert {
    condition     = azurerm_federated_identity_credential.workload["litellm:core"].subject == "system:serviceaccount:core:litellm"
    error_message = "The litellm identity federates core/litellm."
  }
  assert {
    condition = (
      azurerm_role_assignment.workload["litellm:ce_pool"].role_definition_name == "Azure ContainerApps Session Executor" &&
      azurerm_role_assignment.workload["litellm:ce_pool"].scope == azapi_resource.litellm_code_execution_pool[0].id
    )
    error_message = "Session Executor on the pool."
  }
  assert {
    condition = (
      azurerm_role_assignment.workload["litellm:ce_blob"].role_definition_name == "Storage Blob Data Contributor" &&
      azurerm_role_assignment.workload["litellm:ce_blob"].scope == azurerm_storage_container.litellm_code_execution[0].id
    )
    error_message = "Storage Blob Data Contributor on the container only."
  }
  assert {
    condition = (
      endswith(azurerm_role_assignment.workload["litellm:ce_foundry"].role_definition_id, "/roleDefinitions/53ca6127-db72-4b80-b1b0-d745d6d5456d") &&
      azurerm_role_assignment.workload["litellm:ce_foundry"].scope == azurerm_cognitive_account.foundry[0].id
    )
    error_message = "Foundry User, by ID, on the Foundry account."
  }
  assert {
    condition     = !contains(keys(azurerm_role_assignment.workload), "intent:ce_pool")
    error_message = "intent gets no grant when the list is null."
  }
  assert {
    condition = (
      azapi_resource.litellm_code_execution_pool[0].name == "codeexectestdev" &&
      azapi_resource.litellm_code_execution_pool[0].location == "eastus2" &&
      azapi_resource.litellm_code_execution_pool[0].body.properties.containerType == "PythonLTS" &&
      azapi_resource.litellm_code_execution_pool[0].body.properties.poolManagementType == "Dynamic" &&
      azapi_resource.litellm_code_execution_pool[0].body.properties.sessionNetworkConfiguration.status == "EgressDisabled" &&
      azapi_resource.litellm_code_execution_pool[0].body.properties.dynamicPoolConfiguration.lifecycleConfiguration.lifecycleType == "Timed" &&
      azapi_resource.litellm_code_execution_pool[0].body.properties.dynamicPoolConfiguration.lifecycleConfiguration.cooldownPeriodInSeconds == 600 &&
      azapi_resource.litellm_code_execution_pool[0].body.properties.scaleConfiguration.maxConcurrentSessions == 100
    )
    error_message = "PythonLTS dynamic pool, egress off, cooldown 600, at most 100 sessions by default."
  }
  assert {
    condition     = azurerm_storage_container.litellm_code_execution[0].name == "litellm-gateway" && azurerm_storage_container.litellm_code_execution[0].container_access_type == "private"
    error_message = "A private litellm-gateway container."
  }
  assert {
    condition     = output.litellm_code_execution_pool_endpoint == "https://eastus2.dynamicsessions.io/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-test-dev/sessionPools/codeexectestdev"
    error_message = "The pool endpoint output is the pool's poolManagementEndpoint."
  }
  assert {
    condition     = output.litellm_code_execution_blob_container_url == "https://testdevstorage.blob.core.windows.net/litellm-gateway"
    error_message = "The container URL has no trailing slash."
  }
}

run "max_sessions" {
  command = plan

  variables {
    litellm_code_execution_enabled      = true
    litellm_code_execution_max_sessions = 600
  }

  assert {
    condition     = azapi_resource.litellm_code_execution_pool[0].body.properties.scaleConfiguration.maxConcurrentSessions == 600
    error_message = "litellm_code_execution_max_sessions sets the pool's session cap."
  }
}

run "pool_location" {
  command = plan

  variables {
    litellm_code_execution_enabled  = true
    litellm_code_execution_location = "swedencentral"
  }

  assert {
    condition     = azapi_resource.litellm_code_execution_pool[0].location == "swedencentral"
    error_message = "litellm_code_execution_location places the pool."
  }
}

run "max_sessions_range" {
  command = plan

  variables {
    litellm_code_execution_max_sessions = 601
  }

  expect_failures = [var.litellm_code_execution_max_sessions]
}

run "intent_identity" {
  command = plan

  variables {
    litellm_code_execution_enabled             = true
    litellm_code_execution_workload_identities = ["intent"]
  }

  assert {
    condition     = !contains(keys(azurerm_user_assigned_identity.workload), "litellm")
    error_message = "No litellm identity when the list names intent."
  }
  assert {
    condition     = endswith(azurerm_role_assignment.workload["intent:0"].role_definition_id, "/roleDefinitions/53ca6127-db72-4b80-b1b0-d745d6d5456d")
    error_message = "intent keeps Foundry User."
  }
  assert {
    condition = (
      azurerm_role_assignment.workload["intent:ce_pool"].role_definition_name == "Azure ContainerApps Session Executor" &&
      azurerm_role_assignment.workload["intent:ce_blob"].role_definition_name == "Storage Blob Data Contributor"
    )
    error_message = "intent gets the pool and blob grants."
  }
  assert {
    condition     = !contains(keys(azurerm_role_assignment.workload), "intent:ce_foundry")
    error_message = "intent already holds Foundry User: no duplicate assignment."
  }
  assert {
    condition     = !contains(keys(azurerm_role_assignment.workload), "documents:ce_pool")
    error_message = "Only named identities get the grants."
  }
}

run "foundry_user_by_id_not_duplicated" {
  command = plan

  variables {
    litellm_code_execution_enabled             = true
    litellm_code_execution_workload_identities = ["gw"]
    workload_identities = {
      gw = {
        namespaces      = ["core"]
        service_account = "gw"
        role_assignments = [{
          scope_ref          = "foundry"
          role_definition_id = "/subscriptions/00000000-0000-0000-0000-000000000000/providers/Microsoft.Authorization/roleDefinitions/53ca6127-db72-4b80-b1b0-d745d6d5456d"
        }]
      }
    }
  }

  assert {
    condition     = toset(keys(azurerm_role_assignment.workload)) == toset(["gw:0", "gw:ce_pool", "gw:ce_blob"])
    error_message = "An entry that sets Foundry User by ID on foundry gets no duplicate ce_foundry."
  }
}

run "foundry_user_by_raw_scope_not_duplicated" {
  command = plan

  variables {
    litellm_code_execution_enabled             = true
    litellm_code_execution_workload_identities = ["gw"]
    workload_identities = {
      gw = {
        namespaces      = ["core"]
        service_account = "gw"
        role_assignments = [{
          scope                = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/RG-TEST-DEV/providers/Microsoft.CognitiveServices/accounts/test-dev-foundry"
          role_definition_name = "Foundry User"
        }]
      }
    }
  }

  assert {
    condition     = toset(keys(azurerm_role_assignment.workload)) == toset(["gw:0", "gw:ce_pool", "gw:ce_blob"])
    error_message = "An entry that sets Foundry User on the account by raw scope gets no duplicate ce_foundry."
  }
}

run "expiration_rule_without_switch" {
  command = plan

  variables {
    litellm_code_execution_expiration_days = 30
  }

  assert {
    condition     = length(azurerm_storage_management_policy.storage[0].rule) == 1 && azurerm_storage_management_policy.storage[0].rule[0].name == "litellm-gateway"
    error_message = "The rule is added without the switch, and the default lifecycle rule stays off."
  }
  assert {
    condition = (
      azurerm_storage_management_policy.storage[0].rule[0].filters[0].prefix_match == toset(["litellm-gateway/"]) &&
      azurerm_storage_management_policy.storage[0].rule[0].actions[0].base_blob[0].delete_after_days_since_modification_greater_than == 30 &&
      azurerm_storage_management_policy.storage[0].rule[0].actions[0].version[0].delete_after_days_since_creation == 1
    )
    error_message = "Blobs under litellm-gateway/ expire after 30 days, versions after 1."
  }
}

run "versions_expire_with_switch" {
  command = plan

  variables {
    litellm_code_execution_enabled = true
  }

  assert {
    condition = (
      [for r in azurerm_storage_management_policy.storage[0].rule : r.name] == ["litellm-gateway"] &&
      azurerm_storage_management_policy.storage[0].rule[0].filters[0].prefix_match == toset(["litellm-gateway/"]) &&
      length(azurerm_storage_management_policy.storage[0].rule[0].actions[0].base_blob) == 0 &&
      azurerm_storage_management_policy.storage[0].rule[0].actions[0].version[0].delete_after_days_since_creation == 1
    )
    error_message = "With the switch on, versions under litellm-gateway/ go after 1 day and live blobs stay."
  }
}

run "expiration_rule_with_lifecycle" {
  command = plan

  variables {
    storage_general_lifecycle_enabled      = true
    litellm_code_execution_expiration_days = 7
  }

  assert {
    condition     = [for r in azurerm_storage_management_policy.storage[0].rule : r.name] == ["storage-lifecycle", "litellm-gateway"]
    error_message = "The existing rule stays first."
  }
  assert {
    condition = (
      azurerm_storage_management_policy.storage[0].rule[0].filters[0].prefix_match == toset(["data/"]) &&
      azurerm_storage_management_policy.storage[0].rule[0].actions[0].base_blob[0].tier_to_cool_after_days_since_modification_greater_than == 30 &&
      azurerm_storage_management_policy.storage[0].rule[0].actions[0].base_blob[0].delete_after_days_since_modification_greater_than == 90
    )
    error_message = "The existing rule keeps data/ only, cool after 30 days, delete after 90."
  }
}

run "no_policy_by_default" {
  command = plan

  assert {
    condition     = length(azurerm_storage_management_policy.storage) == 0
    error_message = "No policy without storage_general_lifecycle_enabled, the switch or the expiry."
  }
}

run "claude_deployment" {
  command = plan

  variables {
    foundry_model_deployments = {
      "claude-opus" = {
        model               = { format = "Anthropic", name = "claude-opus-4-5", version = "1" }
        sku                 = { name = "GlobalStandard", capacity = 50 }
        model_provider_data = { organization_name = "Client Ltd", country_code = "GB", industry = "technology" }
      }
      "gpt" = {
        model = { format = "OpenAI", name = "gpt-4o", version = "2024-11-20" }
      }
    }
  }

  assert {
    condition = (
      azapi_resource.foundry_deployment["claude-opus"].body.properties.model.format == "Anthropic" &&
      azapi_resource.foundry_deployment["claude-opus"].body.sku.capacity == 50 &&
      azapi_resource.foundry_deployment["claude-opus"].body.properties.modelProviderData.organizationName == "Client Ltd" &&
      azapi_resource.foundry_deployment["claude-opus"].body.properties.modelProviderData.countryCode == "GB" &&
      azapi_resource.foundry_deployment["claude-opus"].body.properties.modelProviderData.industry == "technology"
    )
    error_message = "The Claude deployment sends modelProviderData."
  }
  assert {
    condition     = !can(azapi_resource.foundry_deployment["gpt"].body.properties.modelProviderData) && azapi_resource.foundry_deployment["gpt"].body.sku.name == "GlobalStandard"
    error_message = "Other formats send no modelProviderData and default to GlobalStandard."
  }
  assert {
    condition     = output.foundry_endpoint == "https://test-dev-foundry.services.ai.azure.com"
    error_message = "The Foundry endpoint is the account's services.ai.azure.com host, no trailing slash."
  }
}

run "claude_deployment_needs_provider_data" {
  command = plan

  variables {
    foundry_model_deployments = {
      "claude-opus" = { model = { format = "Anthropic", name = "claude-opus-4-5", version = "1" } }
    }
  }

  expect_failures = [var.foundry_model_deployments]
}

run "provider_data_shape" {
  command = plan

  variables {
    foundry_model_deployments = {
      "claude-opus" = {
        model               = { format = "Anthropic", name = "claude-opus-4-5", version = "1" }
        model_provider_data = { organization_name = "Client Ltd", country_code = "UK", industry = "Technology" }
      }
    }
  }

  expect_failures = [var.foundry_model_deployments]
}

run "capacity_positive" {
  command = plan

  variables {
    foundry_model_deployments = {
      "gpt" = {
        model = { format = "OpenAI", name = "gpt-4o", version = "2024-11-20" }
        sku   = { capacity = 0 }
      }
    }
  }

  expect_failures = [var.foundry_model_deployments]
}

run "deployments_need_foundry" {
  command = plan

  variables {
    foundry_enabled = false
    foundry_model_deployments = {
      "gpt" = { model = { format = "OpenAI", name = "gpt-4o", version = "2024-11-20" } }
    }
  }

  expect_failures = [var.foundry_model_deployments]
}

run "switch_needs_foundry" {
  command = plan

  variables {
    foundry_enabled                = false
    litellm_code_execution_enabled = true
  }

  expect_failures = [var.litellm_code_execution_enabled]
}

run "switch_needs_general_storage" {
  command = plan

  variables {
    storage_general_enabled        = false
    litellm_code_execution_enabled = true
  }

  expect_failures = [var.litellm_code_execution_enabled]
}

run "caller_litellm_entry_wins" {
  command = plan

  variables {
    litellm_code_execution_enabled = true
    workload_identities = {
      litellm = {
        namespaces      = ["gateway"]
        service_account = "proxy"
      }
    }
  }

  assert {
    condition     = toset(keys(azurerm_federated_identity_credential.workload)) == toset(["litellm:gateway"]) && azurerm_federated_identity_credential.workload["litellm:gateway"].subject == "system:serviceaccount:gateway:proxy"
    error_message = "A caller-defined litellm entry replaces the default one."
  }
  assert {
    condition     = toset(keys(azurerm_role_assignment.workload)) == toset(["litellm:ce_pool", "litellm:ce_blob", "litellm:ce_foundry"])
    error_message = "The caller's litellm entry gets the grants."
  }
}

run "litellm_and_intent" {
  command = plan

  variables {
    litellm_code_execution_enabled             = true
    litellm_code_execution_workload_identities = ["litellm", "intent"]
  }

  assert {
    condition = (
      azurerm_federated_identity_credential.workload["litellm:core"].subject == "system:serviceaccount:core:litellm" &&
      contains(keys(azurerm_role_assignment.workload), "litellm:ce_pool") &&
      contains(keys(azurerm_role_assignment.workload), "intent:ce_pool")
    )
    error_message = "Both the default litellm identity and intent get the grants."
  }
}

run "list_needs_switch" {
  command = plan

  variables {
    litellm_code_execution_workload_identities = ["intent"]
  }

  expect_failures = [var.litellm_code_execution_workload_identities]
}

run "list_not_empty" {
  command = plan

  variables {
    litellm_code_execution_enabled             = true
    litellm_code_execution_workload_identities = []
  }

  expect_failures = [var.litellm_code_execution_workload_identities]
}

run "list_no_repeats" {
  command = plan

  variables {
    litellm_code_execution_enabled             = true
    litellm_code_execution_workload_identities = ["intent", "intent"]
  }

  expect_failures = [var.litellm_code_execution_workload_identities]
}

run "list_names_known_entries" {
  command = plan

  variables {
    litellm_code_execution_enabled             = true
    litellm_code_execution_workload_identities = ["nobody"]
  }

  expect_failures = [var.litellm_code_execution_workload_identities]
}

run "named_entry_must_survive_gate" {
  command = plan

  variables {
    storage_logging_enabled                    = false
    litellm_code_execution_enabled             = true
    litellm_code_execution_workload_identities = ["logging"]
  }

  expect_failures = [azapi_resource.litellm_code_execution_pool]
}

run "expiration_days_whole" {
  command = plan

  variables {
    litellm_code_execution_expiration_days = 1.5
  }

  expect_failures = [var.litellm_code_execution_expiration_days]
}

run "expiration_days_needs_storage" {
  command = plan

  variables {
    storage_general_enabled                = false
    litellm_code_execution_expiration_days = 30
  }

  expect_failures = [var.litellm_code_execution_expiration_days]
}
