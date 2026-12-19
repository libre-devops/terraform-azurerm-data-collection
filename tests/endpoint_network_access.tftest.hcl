# Plan-time tests for the endpoint network access update (azapi_update_resource), with both
# providers mocked. azurerm reads Disabled and SecuredByPerimeter both as false, so the module
# writes the exact ARM value through azapi. An endpoint takes no managed identity (ARM accepts
# only None), so the module sets none.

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

run "private_endpoints_get_disabled" {
  command = plan

  assert {
    condition = alltrue([
      for p in values(azapi_update_resource.endpoint_network_access) :
      p.body == { properties = { networkAcls = { publicNetworkAccess = "Disabled" } } }
    ])
    error_message = "A private endpoint should get exactly networkAcls.publicNetworkAccess = Disabled."
  }

  assert {
    condition     = length(azapi_update_resource.endpoint_network_access) == 2
    error_message = "Every private endpoint should get the network access update."
  }

  assert {
    condition     = azapi_update_resource.endpoint_network_access["dce-ldo-uks-tst-001"].type == "Microsoft.Insights/dataCollectionEndpoints@2023-03-11"
    error_message = "The update should target Microsoft.Insights/dataCollectionEndpoints at the default api-version."
  }

  # With azapi's default (true) a value missing from the response would never show in a plan.
  assert {
    condition     = azapi_update_resource.endpoint_network_access["dce-ldo-uks-tst-001"].ignore_missing_property == false
    error_message = "ignore_missing_property must be false so a changed network access value shows as drift."
  }
}

run "public_endpoints_get_no_update" {
  command = plan

  variables {
    data_collection_endpoints = {
      "dce-ldo-uks-tst-001" = {}
    }
  }

  expect_failures = [check.open_endpoints_are_visible]

  assert {
    condition     = length(azapi_update_resource.endpoint_network_access) == 0
    error_message = "An endpoint on public network access should get no network access update."
  }

  assert {
    condition     = azurerm_monitor_data_collection_endpoint.this["dce-ldo-uks-tst-001"].public_network_access_enabled == true
    error_message = "public_network_access_enabled should stay true by default."
  }
}

run "api_version_is_a_variable" {
  command = plan

  variables {
    data_collection_endpoint_api_version = "2024-03-11"
  }

  assert {
    condition     = azapi_update_resource.endpoint_network_access["dce-ldo-uks-tst-001"].type == "Microsoft.Insights/dataCollectionEndpoints@2024-03-11"
    error_message = "data_collection_endpoint_api_version should set the update's api-version."
  }
}

run "rejects_a_malformed_api_version" {
  command = plan

  variables {
    data_collection_endpoint_api_version = "latest"
  }

  expect_failures = [var.data_collection_endpoint_api_version]
}

run "perimeter_access_per_endpoint" {
  command = plan

  variables {
    data_collection_endpoints = {
      "dce-private"   = { public_network_access_enabled = false }
      "dce-perimeter" = { secured_by_perimeter = true }
      "dce-both"      = { secured_by_perimeter = true, public_network_access_enabled = false }
    }
  }

  assert {
    condition = (
      azapi_update_resource.endpoint_network_access["dce-private"].body.properties.networkAcls.publicNetworkAccess == "Disabled" &&
      azapi_update_resource.endpoint_network_access["dce-perimeter"].body.properties.networkAcls.publicNetworkAccess == "SecuredByPerimeter" &&
      azapi_update_resource.endpoint_network_access["dce-both"].body.properties.networkAcls.publicNetworkAccess == "SecuredByPerimeter"
    )
    error_message = "Perimeter access should apply only to the selected endpoints."
  }

  assert {
    condition     = alltrue([for e in azurerm_monitor_data_collection_endpoint.this : !e.public_network_access_enabled])
    error_message = "The AzureRM boolean must stay false for a perimeter or private endpoint."
  }
}
