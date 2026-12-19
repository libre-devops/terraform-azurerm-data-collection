# Plan-time tests for the data collection endpoint identity patch (azapi_update_resource), with
# both providers mocked. azurerm has no identity block for endpoints, so the module patches the
# identity on through azapi: SystemAssigned unless identity says otherwise.

mock_provider "azurerm" {}

mock_provider "azapi" {}

variables {
  resource_group_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01"
  location          = "uksouth"

  data_collection_endpoints = {
    "dce-ldo-uks-tst-001" = { public_network_access_enabled = false }
    "dce-ldo-uks-tst-002" = { public_network_access_enabled = false }
  }
}

run "identity_unset_patches_system_assigned_on_every_endpoint" {
  command = plan

  assert {
    condition     = length(azapi_update_resource.data_collection_endpoint_identity) == 2
    error_message = "Every endpoint should get the identity patch when identity is unset."
  }

  assert {
    condition = alltrue([
      for p in values(azapi_update_resource.data_collection_endpoint_identity) :
      p.body == { identity = { type = "SystemAssigned" } }
    ])
    error_message = "The default patch body should be exactly identity.type = SystemAssigned, with no userAssignedIdentities."
  }

  assert {
    condition     = azapi_update_resource.data_collection_endpoint_identity["dce-ldo-uks-tst-001"].type == "Microsoft.Insights/dataCollectionEndpoints@2023-03-11"
    error_message = "The patch should target Microsoft.Insights/dataCollectionEndpoints at the default api-version."
  }

  # The drift design depends on this: with azapi's default (true) an identity missing from the
  # response would never show in a plan.
  assert {
    condition     = azapi_update_resource.data_collection_endpoint_identity["dce-ldo-uks-tst-001"].ignore_missing_property == false
    error_message = "ignore_missing_property must be false so a dropped identity shows as drift."
  }
}

run "identity_none_adds_no_patch" {
  command = plan

  variables {
    data_collection_endpoints = {
      "dce-ldo-uks-tst-001" = { public_network_access_enabled = false, identity = { type = "None" } }
      "dce-ldo-uks-tst-002" = { public_network_access_enabled = false }
    }
  }

  assert {
    condition     = keys(azapi_update_resource.data_collection_endpoint_identity) == ["dce-ldo-uks-tst-002"]
    error_message = "Only the endpoint without identity.type = None should get the patch."
  }

  assert {
    condition     = output.data_collection_endpoint_principal_ids["dce-ldo-uks-tst-001"] == null
    error_message = "An endpoint with identity.type = None should have a null principal id."
  }

  assert {
    condition     = length(azurerm_monitor_data_collection_endpoint.this) == 2
    error_message = "Opting out of the identity must not change which endpoints are created."
  }
}

run "identity_none_on_every_endpoint_adds_no_patch" {
  command = plan

  variables {
    data_collection_endpoints = {
      "dce-ldo-uks-tst-001" = { public_network_access_enabled = false, identity = { type = "None" } }
    }
  }

  assert {
    condition     = length(azapi_update_resource.data_collection_endpoint_identity) == 0
    error_message = "No patch should plan when every endpoint opts out."
  }
}

run "user_assigned_passes_through" {
  command = plan

  variables {
    data_collection_endpoints = {
      "dce-ldo-uks-tst-001" = {
        public_network_access_enabled = false
        identity = {
          type         = "UserAssigned"
          identity_ids = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-ldo-uks-tst-001"]
        }
      }
    }
  }

  assert {
    condition = azapi_update_resource.data_collection_endpoint_identity["dce-ldo-uks-tst-001"].body == {
      identity = {
        type = "UserAssigned"
        userAssignedIdentities = {
          "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-ldo-uks-tst-001" = {}
        }
      }
    }
    error_message = "A UserAssigned identity should pass through as identity.type and identity.userAssignedIdentities."
  }

  assert {
    condition     = output.data_collection_endpoint_principal_ids["dce-ldo-uks-tst-001"] == null
    error_message = "A user-assigned-only endpoint has no system identity, so its principal id should be null."
  }
}

run "system_and_user_assigned_uses_the_arm_spelling" {
  command = plan

  variables {
    data_collection_endpoints = {
      "dce-ldo-uks-tst-001" = {
        public_network_access_enabled = false
        identity = {
          type         = "SystemAssigned, UserAssigned"
          identity_ids = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-ldo-uks-tst-001"]
        }
      }
    }
  }

  assert {
    condition     = azapi_update_resource.data_collection_endpoint_identity["dce-ldo-uks-tst-001"].body.identity.type == "SystemAssigned,UserAssigned"
    error_message = "ARM spells the combined identity type without a space."
  }

  assert {
    condition     = length(azapi_update_resource.data_collection_endpoint_identity["dce-ldo-uks-tst-001"].body.identity.userAssignedIdentities) == 1
    error_message = "The user-assigned identity should pass through alongside the system one."
  }
}

run "api_version_is_a_variable" {
  command = plan

  variables {
    data_collection_endpoint_api_version = "2024-03-11"
  }

  assert {
    condition     = azapi_update_resource.data_collection_endpoint_identity["dce-ldo-uks-tst-001"].type == "Microsoft.Insights/dataCollectionEndpoints@2024-03-11"
    error_message = "data_collection_endpoint_api_version should set the patch's api-version."
  }
}

run "rejects_a_malformed_api_version" {
  command = plan

  variables {
    data_collection_endpoint_api_version = "latest"
  }

  expect_failures = [var.data_collection_endpoint_api_version]
}

run "rejects_an_unknown_identity_type" {
  command = plan

  variables {
    data_collection_endpoints = {
      "dce-ldo-uks-tst-001" = { identity = { type = "Managed" } }
    }
  }

  expect_failures = [var.data_collection_endpoints]
}

run "rejects_user_assigned_without_identity_ids" {
  command = plan

  variables {
    data_collection_endpoints = {
      "dce-ldo-uks-tst-001" = { identity = { type = "UserAssigned" } }
    }
  }

  expect_failures = [var.data_collection_endpoints]
}

run "rejects_identity_ids_on_system_assigned" {
  command = plan

  variables {
    data_collection_endpoints = {
      "dce-ldo-uks-tst-001" = {
        identity = {
          type         = "SystemAssigned"
          identity_ids = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-ldo-uks-tst-001"]
        }
      }
    }
  }

  expect_failures = [var.data_collection_endpoints]
}

run "perimeter_access_is_independent_of_identity" {
  command = plan
  variables {
    data_collection_endpoints = {
      "dce-private"     = { public_network_access_enabled = false }
      "dce-perimeter"   = { secured_by_perimeter = true }
      "dce-no-identity" = { secured_by_perimeter = true, public_network_access_enabled = false, identity = { type = "None" } }
    }
  }
  assert {
    condition = (
      azapi_update_resource.endpoint_network_access["dce-private"].body.properties.networkAcls.publicNetworkAccess == "Disabled" &&
      azapi_update_resource.endpoint_network_access["dce-perimeter"].body.properties.networkAcls.publicNetworkAccess == "SecuredByPerimeter" &&
      azapi_update_resource.endpoint_network_access["dce-no-identity"].body.properties.networkAcls.publicNetworkAccess == "SecuredByPerimeter"
    )
    error_message = "Perimeter access should apply only to the selected endpoints, even without an identity."
  }

  assert {
    condition = (
      alltrue([for e in azurerm_monitor_data_collection_endpoint.this : !e.public_network_access_enabled]) &&
      !contains(keys(azapi_update_resource.data_collection_endpoint_identity), "dce-no-identity")
    )
    error_message = "The AzureRM boolean must stay false and the identity opt-out must remain effective."
  }
}
