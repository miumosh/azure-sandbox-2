output "resource_group_name" {
  value = azurerm_resource_group.this.name
}

output "vm_name" {
  value = azurerm_linux_virtual_machine.this.name
}

output "public_ip" {
  value = azurerm_public_ip.vm.ip_address
}

output "vm_principal_id" {
  description = "system-assigned MI のプリンシパル ID (Entra ログイン無効時は null)"
  value       = try(azurerm_linux_virtual_machine.this.identity[0].principal_id, null)
}
