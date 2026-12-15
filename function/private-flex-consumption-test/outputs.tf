output "resource_group_name" {
  value = azurerm_resource_group.this.name
}

output "function_app_name" {
  value = azurerm_function_app_flex_consumption.this.name
}

output "function_app_id" {
  value = azurerm_function_app_flex_consumption.this.id
}

output "function_default_hostname" {
  value = azurerm_function_app_flex_consumption.this.default_hostname
}

output "storage_account_name" {
  value = azurerm_storage_account.this.name
}

output "package_container" {
  value = azurerm_storage_container.package.name
}

output "output_container" {
  value = azurerm_storage_container.output.name
}

output "vm_name" {
  value = azurerm_linux_virtual_machine.build.name
}

output "log_analytics_workspace_id" {
  description = "az monitor log-analytics query --workspace に渡す customerId"
  value       = azurerm_log_analytics_workspace.this.workspace_id
}

output "subnets" {
  value = {
    func_out = local.subnet_func
    pe       = local.subnet_pe
    vm       = local.subnet_vm
  }
}

output "pattern" {
  description = "現在の検証パターン"
  value = {
    function_inbound = var.function_inbound
    pe_nsg           = var.pe_nsg
    storage_inbound  = var.storage_inbound
  }
}
