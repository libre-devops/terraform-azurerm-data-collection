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
- **Endpoints get a managed identity by default**: a system-assigned identity on every data
  collection endpoint, which a network security perimeter needs. azurerm cannot set it, so the
  module patches it on through azapi (see below).
- **Composition-ready outputs**: ids, zipmaps, immutable ids (the `DCR-...` identifier agents
  and the ingestion API use), rule identities, endpoint identity principal ids, and the
  endpoint's ingestion and configuration access URLs.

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
value with a separate AzAPI update for each restricted endpoint, including those
with `identity.type = "None"`. A private endpoint can therefore gain an update
in state when upgrading. Enabling public access again is handled by AzureRM.

## Data collection endpoint identity (azapi patch)

azurerm 5.16.0's `azurerm_monitor_data_collection_endpoint` has no `identity` block, although ARM
supports one on `Microsoft.Insights/dataCollectionEndpoints` (api-version 2023-03-11). A data
collection endpoint in a network security perimeter needs one: Learn's
[Transition to a network security perimeter](https://learn.microsoft.com/azure/private-link/network-security-perimeter-transition)
says "Managed identity needs to be assigned on resources for perimeter access", and the portal
warns that only managed identity authenticated requests are allowed between resources in a
perimeter. So the module keeps the azurerm endpoint and adds the identity with an azapi patch:
one `azapi_update_resource` per endpoint that reads the endpoint, sets `identity` and PUTs it
back.

- **The default.** `identity` unset on an endpoint means `SystemAssigned`. `{ type = "None" }`
  skips the identity patch for that endpoint. `UserAssigned` and `"SystemAssigned, UserAssigned"` take
  `identity_ids` and pass through as `identity.type` and `identity.userAssignedIdentities`.
  `data_collection_endpoint_principal_ids` maps each endpoint to its system-assigned principal
  id (null where it has none).
- **What it means for callers.** The module now needs the `azure/azapi` provider (`>= 2.0.0,
  < 3.0.0`). Terraform installs it on `init`; it reads the same `ARM_*` environment variables
  and Azure CLI login as azurerm, so a `provider "azapi" {}` block is only needed to set options
  such as `use_oidc` explicitly. The patch's api-version is `data_collection_endpoint_api_version`
  (default `2023-03-11`). `azapi_update_resource` has no `schema_validation_enabled` switch, so
  there is none here. It does keep only the properties its embedded schema knows, and
  `dataCollectionEndpoints@2023-03-11` has `identity` in that schema.
- **azurerm updates keep the identity.** azurerm 5.16.0 updates an endpoint by reading it,
  changing only the arguments that changed (tags, description, kind, public network access) and
  PUTting the whole model back, and that model (`insights/2023-03-11`) carries `identity`. A tag
  change does not drop it. If the identity goes anyway (removed outside Terraform), the patch
  reads the endpoint on every plan with `ignore_missing_property = false`, so the next plan
  shows the drift and the next apply puts it back. An endpoint that is replaced (a new
  `location`) comes back under the same id with no identity, so the patch is replaced with it
  (`replace_triggered_by`) and runs again in the same apply.
- **Opting out later.** `azapi_update_resource` does nothing on destroy: the properties it set stay
  as they are. Setting `{ type = "None" }` on an endpoint that already has the identity stops the
  module managing it but leaves the identity on the endpoint; remove it in Azure if it must go.

A full azapi version of this module, with the same interface and the identity on the endpoint
itself, is [`libre-devops/terraform-azapi-data-collection`](https://github.com/libre-devops/terraform-azapi-data-collection).
Switching to it is a source change: it carries `moved` blocks from this module's resources and a
`removed` block that drops this patch from state without touching the endpoint.

## Upgrading from 5.0.1 to 5.1.0

5.1.0 gives every data collection endpoint a system-assigned identity by default.

- **Run `terraform init -upgrade`.** The module now requires the `azure/azapi` provider as well as
  azurerm, so the lock file gains it.
- **Existing endpoints get an identity on the next apply.** The plan shows one
  `azapi_update_resource.data_collection_endpoint_identity` to create per endpoint and no change
  to the azurerm endpoints, rules or associations. The endpoint is updated in place, not
  replaced, so its id, immutable id and ingestion URLs stay the same.
- **To keep an endpoint without one**, set `identity = { type = "None" }` on it before applying.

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
| [azapi_update_resource.data_collection_endpoint_identity](https://registry.terraform.io/providers/azure/azapi/latest/docs/resources/update_resource) | resource |
| [azapi_update_resource.endpoint_network_access](https://registry.terraform.io/providers/azure/azapi/latest/docs/resources/update_resource) | resource |
| [azurerm_monitor_data_collection_endpoint.this](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/monitor_data_collection_endpoint) | resource |
| [azurerm_monitor_data_collection_rule.this](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/monitor_data_collection_rule) | resource |
| [azurerm_monitor_data_collection_rule_association.this](https://registry.terraform.io/providers/hashicorp/azurerm/latest/docs/resources/monitor_data_collection_rule_association) | resource |

## Inputs

| Name | Description | Type | Default | Required |
| ---- | ----------- | ---- | ------- | :------: |
| <a name="input_data_collection_endpoint_api_version"></a> [data\_collection\_endpoint\_api\_version](#input\_data\_collection\_endpoint\_api\_version) | API version of Microsoft.Insights/dataCollectionEndpoints for the endpoint identity and network access<br/>updates. Both use azapi\_update\_resource, which azapi does not validate against its embedded<br/>schema, so a newer version works without a schema\_validation\_enabled switch; ARM checks the<br/>body on the PUT. | `string` | `"2023-03-11"` | no |
| <a name="input_data_collection_endpoints"></a> [data\_collection\_endpoints](#input\_data\_collection\_endpoints) | Map of data collection endpoints keyed by name (dce-...). Endpoints front the ingestion and<br/>configuration access paths for data collection rules: rules that use stream declarations,<br/>log files, IIS logs, or Prometheus forwarding need one, and AMPLS private ingestion scopes<br/>one. public\_network\_access\_enabled defaults to true because a private endpoint only works<br/>once an AMPLS (monitor-private-link-scope module) fronts it; flip it off when that plumbing<br/>exists. identity: unset means SystemAssigned, which a network security perimeter needs for<br/>intra-perimeter access; type "None" leaves the endpoint's identity alone (no identity patch);<br/>UserAssigned and "SystemAssigned, UserAssigned" take identity\_ids. azurerm cannot set it, so<br/>the module patches it on through azapi (see the README).<br/><br/>Set secured\_by\_perimeter = true to select SecuredByPerimeter for this endpoint.<br/>It takes precedence over public\_network\_access\_enabled. Manage the perimeter association<br/>separately. The default is false. | <pre>map(object({<br/>    kind                          = optional(string)<br/>    description                   = optional(string)<br/>    public_network_access_enabled = optional(bool, true)<br/>    secured_by_perimeter          = optional(bool, false)<br/><br/>    identity = optional(object({<br/>      type         = string<br/>      identity_ids = optional(list(string))<br/>    }))<br/>  }))</pre> | `{}` | no |
| <a name="input_data_collection_rule_associations"></a> [data\_collection\_rule\_associations](#input\_data\_collection\_rule\_associations) | Map of associations keyed by association name, binding a target resource (VM, VMSS, AKS<br/>node pool, Arc machine) to a rule or an endpoint. target\_resource\_id follows the pass-ids<br/>principle. Reference an in-module rule or endpoint by map key (rule / endpoint) or an<br/>external one by id (rule\_id / endpoint\_id); exactly one of the four per association. Azure<br/>requires an endpoint association to be named configurationAccessEndpoint, one per target. | <pre>map(object({<br/>    target_resource_id = string<br/><br/>    rule        = optional(string)<br/>    rule_id     = optional(string)<br/>    endpoint    = optional(string)<br/>    endpoint_id = optional(string)<br/><br/>    description = optional(string)<br/>  }))</pre> | `{}` | no |
| <a name="input_data_collection_rules"></a> [data\_collection\_rules](#input\_data\_collection\_rules) | Map of data collection rules keyed by name (dcr-...). The full typed surface: data\_sources<br/>(all ten kinds), destinations (all eight kinds), data\_flows with optional KQL transforms,<br/>and stream\_declarations keyed by stream name for custom text or JSON streams. Reference an<br/>in-module endpoint by map key (data\_collection\_endpoint) or an external one by id<br/>(data\_collection\_endpoint\_id). CUSTOM TABLE PREREQUISITE: a flow whose output stream is<br/>Custom-<Table>\_CL needs that custom table to already exist in the destination workspace or<br/>ARM refuses the rule (InvalidPayload, table not available). The Libre DevOps<br/>log-analytics-workspace module creates custom tables natively (custom\_tables, via<br/>azurerm\_log\_analytics\_workspace\_table\_custom\_log); reference its custom\_table\_ids so the<br/>table lands before the rule. | <pre>map(object({<br/>    kind        = optional(string)<br/>    description = optional(string)<br/><br/>    data_collection_endpoint    = optional(string)<br/>    data_collection_endpoint_id = optional(string)<br/><br/>    identity = optional(object({<br/>      type         = optional(string, "SystemAssigned")<br/>      identity_ids = optional(list(string), [])<br/>    }))<br/><br/>    stream_declarations = optional(map(object({<br/>      columns = list(object({<br/>        name = string<br/>        type = string<br/>      }))<br/>    })), {})<br/><br/>    data_sources = optional(object({<br/>      data_import = optional(object({<br/>        event_hub_data_sources = list(object({<br/>          name           = string<br/>          stream         = string<br/>          consumer_group = optional(string)<br/>        }))<br/>      }))<br/><br/>      extensions = optional(list(object({<br/>        name               = string<br/>        extension_name     = string<br/>        streams            = list(string)<br/>        extension_json     = optional(string)<br/>        input_data_sources = optional(list(string))<br/>      })), [])<br/><br/>      iis_logs = optional(list(object({<br/>        name            = string<br/>        streams         = list(string)<br/>        log_directories = optional(list(string))<br/>      })), [])<br/><br/>      log_files = optional(list(object({<br/>        name          = string<br/>        streams       = list(string)<br/>        file_patterns = list(string)<br/>        format        = optional(string, "text")<br/><br/>        settings = optional(object({<br/>          text = object({<br/>            record_start_timestamp_format = string<br/>          })<br/>        }))<br/>      })), [])<br/><br/>      performance_counters = optional(list(object({<br/>        name                          = string<br/>        streams                       = list(string)<br/>        counter_specifiers            = list(string)<br/>        sampling_frequency_in_seconds = optional(number, 60)<br/>      })), [])<br/><br/>      platform_telemetries = optional(list(object({<br/>        name    = string<br/>        streams = list(string)<br/>      })), [])<br/><br/>      prometheus_forwarders = optional(list(object({<br/>        name    = string<br/>        streams = list(string)<br/><br/>        label_include_filters = optional(list(object({<br/>          label = string<br/>          value = string<br/>        })), [])<br/>      })), [])<br/><br/>      syslogs = optional(list(object({<br/>        name           = string<br/>        streams        = list(string)<br/>        facility_names = list(string)<br/>        log_levels     = list(string)<br/>      })), [])<br/><br/>      windows_event_logs = optional(list(object({<br/>        name           = string<br/>        streams        = list(string)<br/>        x_path_queries = list(string)<br/>      })), [])<br/><br/>      windows_firewall_logs = optional(list(object({<br/>        name    = string<br/>        streams = list(string)<br/>      })), [])<br/>    }))<br/><br/>    destinations = object({<br/>      azure_monitor_metrics = optional(object({<br/>        name = string<br/>      }))<br/><br/>      event_hub = optional(object({<br/>        name         = string<br/>        event_hub_id = string<br/>      }))<br/><br/>      event_hub_direct = optional(object({<br/>        name         = string<br/>        event_hub_id = string<br/>      }))<br/><br/>      log_analytics = optional(list(object({<br/>        name                  = string<br/>        workspace_resource_id = string<br/>      })), [])<br/><br/>      monitor_accounts = optional(list(object({<br/>        name               = string<br/>        monitor_account_id = string<br/>      })), [])<br/><br/>      storage_blobs = optional(list(object({<br/>        name               = string<br/>        storage_account_id = string<br/>        container_name     = string<br/>      })), [])<br/><br/>      storage_blobs_direct = optional(list(object({<br/>        name               = string<br/>        storage_account_id = string<br/>        container_name     = string<br/>      })), [])<br/><br/>      storage_tables_direct = optional(list(object({<br/>        name               = string<br/>        storage_account_id = string<br/>        table_name         = string<br/>      })), [])<br/>    })<br/><br/>    data_flows = list(object({<br/>      streams      = list(string)<br/>      destinations = list(string)<br/><br/>      built_in_transform = optional(string)<br/>      output_stream      = optional(string)<br/>      transform_kql      = optional(string)<br/>    }))<br/>  }))</pre> | `{}` | no |
| <a name="input_location"></a> [location](#input\_location) | Azure region for the data collection resources. | `string` | n/a | yes |
| <a name="input_resource_group_id"></a> [resource\_group\_id](#input\_resource\_group\_id) | Id of the resource group to deploy into; the name is parsed from the id. | `string` | n/a | yes |
| <a name="input_tags"></a> [tags](#input\_tags) | Tags applied to all resources. | `map(string)` | `{}` | no |

## Outputs

| Name | Description |
| ---- | ----------- |
| <a name="output_data_collection_endpoint_ids"></a> [data\_collection\_endpoint\_ids](#output\_data\_collection\_endpoint\_ids) | Map of data collection endpoint name to its id. |
| <a name="output_data_collection_endpoint_ids_zipmap"></a> [data\_collection\_endpoint\_ids\_zipmap](#output\_data\_collection\_endpoint\_ids\_zipmap) | Map of data collection endpoint name to {name, id} for easy composition. |
| <a name="output_data_collection_endpoint_principal_ids"></a> [data\_collection\_endpoint\_principal\_ids](#output\_data\_collection\_endpoint\_principal\_ids) | Map of data collection endpoint name to the principal id of its system-assigned identity, set by the module's azapi identity patch (null where the endpoint has no system-assigned identity, or identity.type is None). |
| <a name="output_data_collection_endpoints"></a> [data\_collection\_endpoints](#output\_data\_collection\_endpoints) | Map of endpoint name to its useful attributes: id, immutable id, and the configuration access, logs ingestion, and metrics ingestion endpoints. |
| <a name="output_data_collection_rule_association_ids"></a> [data\_collection\_rule\_association\_ids](#output\_data\_collection\_rule\_association\_ids) | Map of association name to its id. |
| <a name="output_data_collection_rule_identities"></a> [data\_collection\_rule\_identities](#output\_data\_collection\_rule\_identities) | Map of rule name to its managed identity principal and tenant ids, for rules that have one. |
| <a name="output_data_collection_rule_ids"></a> [data\_collection\_rule\_ids](#output\_data\_collection\_rule\_ids) | Map of data collection rule name to its id. |
| <a name="output_data_collection_rule_ids_zipmap"></a> [data\_collection\_rule\_ids\_zipmap](#output\_data\_collection\_rule\_ids\_zipmap) | Map of data collection rule name to {name, id} for easy composition. |
| <a name="output_data_collection_rule_immutable_ids"></a> [data\_collection\_rule\_immutable\_ids](#output\_data\_collection\_rule\_immutable\_ids) | Map of rule name to its immutable id (the DCR-... identifier agents and ingestion APIs use). |
<!-- END_TF_DOCS -->
