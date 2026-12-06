output "resource_group_name" {
  value = azurerm_resource_group.this.name
}

output "log_analytics_workspace_id" {
  value = azurerm_log_analytics_workspace.this.id
}

output "log_analytics_workspace_customer_id" {
  description = "az monitor log-analytics query -w に渡す ID"
  value       = azurerm_log_analytics_workspace.this.workspace_id
}

output "automation_id" {
  value = azurerm_security_center_automation.export_to_workspace.id
}
