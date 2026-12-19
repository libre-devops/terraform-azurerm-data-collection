output "data_collection_endpoint_ids" {
  description = "Map of data collection endpoint name to its id."
  value       = { for k, v in azurerm_monitor_data_collection_endpoint.this : k => v.id }
}

output "data_collection_endpoint_ids_zipmap" {
  description = "Map of data collection endpoint name to {name, id} for easy composition."
  value       = { for k, v in azurerm_monitor_data_collection_endpoint.this : k => { name = v.name, id = v.id } }
}

output "data_collection_endpoint_principal_ids" {
  description = "Map of data collection endpoint name to the principal id of its system-assigned identity, set by the module's azapi identity patch (null where the endpoint has no system-assigned identity, or identity.type is None)."
  value = { for k in keys(azurerm_monitor_data_collection_endpoint.this) : k => (
    strcontains(try(local.endpoint_identities[k].type, "None"), "SystemAssigned")
    ? azapi_update_resource.data_collection_endpoint_identity[k].output.principal_id
    : null
  ) }
}

output "data_collection_endpoints" {
  description = "Map of endpoint name to its useful attributes: id, immutable id, and the configuration access, logs ingestion, and metrics ingestion endpoints."
  value = { for k, v in azurerm_monitor_data_collection_endpoint.this : k => {
    id                            = v.id
    immutable_id                  = v.immutable_id
    configuration_access_endpoint = v.configuration_access_endpoint
    logs_ingestion_endpoint       = v.logs_ingestion_endpoint
    metrics_ingestion_endpoint    = v.metrics_ingestion_endpoint
  } }
}

output "data_collection_rule_association_ids" {
  description = "Map of association name to its id."
  value       = { for k, v in azurerm_monitor_data_collection_rule_association.this : k => v.id }
}

output "data_collection_rule_identities" {
  description = "Map of rule name to its managed identity principal and tenant ids, for rules that have one."
  value = { for k, v in azurerm_monitor_data_collection_rule.this : k => {
    principal_id = try(v.identity[0].principal_id, null)
    tenant_id    = try(v.identity[0].tenant_id, null)
  } if length(v.identity) > 0 }
}

output "data_collection_rule_ids" {
  description = "Map of data collection rule name to its id."
  value       = { for k, v in azurerm_monitor_data_collection_rule.this : k => v.id }
}

output "data_collection_rule_ids_zipmap" {
  description = "Map of data collection rule name to {name, id} for easy composition."
  value       = { for k, v in azurerm_monitor_data_collection_rule.this : k => { name = v.name, id = v.id } }
}

output "data_collection_rule_immutable_ids" {
  description = "Map of rule name to its immutable id (the DCR-... identifier agents and ingestion APIs use)."
  value       = { for k, v in azurerm_monitor_data_collection_rule.this : k => v.immutable_id }
}
