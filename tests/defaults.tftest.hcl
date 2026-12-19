# Plan-time tests for the module. The azurerm provider is mocked, so no credentials, no
# features block, and no cloud calls are needed:
#   terraform init -backend=false && terraform test
#
# The mock still runs provider plan validation, so ids must be real-shaped.

mock_provider "azurerm" {}
mock_provider "time" {}

variables {
  resource_group_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01"
  location          = "uksouth"
  tags              = { Environment = "tst" }

  data_collection_endpoints = {
    "dce-ldo-uks-tst-001" = {}
  }

  # The full typed surface, including everything the live examples leave out: event hub import
  # and destinations, monitor accounts, storage destinations, custom text streams, Prometheus
  # forwarding, IIS and firewall logs.
  data_collection_rules = {
    "dcr-ldo-uks-tst-001" = {
      kind                     = "Linux"
      data_collection_endpoint = "dce-ldo-uks-tst-001"

      identity = {}

      stream_declarations = {
        "Custom-AppLog" = {
          columns = [
            { name = "TimeGenerated", type = "datetime" },
            { name = "RawData", type = "string" },
          ]
        }
      }

      data_sources = {
        data_import = {
          event_hub_data_sources = [{
            name   = "evh-import"
            stream = "Custom-AppLog"
          }]
        }

        extensions = [{
          name           = "ext-changetracking"
          extension_name = "ChangeTracking-Linux"
          streams        = ["Microsoft-ConfigurationChange"]
          extension_json = "{\"enableFiles\":true}"
        }]

        log_files = [{
          name          = "applog"
          streams       = ["Custom-AppLog"]
          file_patterns = ["/var/log/app/*.log"]

          settings = {
            text = {
              record_start_timestamp_format = "ISO 8601"
            }
          }
        }]

        performance_counters = [{
          name               = "perf"
          streams            = ["Microsoft-Perf"]
          counter_specifiers = ["Processor(*)\\% Processor Time"]
        }]

        platform_telemetries = [{
          name    = "telemetry"
          streams = ["Microsoft.Cache/redis:Metrics-Group-All"]
        }]

        prometheus_forwarders = [{
          name    = "prom"
          streams = ["Microsoft-PrometheusMetrics"]

          label_include_filters = [{
            label = "microsoft_metrics_include_label"
            value = "scrape-me"
          }]
        }]

        syslogs = [{
          name           = "syslog"
          streams        = ["Microsoft-Syslog"]
          facility_names = ["auth"]
          log_levels     = ["Error"]
        }]
      }

      destinations = {
        azure_monitor_metrics = { name = "metrics" }

        event_hub = {
          name         = "evh-out"
          event_hub_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01/providers/Microsoft.EventHub/namespaces/evhns-ldo-uks-tst-001/eventhubs/evh-ldo-uks-tst-001"
        }

        log_analytics = [{
          name                  = "law"
          workspace_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01/providers/Microsoft.OperationalInsights/workspaces/log-ldo-uks-tst-001"
        }]

        monitor_accounts = [{
          name               = "amw"
          monitor_account_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01/providers/Microsoft.Monitor/accounts/amw-ldo-uks-tst-001"
        }]

        storage_blobs = [{
          name               = "blob"
          storage_account_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01/providers/Microsoft.Storage/storageAccounts/saldoukststdcr001"
          container_name     = "archive"
        }]
      }

      data_flows = [
        {
          streams       = ["Microsoft-Syslog", "Microsoft-Perf"]
          destinations  = ["law"]
          transform_kql = "source"
        },
        {
          streams       = ["Custom-AppLog"]
          destinations  = ["law"]
          output_stream = "Custom-AppLog_CL"
          transform_kql = "source | extend TimeGenerated = now()"
        },
        {
          streams      = ["Microsoft-PrometheusMetrics"]
          destinations = ["amw"]
        },
      ]
    }
  }

  data_collection_rule_associations = {
    "dcra-linux-baseline" = {
      target_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01/providers/Microsoft.Compute/virtualMachines/vm-app-ldo-uks-tst-001"
      rule               = "dcr-ldo-uks-tst-001"
    }

    "configurationAccessEndpoint" = {
      target_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-ldo-uks-tst-dcr-01/providers/Microsoft.Compute/virtualMachines/vm-app-ldo-uks-tst-001"
      endpoint           = "dce-ldo-uks-tst-001"
    }
  }
}

run "renders_the_full_surface" {
  command = plan

  expect_failures = [check.open_endpoints_are_visible]

  assert {
    condition = (
      length(time_sleep.custom_tables) == 1 &&
      time_sleep.custom_tables["dcr-ldo-uks-tst-001"].create_duration == "120s" &&
      jsondecode(time_sleep.custom_tables["dcr-ldo-uks-tst-001"].triggers.tables) == [
        "${var.data_collection_rules["dcr-ldo-uks-tst-001"].destinations.log_analytics[0].workspace_resource_id}/tables/AppLog_CL"
      ]
    )
    error_message = "The rule should wait once for its Log Analytics custom table."
  }

  assert {
    condition     = length(azurerm_monitor_data_collection_endpoint.this) == 1 && length(azurerm_monitor_data_collection_rule.this) == 1 && length(azurerm_monitor_data_collection_rule_association.this) == 2
    error_message = "One endpoint, one rule, and two associations should plan."
  }

  assert {
    condition     = length(azurerm_monitor_data_collection_rule.this["dcr-ldo-uks-tst-001"].data_sources[0].syslog) == 1
    error_message = "The syslog data source should render."
  }

  assert {
    condition     = length(azurerm_monitor_data_collection_rule.this["dcr-ldo-uks-tst-001"].destinations[0].log_analytics) == 1
    error_message = "The log analytics destination should render."
  }

  assert {
    condition     = azurerm_monitor_data_collection_rule.this["dcr-ldo-uks-tst-001"].identity[0].type == "SystemAssigned"
    error_message = "The identity should default to SystemAssigned."
  }

  assert {
    condition     = length(azurerm_monitor_data_collection_rule.this["dcr-ldo-uks-tst-001"].data_flow) == 3
    error_message = "All three data flows should render."
  }
}

run "only_waits_for_custom_table_outputs" {
  command = plan

  variables {
    data_collection_rules = {
      for name, flow in {
        implicit = { streams = ["Custom-AppLog_CL"], destinations = ["law"] }
        existing = { streams = ["Custom-AppLog_CL"], destinations = ["law"] }
        builtin  = { streams = ["Microsoft-Perf"], destinations = ["law"] }
        filtered = { streams = ["Custom-AppLog_CL"], destinations = ["law"], output_stream = "Microsoft-Perf" }
        other    = { streams = ["Custom-AppLog_CL"], destinations = ["archive"] }
        } : name => {
        wait_for_custom_tables = name != "existing"
        destinations           = var.data_collection_rules["dcr-ldo-uks-tst-001"].destinations
        data_flows             = [flow]
      }
    }
    data_collection_rule_associations = {}
  }

  expect_failures = [check.open_endpoints_are_visible]

  assert {
    condition     = keys(time_sleep.custom_tables) == ["implicit"]
    error_message = "Only custom table outputs to Log Analytics should wait, unless the rule opts out."
  }
}

run "endpoint_disabled_public_access_passes_the_check" {
  command = plan

  variables {
    data_collection_endpoints = {
      "dce-ldo-uks-tst-001" = { public_network_access_enabled = false }
    }
  }

  assert {
    condition     = azurerm_monitor_data_collection_endpoint.this["dce-ldo-uks-tst-001"].public_network_access_enabled == false
    error_message = "Public network access should be disabled when requested."
  }
}

run "rejects_a_bad_endpoint_kind" {
  command = plan

  variables {
    data_collection_endpoints = {
      "dce-bad" = { kind = "Solaris" }
    }
    data_collection_rules             = {}
    data_collection_rule_associations = {}
  }

  expect_failures = [var.data_collection_endpoints]
}

run "rejects_a_bad_rule_kind" {
  command = plan

  variables {
    data_collection_endpoints         = {}
    data_collection_rule_associations = {}
    data_collection_rules = {
      "dcr-bad" = {
        kind = "Plan9"
        destinations = {
          azure_monitor_metrics = { name = "m" }
        }
        data_flows = [{ streams = ["Microsoft-InsightsMetrics"], destinations = ["m"] }]
      }
    }
  }

  expect_failures = [var.data_collection_rules]
}

run "rejects_a_rule_with_no_destination" {
  command = plan

  variables {
    data_collection_endpoints         = {}
    data_collection_rule_associations = {}
    data_collection_rules = {
      "dcr-bad" = {
        destinations = {}
        data_flows   = [{ streams = ["Microsoft-Syslog"], destinations = ["law"] }]
      }
    }
  }

  expect_failures = [var.data_collection_rules]
}

run "rejects_both_endpoint_key_and_id" {
  command = plan

  variables {
    data_collection_endpoints         = {}
    data_collection_rule_associations = {}
    data_collection_rules = {
      "dcr-bad" = {
        data_collection_endpoint    = "dce-ldo-uks-tst-001"
        data_collection_endpoint_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg/providers/Microsoft.Insights/dataCollectionEndpoints/dce-x"
        destinations = {
          azure_monitor_metrics = { name = "m" }
        }
        data_flows = [{ streams = ["Microsoft-InsightsMetrics"], destinations = ["m"] }]
      }
    }
  }

  expect_failures = [var.data_collection_rules]
}

run "rejects_an_unknown_endpoint_key" {
  command = plan

  variables {
    data_collection_endpoints         = {}
    data_collection_rule_associations = {}
    data_collection_rules = {
      "dcr-bad" = {
        data_collection_endpoint = "dce-absent"
        destinations = {
          azure_monitor_metrics = { name = "m" }
        }
        data_flows = [{ streams = ["Microsoft-InsightsMetrics"], destinations = ["m"] }]
      }
    }
  }

  expect_failures = [var.data_collection_rules]
}

run "rejects_an_out_of_range_sampling_frequency" {
  command = plan

  variables {
    data_collection_endpoints         = {}
    data_collection_rule_associations = {}
    data_collection_rules = {
      "dcr-bad" = {
        data_sources = {
          performance_counters = [{
            name                          = "perf"
            streams                       = ["Microsoft-Perf"]
            counter_specifiers            = ["Processor(*)\\% Processor Time"]
            sampling_frequency_in_seconds = 3600
          }]
        }
        destinations = {
          azure_monitor_metrics = { name = "m" }
        }
        data_flows = [{ streams = ["Microsoft-Perf"], destinations = ["m"] }]
      }
    }
  }

  expect_failures = [var.data_collection_rules]
}

run "rejects_an_association_with_rule_and_endpoint" {
  command = plan

  variables {
    data_collection_endpoints = {}
    data_collection_rules     = {}

    data_collection_rule_associations = {
      "dcra-bad" = {
        target_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/vm-x"
        rule               = "dcr-ldo-uks-tst-001"
        endpoint           = "dce-ldo-uks-tst-001"
      }
    }
  }

  expect_failures = [var.data_collection_rule_associations]
}

run "rejects_a_misnamed_endpoint_association" {
  command = plan

  variables {
    data_collection_endpoints = {}
    data_collection_rules     = {}

    data_collection_rule_associations = {
      "dcra-endpoint-access" = {
        target_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg/providers/Microsoft.Compute/virtualMachines/vm-x"
        endpoint           = "dce-ldo-uks-tst-001"
      }
    }
  }

  expect_failures = [var.data_collection_rule_associations]
}

run "warns_when_ingestion_sources_have_no_endpoint" {
  command = plan

  variables {
    data_collection_endpoints         = {}
    data_collection_rule_associations = {}
    data_collection_rules = {
      "dcr-needs-dce" = {
        stream_declarations = {
          "Custom-AppLog" = {
            columns = [{ name = "TimeGenerated", type = "datetime" }]
          }
        }
        data_sources = {
          log_files = [{
            name          = "applog"
            streams       = ["Custom-AppLog"]
            file_patterns = ["/var/log/app/*.log"]
          }]
        }
        destinations = {
          log_analytics = [{
            name                  = "law"
            workspace_resource_id = "/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg/providers/Microsoft.OperationalInsights/workspaces/log-x"
          }]
        }
        data_flows = [{ streams = ["Custom-AppLog"], destinations = ["law"], output_stream = "Custom-AppLog_CL", transform_kql = "source" }]
      }
    }
  }

  expect_failures = [check.rules_needing_an_endpoint_have_one]
}
