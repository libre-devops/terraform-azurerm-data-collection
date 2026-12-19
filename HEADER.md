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
