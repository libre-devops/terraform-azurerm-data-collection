variable "data_collection_endpoint_api_version" {
  description = <<-EOT
    API version of Microsoft.Insights/dataCollectionEndpoints for the endpoint identity and network access
    updates. Both use azapi_update_resource, which azapi does not validate against its embedded
    schema, so a newer version works without a schema_validation_enabled switch; ARM checks the
    body on the PUT.
  EOT
  type        = string
  default     = "2023-03-11"
  nullable    = false

  validation {
    condition     = can(regex("^[0-9]{4}-[0-9]{2}-[0-9]{2}(-preview)?$", var.data_collection_endpoint_api_version))
    error_message = "data_collection_endpoint_api_version must be an api-version such as 2023-03-11 or 2024-03-11-preview."
  }
}

variable "data_collection_endpoints" {
  description = <<-EOT
    Map of data collection endpoints keyed by name (dce-...). Endpoints front the ingestion and
    configuration access paths for data collection rules: rules that use stream declarations,
    log files, IIS logs, or Prometheus forwarding need one, and AMPLS private ingestion scopes
    one. public_network_access_enabled defaults to true because a private endpoint only works
    once an AMPLS (monitor-private-link-scope module) fronts it; flip it off when that plumbing
    exists. identity: unset means SystemAssigned, which a network security perimeter needs for
    intra-perimeter access; type "None" leaves the endpoint's identity alone (no identity patch);
    UserAssigned and "SystemAssigned, UserAssigned" take identity_ids. azurerm cannot set it, so
    the module patches it on through azapi (see the README).

    Set secured_by_perimeter = true to select SecuredByPerimeter for this endpoint.
    It takes precedence over public_network_access_enabled. Manage the perimeter association
    separately. The default is false.
  EOT
  type = map(object({
    kind                          = optional(string)
    description                   = optional(string)
    public_network_access_enabled = optional(bool, true)
    secured_by_perimeter          = optional(bool, false)

    identity = optional(object({
      type         = string
      identity_ids = optional(list(string))
    }))
  }))
  default = {}

  validation {
    condition     = alltrue([for e in values(var.data_collection_endpoints) : e.kind == null ? true : contains(["Linux", "Windows"], e.kind)])
    error_message = "data_collection_endpoints kind must be Linux or Windows when set."
  }

  validation {
    condition = alltrue([
      for e in values(var.data_collection_endpoints) :
      e.identity == null || contains(["None", "SystemAssigned", "UserAssigned", "SystemAssigned, UserAssigned"], try(e.identity.type, ""))
    ])
    error_message = "data_collection_endpoints identity.type must be None, SystemAssigned, UserAssigned or \"SystemAssigned, UserAssigned\" (leave identity unset for SystemAssigned)."
  }

  validation {
    condition = alltrue([
      for e in values(var.data_collection_endpoints) : e.identity == null ? true : (
        strcontains(try(e.identity.type, ""), "UserAssigned") ? length(coalesce(try(e.identity.identity_ids, null), [])) > 0 : length(coalesce(try(e.identity.identity_ids, null), [])) == 0
      )
    ])
    error_message = "data_collection_endpoints identity_ids is required for a UserAssigned identity type and not allowed for None or SystemAssigned."
  }
}

variable "data_collection_rule_associations" {
  description = <<-EOT
    Map of associations keyed by association name, binding a target resource (VM, VMSS, AKS
    node pool, Arc machine) to a rule or an endpoint. target_resource_id follows the pass-ids
    principle. Reference an in-module rule or endpoint by map key (rule / endpoint) or an
    external one by id (rule_id / endpoint_id); exactly one of the four per association. Azure
    requires an endpoint association to be named configurationAccessEndpoint, one per target.
  EOT
  type = map(object({
    target_resource_id = string

    rule        = optional(string)
    rule_id     = optional(string)
    endpoint    = optional(string)
    endpoint_id = optional(string)

    description = optional(string)
  }))
  default = {}

  validation {
    condition = alltrue([
      for a in values(var.data_collection_rule_associations) :
      length([for ref in [a.rule, a.rule_id, a.endpoint, a.endpoint_id] : ref if ref != null]) == 1
    ])
    error_message = "Each association needs exactly one of rule, rule_id, endpoint, or endpoint_id."
  }

  validation {
    condition = alltrue([
      for name, a in var.data_collection_rule_associations :
      (a.endpoint == null && a.endpoint_id == null) || name == "configurationAccessEndpoint"
    ])
    error_message = "Azure requires a data collection ENDPOINT association to be named configurationAccessEndpoint (one per target resource); rule associations are free-form (dcra-<purpose>)."
  }

  validation {
    condition = alltrue([
      for a in values(var.data_collection_rule_associations) :
      a.rule == null || contains(keys(var.data_collection_rules), coalesce(a.rule, "-"))
    ])
    error_message = "rule must reference a key of data_collection_rules."
  }

  validation {
    condition = alltrue([
      for a in values(var.data_collection_rule_associations) :
      a.endpoint == null || contains(keys(var.data_collection_endpoints), coalesce(a.endpoint, "-"))
    ])
    error_message = "endpoint must reference a key of data_collection_endpoints."
  }
}

variable "data_collection_rules" {
  description = <<-EOT
    Map of data collection rules keyed by name (dcr-...). The full typed surface: data_sources
    (all ten kinds), destinations (all eight kinds), data_flows with optional KQL transforms,
    and stream_declarations keyed by stream name for custom text or JSON streams. Reference an
    in-module endpoint by map key (data_collection_endpoint) or an external one by id
    (data_collection_endpoint_id). CUSTOM TABLE PREREQUISITE: a flow whose output stream is
    Custom-<Table>_CL needs that custom table to already exist in the destination workspace or
    ARM refuses the rule (InvalidPayload, table not available). The Libre DevOps
    log-analytics-workspace module creates custom tables natively (custom_tables, via
    azurerm_log_analytics_workspace_table_custom_log); reference its custom_table_ids so the
    table lands before the rule.
  EOT
  type = map(object({
    kind        = optional(string)
    description = optional(string)

    data_collection_endpoint    = optional(string)
    data_collection_endpoint_id = optional(string)

    identity = optional(object({
      type         = optional(string, "SystemAssigned")
      identity_ids = optional(list(string), [])
    }))

    stream_declarations = optional(map(object({
      columns = list(object({
        name = string
        type = string
      }))
    })), {})

    data_sources = optional(object({
      data_import = optional(object({
        event_hub_data_sources = list(object({
          name           = string
          stream         = string
          consumer_group = optional(string)
        }))
      }))

      extensions = optional(list(object({
        name               = string
        extension_name     = string
        streams            = list(string)
        extension_json     = optional(string)
        input_data_sources = optional(list(string))
      })), [])

      iis_logs = optional(list(object({
        name            = string
        streams         = list(string)
        log_directories = optional(list(string))
      })), [])

      log_files = optional(list(object({
        name          = string
        streams       = list(string)
        file_patterns = list(string)
        format        = optional(string, "text")

        settings = optional(object({
          text = object({
            record_start_timestamp_format = string
          })
        }))
      })), [])

      performance_counters = optional(list(object({
        name                          = string
        streams                       = list(string)
        counter_specifiers            = list(string)
        sampling_frequency_in_seconds = optional(number, 60)
      })), [])

      platform_telemetries = optional(list(object({
        name    = string
        streams = list(string)
      })), [])

      prometheus_forwarders = optional(list(object({
        name    = string
        streams = list(string)

        label_include_filters = optional(list(object({
          label = string
          value = string
        })), [])
      })), [])

      syslogs = optional(list(object({
        name           = string
        streams        = list(string)
        facility_names = list(string)
        log_levels     = list(string)
      })), [])

      windows_event_logs = optional(list(object({
        name           = string
        streams        = list(string)
        x_path_queries = list(string)
      })), [])

      windows_firewall_logs = optional(list(object({
        name    = string
        streams = list(string)
      })), [])
    }))

    destinations = object({
      azure_monitor_metrics = optional(object({
        name = string
      }))

      event_hub = optional(object({
        name         = string
        event_hub_id = string
      }))

      event_hub_direct = optional(object({
        name         = string
        event_hub_id = string
      }))

      log_analytics = optional(list(object({
        name                  = string
        workspace_resource_id = string
      })), [])

      monitor_accounts = optional(list(object({
        name               = string
        monitor_account_id = string
      })), [])

      storage_blobs = optional(list(object({
        name               = string
        storage_account_id = string
        container_name     = string
      })), [])

      storage_blobs_direct = optional(list(object({
        name               = string
        storage_account_id = string
        container_name     = string
      })), [])

      storage_tables_direct = optional(list(object({
        name               = string
        storage_account_id = string
        table_name         = string
      })), [])
    })

    data_flows = list(object({
      streams      = list(string)
      destinations = list(string)

      built_in_transform = optional(string)
      output_stream      = optional(string)
      transform_kql      = optional(string)
    }))
  }))
  default = {}

  validation {
    condition     = alltrue([for r in values(var.data_collection_rules) : r.kind == null ? true : contains(["Linux", "Windows", "AgentDirectToStore", "WorkspaceTransforms"], r.kind)])
    error_message = "data_collection_rules kind must be Linux, Windows, AgentDirectToStore, or WorkspaceTransforms when set."
  }

  validation {
    condition     = alltrue([for r in values(var.data_collection_rules) : length(r.data_flows) > 0])
    error_message = "Every data collection rule needs at least one data flow."
  }

  validation {
    condition = alltrue([
      for r in values(var.data_collection_rules) :
      !(r.data_collection_endpoint != null && r.data_collection_endpoint_id != null)
    ])
    error_message = "Set data_collection_endpoint (in-module key) or data_collection_endpoint_id (external id), not both."
  }

  validation {
    condition = alltrue([
      for r in values(var.data_collection_rules) :
      r.data_collection_endpoint == null || contains(keys(var.data_collection_endpoints), coalesce(r.data_collection_endpoint, "-"))
    ])
    error_message = "data_collection_endpoint must reference a key of data_collection_endpoints."
  }

  validation {
    condition = alltrue([
      for r in values(var.data_collection_rules) :
      (
        (r.destinations.azure_monitor_metrics != null ? 1 : 0) +
        (r.destinations.event_hub != null ? 1 : 0) +
        (r.destinations.event_hub_direct != null ? 1 : 0) +
        length(r.destinations.log_analytics) +
        length(r.destinations.monitor_accounts) +
        length(r.destinations.storage_blobs) +
        length(r.destinations.storage_blobs_direct) +
        length(r.destinations.storage_tables_direct)
      ) > 0
    ])
    error_message = "Every data collection rule needs at least one destination."
  }

  validation {
    condition = alltrue(flatten([
      for r in values(var.data_collection_rules) : [
        for pc in(r.data_sources == null ? [] : r.data_sources.performance_counters) :
        pc.sampling_frequency_in_seconds >= 1 && pc.sampling_frequency_in_seconds <= 1800
      ]
    ]))
    error_message = "performance_counters sampling_frequency_in_seconds must be between 1 and 1800."
  }

  validation {
    condition = alltrue(flatten([
      for r in values(var.data_collection_rules) : [
        for pc in(r.data_sources == null ? [] : r.data_sources.performance_counters) :
        !contains(pc.streams, "Microsoft-InsightsMetrics") || pc.sampling_frequency_in_seconds == 60
      ]
    ]))
    error_message = "Counters collected on the Microsoft-InsightsMetrics stream must sample at exactly 60 seconds (ARM refuses anything else with a bare InvalidPayload; caught live)."
  }

  validation {
    condition = alltrue(flatten([
      for r in values(var.data_collection_rules) : [
        for lf in(r.data_sources == null ? [] : r.data_sources.log_files) :
        contains(["text", "json"], lf.format)
      ]
    ]))
    error_message = "log_files format must be text or json."
  }
}

variable "location" {
  description = "Azure region for the data collection resources."
  type        = string
}

variable "resource_group_id" {
  description = "Id of the resource group to deploy into; the name is parsed from the id."
  type        = string
}

variable "tags" {
  description = "Tags applied to all resources."
  type        = map(string)
  default     = {}
}
