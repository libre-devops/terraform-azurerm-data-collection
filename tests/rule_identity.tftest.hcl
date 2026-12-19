# Plan-time tests for the data collection rule identity, with both providers mocked: unset means
# SystemAssigned, { type = "None" } means no identity block, and UserAssigned needs identity_ids.

mock_provider "azurerm" {}

mock_provider "azapi" {}

variables {
  resource_group_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01"
  location          = "uksouth"

  data_collection_rules = {
    "dcr-ldo-uks-tst-001" = {
      destinations = {
        azure_monitor_metrics = { name = "m" }
      }
      data_flows = [{ streams = ["Microsoft-InsightsMetrics"], destinations = ["m"] }]
    }
  }
}

run "identity_unset_gives_system_assigned" {
  command = plan

  assert {
    condition     = azurerm_monitor_data_collection_rule.this["dcr-ldo-uks-tst-001"].identity[0].type == "SystemAssigned"
    error_message = "An unset identity should give the rule a SystemAssigned identity."
  }

  assert {
    condition     = azurerm_monitor_data_collection_rule.this["dcr-ldo-uks-tst-001"].identity[0].identity_ids == null
    error_message = "A SystemAssigned identity should carry no identity_ids."
  }
}

run "identity_none_gives_no_identity_block" {
  command = plan

  variables {
    data_collection_rules = {
      "dcr-ldo-uks-tst-001" = {
        identity = { type = "None" }
        destinations = {
          azure_monitor_metrics = { name = "m" }
        }
        data_flows = [{ streams = ["Microsoft-InsightsMetrics"], destinations = ["m"] }]
      }
    }
  }

  assert {
    condition     = length(azurerm_monitor_data_collection_rule.this["dcr-ldo-uks-tst-001"].identity) == 0
    error_message = "identity = { type = \"None\" } should leave the rule with no identity block."
  }

  assert {
    condition     = length(output.data_collection_rule_identities) == 0
    error_message = "A rule with no identity should not appear in data_collection_rule_identities."
  }
}

run "user_assigned_passes_identity_ids" {
  command = plan

  variables {
    data_collection_rules = {
      "dcr-ldo-uks-tst-001" = {
        identity = {
          type         = "UserAssigned"
          identity_ids = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-ldo-uks-tst-001"]
        }
        destinations = {
          azure_monitor_metrics = { name = "m" }
        }
        data_flows = [{ streams = ["Microsoft-InsightsMetrics"], destinations = ["m"] }]
      }
    }
  }

  assert {
    condition     = azurerm_monitor_data_collection_rule.this["dcr-ldo-uks-tst-001"].identity[0].type == "UserAssigned"
    error_message = "A UserAssigned identity should pass through."
  }

  assert {
    condition     = length(azurerm_monitor_data_collection_rule.this["dcr-ldo-uks-tst-001"].identity[0].identity_ids) == 1
    error_message = "identity_ids should pass through for a UserAssigned identity."
  }
}

# azurerm 5.16.0 takes one identity type on a rule; the plan refuses the combined type before the
# provider does.
run "rejects_system_and_user_assigned" {
  command = plan

  variables {
    data_collection_rules = {
      "dcr-ldo-uks-tst-001" = {
        identity = {
          type         = "SystemAssigned, UserAssigned"
          identity_ids = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-ldo-uks-tst-001"]
        }
        destinations = {
          azure_monitor_metrics = { name = "m" }
        }
        data_flows = [{ streams = ["Microsoft-InsightsMetrics"], destinations = ["m"] }]
      }
    }
  }

  expect_failures = [var.data_collection_rules]
}

run "rejects_user_assigned_without_identity_ids" {
  command = plan

  variables {
    data_collection_rules = {
      "dcr-ldo-uks-tst-001" = {
        identity = { type = "UserAssigned" }
        destinations = {
          azure_monitor_metrics = { name = "m" }
        }
        data_flows = [{ streams = ["Microsoft-InsightsMetrics"], destinations = ["m"] }]
      }
    }
  }

  expect_failures = [var.data_collection_rules]
}

run "rejects_identity_ids_on_system_assigned" {
  command = plan

  variables {
    data_collection_rules = {
      "dcr-ldo-uks-tst-001" = {
        identity = {
          type         = "SystemAssigned"
          identity_ids = ["/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01/providers/Microsoft.ManagedIdentity/userAssignedIdentities/id-ldo-uks-tst-001"]
        }
        destinations = {
          azure_monitor_metrics = { name = "m" }
        }
        data_flows = [{ streams = ["Microsoft-InsightsMetrics"], destinations = ["m"] }]
      }
    }
  }

  expect_failures = [var.data_collection_rules]
}

run "rejects_an_unknown_identity_type" {
  command = plan

  variables {
    data_collection_rules = {
      "dcr-ldo-uks-tst-001" = {
        identity = { type = "Managed" }
        destinations = {
          azure_monitor_metrics = { name = "m" }
        }
        data_flows = [{ streams = ["Microsoft-InsightsMetrics"], destinations = ["m"] }]
      }
    }
  }

  expect_failures = [var.data_collection_rules]
}
