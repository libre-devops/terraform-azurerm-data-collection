<!--
  Keep the title and badges OUTSIDE the centered <div>: the Terraform Registry's markdown renderer
  does not parse markdown inside an HTML block, so a # heading or [![badge]] in the div renders as
  literal text on the registry. Only the logo (HTML) goes in the div.
-->
<div align="center">
  <a href="https://libredevops.org">
    <picture>
      <source media="(prefers-color-scheme: dark)" srcset="https://libredevops.org/assets/libre-devops-white.png">
      <img alt="Libre DevOps" src="https://libredevops.org/assets/libre-devops-black.png" width="300">
    </picture>
  </a>
</div>

# Terraform Azure Data Collection

Azure Monitor data collection endpoints, rules, and associations: the full typed DCR surface
(ten data source kinds, eight destination kinds, KQL transforms, custom streams) in three maps.

[![CI](https://github.com/libre-devops/terraform-azurerm-data-collection/actions/workflows/ci.yml/badge.svg)](https://github.com/libre-devops/terraform-azurerm-data-collection/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/libre-devops/terraform-azurerm-data-collection?sort=semver&label=release)](https://github.com/libre-devops/terraform-azurerm-data-collection/releases/latest)
[![Terraform Registry](https://img.shields.io/badge/registry-libre--devops-7B42BC?logo=terraform&logoColor=white)](https://registry.terraform.io/namespaces/libre-devops)
[![License](https://img.shields.io/github/license/libre-devops/terraform-azurerm-data-collection)](./LICENSE)

---

## Overview

Data collection rules are how everything reaches Azure Monitor now (the agent, custom logs, the
ingestion API, Prometheus), and the raw resource is a deep nest of blocks that most callers get
wrong somewhere between streams, destinations, and flows. The module keeps the full surface but
holds the invariants:

- **The whole DCR surface, typed**: all ten data source kinds (syslog, performance counters,
  windows event logs, extensions, log files, IIS logs, Prometheus forwarding, platform
  telemetry, firewall logs, event hub import), all eight destination kinds (Log Analytics,
  Azure Monitor metrics, monitor accounts, event hubs, storage blob and table variants), data
  flows with ingestion-time `transform_kql`, and custom stream declarations keyed by stream
  name.
- **Invariants held at plan time**: every rule needs at least one destination and one data
  flow; endpoint references are by in-module key or external id, never both; sampling
  frequencies stay in Azure's 1 to 1800 second window; kinds are validated.
- **Associations follow the pass-ids principle**: bind a rule or an endpoint to any target
  resource id, exactly one per association, and the Azure rule that an endpoint association
  must be named `configurationAccessEndpoint` is enforced before ARM would refuse it.
- **The endpoint story is honest**: `check` blocks surface every endpoint left on public
  network access (the workable default until an AMPLS fronts it) and every rule whose sources
  ingest through an endpoint it does not have.
- **Rules get a managed identity by default**: a system-assigned identity on every data
  collection rule unless `identity` is set. `identity = { type = "None" }` leaves a rule without
  one; `UserAssigned` takes `identity_ids`. azurerm takes one identity type on a rule, so
  `"SystemAssigned, UserAssigned"` is refused. An endpoint takes no managed identity: ARM accepts
  only `None` on `Microsoft.Insights/dataCollectionEndpoints`.
- **Composition-ready outputs**: ids, zipmaps, immutable ids (the `DCR-...` identifier agents
  and the ingestion API use), rule identities, and the endpoint's ingestion and configuration
  access URLs.

The examples are runnable: `minimal` ships syslog and performance counters to Log Analytics
through one endpoint; `complete` adds a Windows rule, transforms, managed identity, and both
association kinds proven against a real VM.

## Network security perimeter

Set `secured_by_perimeter = true` on an individual endpoint to send
`SecuredByPerimeter` to Azure. Configure its perimeter association and access rules
separately. This setting takes precedence over `public_network_access_enabled`.
By default the existing boolean still selects `Enabled` or `Disabled`. To opt out
and keep public access off, set both flags to `false`.

AzureRM reads both restricted modes as `false`. The module manages the exact ARM
value with a separate AzAPI update (`azapi_update_resource.endpoint_network_access`)
for each restricted endpoint, at the api-version in `data_collection_endpoint_api_version`
(default `2023-03-11`). Enabling public access again is handled by AzureRM.

## Upgrading from 5.1.0 to 5.2.0

**Rules get a system-assigned identity.** Every data collection rule now gets a system-assigned
managed identity unless `identity` is set. An existing rule that had no identity gets an in-place
update that adds one on the next apply; the rule is not replaced, so its id and immutable id stay
the same. To keep a rule without one, set `identity = { type = "None" }` on it:

```hcl
data_collection_rules = {
  "dcr-ldo-uks-prd-001" = {
    identity = { type = "None" }
    # ...
  }
}
```

`identity.type` is now required when `identity` is set, so `identity = {}`, which meant
SystemAssigned in 5.1.0, is now refused: leave `identity` unset instead. 5.2.0 also checks at plan
time what the provider refused at apply: `identity.type` must be `None`, `SystemAssigned` or
`UserAssigned`, and `identity_ids` is required for `UserAssigned` and not allowed for the others.

**The endpoint identity is gone.** 5.1.0 patched a system-assigned identity onto every data
collection endpoint by default. It never worked: ARM refuses any identity on
`Microsoft.Insights/dataCollectionEndpoints` ("The supported types are 'None'"), so every endpoint
left on the default failed at apply. 5.2.0 removes the patch
(`azapi_update_resource.data_collection_endpoint_identity`), the endpoint `identity` input and the
`data_collection_endpoint_principal_ids` output.

- `identity` on an endpoint is no longer an input. Terraform drops an attribute the type does not
  declare without an error, so a leftover `identity` on an endpoint is ignored; remove it.
- A plan from a 5.1.0 state can show `azapi_update_resource.data_collection_endpoint_identity`
  to destroy. Destroying an `azapi_update_resource` changes nothing in Azure.
- Remove any reference to the `data_collection_endpoint_principal_ids` output.

**Endpoint network access.** `secured_by_perimeter` is new: see
[Network security perimeter](#network-security-perimeter). An endpoint with
`public_network_access_enabled = false` gets an `azapi_update_resource.endpoint_network_access` in
state on the next apply, which writes `Disabled`, the value Azure already holds.

**Ordering.** That update is a second write on an endpoint straight after its create. The module's
rules and associations, and every output that hands an endpoint on (`data_collection_endpoint_ids`,
its zipmap and `data_collection_endpoints`), wait for it, so a rule, a private link scope or a
perimeter association that takes an endpoint from this module starts only after the module has
finished writing to it.

## Upgrading from 5.0.1 to 5.1.0

5.1.0 adds the `azure/azapi` provider as a requirement, so run `terraform init -upgrade` and the
lock file gains it. Its endpoint identity fails on every endpoint create (see the 5.2.0 notes
above): go straight to 5.2.0.

<!-- BEGIN_TF_DOCS -->
## Requirements

| Name | Version |
| ---- | ------- |
| <a name="requirement_terraform"></a> [terraform](#requirement\_terraform) | >= 1.17.0, < 2.0.0 |
| <a name="requirement_azapi"></a> [azapi](#requirement\_azapi) | >= 2.0.0, < 3.0.0 |
| <a name="requirement_azurerm"></a> [azurerm](#requirement\_azurerm) | >= 5.0.0, < 6.0.0 |

## Providers

| Name | Version |
| ---- | ------- |
| <a name="provider_azapi"></a> [azapi](#provider\_azapi) | >= 2.0.0, < 3.0.0 |
| <a name="provider_azurerm"></a> [azurerm](#provider\_azurerm) | >= 5.0.0, < 6.0.0 |

## Modules

No modules.

## Resources

| Name | Type |
| ---- | ---- |
| [azapi_update_resource.endpoint_network_access](https://registry.terraform.io/providers/azure/azapi/latest/docs/resources/update_resource) | resource |
| [azurerm_monitor_data_collection_endpoint.this](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/monitor_data_collection_endpoint) | resource |
| [azurerm_monitor_data_collection_rule.this](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/monitor_data_collection_rule) | resource |
| [azurerm_monitor_data_collection_rule_association.this](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/monitor_data_collection_rule_association) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_data_collection_endpoint_api_version"></a> [data\_collection\_endpoint\_api\_version](#input\_data\_collection\_endpoint\_api\_version) | API version of Microsoft.Insights/dataCollectionEndpoints for the endpoint network access<br/>update. It uses azapi\_update\_resource, which azapi does not validate against its embedded<br/>schema, so a newer version works without a schema\_validation\_enabled switch; ARM checks the<br/>body on the PUT. | `string` | `"2023-03-11"` | no |
| <a name="input_data_collection_endpoints"></a> [data\_collection\_endpoints](#input\_data\_collection\_endpoints) | Map of data collection endpoints keyed by name (dce-...). Endpoints front the ingestion and<br/>configuration access paths for data collection rules: rules that use stream declarations,<br/>log files, IIS logs, or Prometheus forwarding need one, and AMPLS private ingestion scopes<br/>one. public\_network\_access\_enabled defaults to true because a private endpoint only works<br/>once an AMPLS (monitor-private-link-scope module) fronts it; flip it off when that plumbing<br/>exists. An endpoint takes no managed identity: ARM accepts only None on<br/>Microsoft.Insights/dataCollectionEndpoints.<br/><br/>Set secured\_by\_perimeter = true to select SecuredByPerimeter for this endpoint.<br/>It takes precedence over public\_network\_access\_enabled. Manage the perimeter association<br/>separately. The default is false. | <pre>map(object({<br/>    kind                          = optional(string)<br/>    description                   = optional(string)<br/>    public_network_access_enabled = optional(bool, true)<br/>    secured_by_perimeter          = optional(bool, false)<br/>  }))</pre> | `{}` | no |
| <a name="input_data_collection_rule_associations"></a> [data\_collection\_rule\_associations](#input\_data\_collection\_rule\_associations) | Map of associations keyed by association name, binding a target resource (VM, VMSS, AKS<br/>node pool, Arc machine) to a rule or an endpoint. target\_resource\_id follows the pass-ids<br/>principle. Reference an in-module rule or endpoint by map key (rule / endpoint) or an<br/>external one by id (rule\_id / endpoint\_id); exactly one of the four per association. Azure<br/>requires an endpoint association to be named configurationAccessEndpoint, one per target. | <pre>map(object({<br/>    target_resource_id = string<br/><br/>    rule        = optional(string)<br/>    rule_id     = optional(string)<br/>    endpoint    = optional(string)<br/>    endpoint_id = optional(string)<br/><br/>    description = optional(string)<br/>  }))</pre> | `{}` | no |
| <a name="input_data_collection_rules"></a> [data\_collection\_rules](#input\_data\_collection\_rules) | Map of data collection rules keyed by name (dcr-...). The full typed surface: data\_sources<br/>(all ten kinds), destinations (all eight kinds), data\_flows with optional KQL transforms,<br/>and stream\_declarations keyed by stream name for custom text or JSON streams. Reference an<br/>in-module endpoint by map key (data\_collection\_endpoint) or an external one by id<br/>(data\_collection\_endpoint\_id). CUSTOM TABLE PREREQUISITE: a flow whose output stream is<br/>Custom-<Table>\_CL needs that custom table to already exist in the destination workspace or<br/>ARM refuses the rule (InvalidPayload, table not available). The Libre DevOps<br/>log-analytics-workspace module creates custom tables natively (custom\_tables, via<br/>azurerm\_log\_analytics\_workspace\_table\_custom\_log); reference its custom\_table\_ids so the<br/>table lands before the rule.<br/><br/>identity: unset means SystemAssigned; { type = "None" } leaves the rule with no identity;<br/>UserAssigned takes identity\_ids. azurerm takes one identity type on a rule, so<br/>"SystemAssigned, UserAssigned" is refused. | <pre>map(object({<br/>    kind        = optional(string)<br/>    description = optional(string)<br/><br/>    data_collection_endpoint    = optional(string)<br/>    data_collection_endpoint_id = optional(string)<br/><br/>    # Identity. Unset means SystemAssigned; type "None" means no identity.<br/>    identity = optional(object({<br/>      type         = string<br/>      identity_ids = optional(list(string))<br/>    }))<br/><br/>    stream_declarations = optional(map(object({<br/>      columns = list(object({<br/>        name = string<br/>        type = string<br/>      }))<br/>    })), {})<br/><br/>    data_sources = optional(object({<br/>      data_import = optional(object({<br/>        event_hub_data_sources = list(object({<br/>          name           = string<br/>          stream         = string<br/>          consumer_group = optional(string)<br/>        }))<br/>      }))<br/><br/>      extensions = optional(list(object({<br/>        name               = string<br/>        extension_name     = string<br/>        streams            = list(string)<br/>        extension_json     = optional(string)<br/>        input_data_sources = optional(list(string))<br/>      })), [])<br/><br/>      iis_logs = optional(list(object({<br/>        name            = string<br/>        streams         = list(string)<br/>        log_directories = optional(list(string))<br/>      })), [])<br/><br/>      log_files = optional(list(object({<br/>        name          = string<br/>        streams       = list(string)<br/>        file_patterns = list(string)<br/>        format        = optional(string, "text")<br/><br/>        settings = optional(object({<br/>          text = object({<br/>            record_start_timestamp_format = string<br/>          })<br/>        }))<br/>      })), [])<br/><br/>      performance_counters = optional(list(object({<br/>        name                          = string<br/>        streams                       = list(string)<br/>        counter_specifiers            = list(string)<br/>        sampling_frequency_in_seconds = optional(number, 60)<br/>      })), [])<br/><br/>      platform_telemetries = optional(list(object({<br/>        name    = string<br/>        streams = list(string)<br/>      })), [])<br/><br/>      prometheus_forwarders = optional(list(object({<br/>        name    = string<br/>        streams = list(string)<br/><br/>        label_include_filters = optional(list(object({<br/>          label = string<br/>          value = string<br/>        })), [])<br/>      })), [])<br/><br/>      syslogs = optional(list(object({<br/>        name           = string<br/>        streams        = list(string)<br/>        facility_names = list(string)<br/>        log_levels     = list(string)<br/>      })), [])<br/><br/>      windows_event_logs = optional(list(object({<br/>        name           = string<br/>        streams        = list(string)<br/>        x_path_queries = list(string)<br/>      })), [])<br/><br/>      windows_firewall_logs = optional(list(object({<br/>        name    = string<br/>        streams = list(string)<br/>      })), [])<br/>    }))<br/><br/>    destinations = object({<br/>      azure_monitor_metrics = optional(object({<br/>        name = string<br/>      }))<br/><br/>      event_hub = optional(object({<br/>        name         = string<br/>        event_hub_id = string<br/>      }))<br/><br/>      event_hub_direct = optional(object({<br/>        name         = string<br/>        event_hub_id = string<br/>      }))<br/><br/>      log_analytics = optional(list(object({<br/>        name                  = string<br/>        workspace_resource_id = string<br/>      })), [])<br/><br/>      monitor_accounts = optional(list(object({<br/>        name               = string<br/>        monitor_account_id = string<br/>      })), [])<br/><br/>      storage_blobs = optional(list(object({<br/>        name               = string<br/>        storage_account_id = string<br/>        container_name     = string<br/>      })), [])<br/><br/>      storage_blobs_direct = optional(list(object({<br/>        name               = string<br/>        storage_account_id = string<br/>        container_name     = string<br/>      })), [])<br/><br/>      storage_tables_direct = optional(list(object({<br/>        name               = string<br/>        storage_account_id = string<br/>        table_name         = string<br/>      })), [])<br/>    })<br/><br/>    data_flows = list(object({<br/>      streams      = list(string)<br/>      destinations = list(string)<br/><br/>      built_in_transform = optional(string)<br/>      output_stream      = optional(string)<br/>      transform_kql      = optional(string)<br/>    }))<br/>  }))</pre> | `{}` | no |
| <a name="input_location"></a> [location](#input\_location) | Azure region for the data collection resources. | `string` | n/a | yes |
| <a name="input_resource_group_id"></a> [resource\_group\_id](#input\_resource\_group\_id) | Id of the resource group to deploy into; the name is parsed from the id. | `string` | n/a | yes |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags applied to all resources. | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_data_collection_endpoint_ids"></a> [data\_collection\_endpoint\_ids](#output\_data\_collection\_endpoint\_ids) | Map of data collection endpoint name to its id. |
| <a name="output_data_collection_endpoint_ids_zipmap"></a> [data\_collection\_endpoint\_ids\_zipmap](#output\_data\_collection\_endpoint\_ids\_zipmap) | Map of data collection endpoint name to {name, id} for easy composition. |
| <a name="output_data_collection_endpoints"></a> [data\_collection\_endpoints](#output\_data\_collection\_endpoints) | Map of endpoint name to its useful attributes: id, immutable id, and the configuration access, logs ingestion, and metrics ingestion endpoints. |
| <a name="output_data_collection_rule_association_ids"></a> [data\_collection\_rule\_association\_ids](#output\_data\_collection\_rule\_association\_ids) | Map of association name to its id. |
| <a name="output_data_collection_rule_identities"></a> [data\_collection\_rule\_identities](#output\_data\_collection\_rule\_identities) | Map of rule name to its managed identity principal and tenant ids, for rules that have one. |
| <a name="output_data_collection_rule_ids"></a> [data\_collection\_rule\_ids](#output\_data\_collection\_rule\_ids) | Map of data collection rule name to its id. |
| <a name="output_data_collection_rule_ids_zipmap"></a> [data\_collection\_rule\_ids\_zipmap](#output\_data\_collection\_rule\_ids\_zipmap) | Map of data collection rule name to {name, id} for easy composition. |
| <a name="output_data_collection_rule_immutable_ids"></a> [data\_collection\_rule\_immutable\_ids](#output\_data\_collection\_rule\_immutable\_ids) | Map of rule name to its immutable id (the DCR-... identifier agents and ingestion APIs use). |
<!-- END_TF_DOCS -->
