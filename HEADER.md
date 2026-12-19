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
