locals {
  rg_name = provider::azurerm::parse_resource_id(var.resource_group_id)["resource_group_name"]

  # The identity each endpoint gets from the azapi patch below. Unset means SystemAssigned;
  # type "None" means no patch, so the endpoint's identity is left as it is.
  endpoint_identities = {
    for k, e in var.data_collection_endpoints : k => {
      type         = e.identity == null ? "SystemAssigned" : e.identity.type
      identity_ids = e.identity == null ? [] : coalesce(e.identity.identity_ids, [])
    } if try(e.identity.type, "SystemAssigned") != "None"
  }
}

resource "azurerm_monitor_data_collection_endpoint" "this" {
  for_each = var.data_collection_endpoints

  resource_group_name = local.rg_name
  location            = var.location
  tags                = var.tags

  name = each.key

  kind                          = each.value.kind
  description                   = each.value.description
  public_network_access_enabled = !each.value.secured_by_perimeter && each.value.public_network_access_enabled
}

# azurerm 5.16.0's azurerm_monitor_data_collection_endpoint has no identity block, so each endpoint
# gets its managed identity from this azapi patch (a network security perimeter needs one). A full
# azapi module with the same interface is libre-devops/terraform-azapi-data-collection.
resource "azapi_update_resource" "data_collection_endpoint_identity" {
  for_each = local.endpoint_identities

  type        = "Microsoft.Insights/dataCollectionEndpoints@${var.data_collection_endpoint_api_version}"
  resource_id = azurerm_monitor_data_collection_endpoint.this[each.key].id

  # ARM spells the combined type without the space azurerm uses.
  body = {
    identity = merge(
      { type = replace(each.value.type, " ", "") },
      length(each.value.identity_ids) > 0 ? { userAssignedIdentities = { for id in each.value.identity_ids : id => {} } } : {},
    )
  }

  # azapi's default (true) keeps the configured value when the response leaves a property out, so
  # an identity dropped outside this module would never show as drift. With false, the next plan
  # shows it and the next apply puts it back. The body holds no write-only property to lose.
  ignore_missing_property = false

  # ARM compares the identity type without regard to case.
  ignore_casing = true

  response_export_values = {
    principal_id = "identity.principalId"
  }

  lifecycle {
    # A replaced endpoint (a new location, say) comes back under the same id with no identity, so
    # patch it again in the same apply. An in-place endpoint update keeps its id and the identity.
    replace_triggered_by = [azurerm_monitor_data_collection_endpoint.this[each.key].id]
  }
}

# AzureRM 5 reads both Disabled and SecuredByPerimeter as false. Track the ARM value for
# both cases so opting out can restore Disabled without opening the endpoint. When enabling
# public access again, AzureRM sees the boolean change and writes Enabled itself.
resource "azapi_update_resource" "endpoint_network_access" {
  for_each = {
    for k, e in var.data_collection_endpoints : k => e.secured_by_perimeter ? "SecuredByPerimeter" : "Disabled"
    if e.secured_by_perimeter || !e.public_network_access_enabled
  }

  type        = "Microsoft.Insights/dataCollectionEndpoints@${var.data_collection_endpoint_api_version}"
  resource_id = azurerm_monitor_data_collection_endpoint.this[each.key].id
  body = {
    properties = { networkAcls = { publicNetworkAccess = each.value } }
  }
  ignore_missing_property = false

  # Both patches read and write the endpoint, so finish the identity change first.
  depends_on = [azapi_update_resource.data_collection_endpoint_identity]

  lifecycle {
    replace_triggered_by = [azurerm_monitor_data_collection_endpoint.this[each.key].id]
  }
}

resource "azurerm_monitor_data_collection_rule" "this" {
  for_each = var.data_collection_rules

  resource_group_name = local.rg_name
  location            = var.location
  tags                = var.tags

  name = each.key

  kind        = each.value.kind
  description = each.value.description

  # In-module endpoints are referenced by map key, external ones by id, never both (validated).
  data_collection_endpoint_id = (
    each.value.data_collection_endpoint != null
    ? azurerm_monitor_data_collection_endpoint.this[each.value.data_collection_endpoint].id
    : each.value.data_collection_endpoint_id
  )

  dynamic "identity" {
    for_each = each.value.identity != null ? [each.value.identity] : []

    content {
      type         = identity.value.type
      identity_ids = identity.value.type == "UserAssigned" ? identity.value.identity_ids : null
    }
  }

  dynamic "stream_declaration" {
    for_each = each.value.stream_declarations

    content {
      stream_name = stream_declaration.key

      dynamic "column" {
        for_each = stream_declaration.value.columns

        content {
          name = column.value.name
          type = column.value.type
        }
      }
    }
  }

  dynamic "data_sources" {
    for_each = each.value.data_sources != null ? [each.value.data_sources] : []

    content {
      dynamic "data_import" {
        for_each = data_sources.value.data_import != null ? [data_sources.value.data_import] : []

        content {
          dynamic "event_hub_data_source" {
            for_each = data_import.value.event_hub_data_sources

            content {
              name           = event_hub_data_source.value.name
              stream         = event_hub_data_source.value.stream
              consumer_group = event_hub_data_source.value.consumer_group
            }
          }
        }
      }

      dynamic "extension" {
        for_each = data_sources.value.extensions

        content {
          name               = extension.value.name
          extension_name     = extension.value.extension_name
          streams            = extension.value.streams
          extension_json     = extension.value.extension_json
          input_data_sources = extension.value.input_data_sources
        }
      }

      dynamic "iis_log" {
        for_each = data_sources.value.iis_logs

        content {
          name            = iis_log.value.name
          streams         = iis_log.value.streams
          log_directories = iis_log.value.log_directories
        }
      }

      dynamic "log_file" {
        for_each = data_sources.value.log_files

        content {
          name          = log_file.value.name
          streams       = log_file.value.streams
          file_patterns = log_file.value.file_patterns
          format        = log_file.value.format

          dynamic "settings" {
            for_each = log_file.value.settings != null ? [log_file.value.settings] : []

            content {
              text {
                record_start_timestamp_format = settings.value.text.record_start_timestamp_format
              }
            }
          }
        }
      }

      dynamic "performance_counter" {
        for_each = data_sources.value.performance_counters

        content {
          name                          = performance_counter.value.name
          streams                       = performance_counter.value.streams
          counter_specifiers            = performance_counter.value.counter_specifiers
          sampling_frequency_in_seconds = performance_counter.value.sampling_frequency_in_seconds
        }
      }

      dynamic "platform_telemetry" {
        for_each = data_sources.value.platform_telemetries

        content {
          name    = platform_telemetry.value.name
          streams = platform_telemetry.value.streams
        }
      }

      dynamic "prometheus_forwarder" {
        for_each = data_sources.value.prometheus_forwarders

        content {
          name    = prometheus_forwarder.value.name
          streams = prometheus_forwarder.value.streams

          dynamic "label_include_filter" {
            for_each = prometheus_forwarder.value.label_include_filters

            content {
              label = label_include_filter.value.label
              value = label_include_filter.value.value
            }
          }
        }
      }

      dynamic "syslog" {
        for_each = data_sources.value.syslogs

        content {
          name           = syslog.value.name
          streams        = syslog.value.streams
          facility_names = syslog.value.facility_names
          log_levels     = syslog.value.log_levels
        }
      }

      dynamic "windows_event_log" {
        for_each = data_sources.value.windows_event_logs

        content {
          name           = windows_event_log.value.name
          streams        = windows_event_log.value.streams
          x_path_queries = windows_event_log.value.x_path_queries
        }
      }

      dynamic "windows_firewall_log" {
        for_each = data_sources.value.windows_firewall_logs

        content {
          name    = windows_firewall_log.value.name
          streams = windows_firewall_log.value.streams
        }
      }
    }
  }

  destinations {
    dynamic "azure_monitor_metrics" {
      for_each = each.value.destinations.azure_monitor_metrics != null ? [each.value.destinations.azure_monitor_metrics] : []

      content {
        name = azure_monitor_metrics.value.name
      }
    }

    dynamic "event_hub" {
      for_each = each.value.destinations.event_hub != null ? [each.value.destinations.event_hub] : []

      content {
        name         = event_hub.value.name
        event_hub_id = event_hub.value.event_hub_id
      }
    }

    dynamic "event_hub_direct" {
      for_each = each.value.destinations.event_hub_direct != null ? [each.value.destinations.event_hub_direct] : []

      content {
        name         = event_hub_direct.value.name
        event_hub_id = event_hub_direct.value.event_hub_id
      }
    }

    dynamic "log_analytics" {
      for_each = each.value.destinations.log_analytics

      content {
        name                  = log_analytics.value.name
        workspace_resource_id = log_analytics.value.workspace_resource_id
      }
    }

    dynamic "monitor_account" {
      for_each = each.value.destinations.monitor_accounts

      content {
        name               = monitor_account.value.name
        monitor_account_id = monitor_account.value.monitor_account_id
      }
    }

    dynamic "storage_blob" {
      for_each = each.value.destinations.storage_blobs

      content {
        name               = storage_blob.value.name
        storage_account_id = storage_blob.value.storage_account_id
        container_name     = storage_blob.value.container_name
      }
    }

    dynamic "storage_blob_direct" {
      for_each = each.value.destinations.storage_blobs_direct

      content {
        name               = storage_blob_direct.value.name
        storage_account_id = storage_blob_direct.value.storage_account_id
        container_name     = storage_blob_direct.value.container_name
      }
    }

    dynamic "storage_table_direct" {
      for_each = each.value.destinations.storage_tables_direct

      content {
        name               = storage_table_direct.value.name
        storage_account_id = storage_table_direct.value.storage_account_id
        table_name         = storage_table_direct.value.table_name
      }
    }
  }

  dynamic "data_flow" {
    for_each = each.value.data_flows

    content {
      streams      = data_flow.value.streams
      destinations = data_flow.value.destinations

      built_in_transform = data_flow.value.built_in_transform
      output_stream      = data_flow.value.output_stream
      transform_kql      = data_flow.value.transform_kql
    }
  }
}

# An association binds a rule OR an endpoint to the target, never both on one association
# (validated); Azure additionally mandates the name configurationAccessEndpoint for endpoint
# associations, one per target resource.
resource "azurerm_monitor_data_collection_rule_association" "this" {
  for_each = var.data_collection_rule_associations

  name               = each.key
  target_resource_id = each.value.target_resource_id
  description        = each.value.description

  data_collection_rule_id = (
    each.value.rule != null
    ? azurerm_monitor_data_collection_rule.this[each.value.rule].id
    : each.value.rule_id
  )

  data_collection_endpoint_id = (
    each.value.endpoint != null
    ? azurerm_monitor_data_collection_endpoint.this[each.value.endpoint].id
    : each.value.endpoint_id
  )
}
