output "resource_group_name" {
  value = azurerm_resource_group.this.name
}

output "domain_name" {
  value = var.domain_name
}

output "domain_netbios_name" {
  value = var.domain_netbios_name
}

output "admin_username" {
  value = var.admin_username
}

output "admin_password" {
  description = "全 Windows VM 共通のローカル管理者パスワード (DC 昇格後はドメイン管理者 / DSRM も同じ)"
  value       = local.admin_password
  sensitive   = true
}

output "vnet_cidr" {
  value = var.vnet_cidr
}

output "squid_port" {
  value = local.squid_port
}

output "windows_vms" {
  description = "コンピュータ名 => { vm_name, ip }"
  value = { for k, v in azurerm_windows_virtual_machine.win : k => {
    vm_name   = v.name
    ip        = v.private_ip_address
    public_ip = v.public_ip_address
  } }
}

output "linux_vms" {
  description = "ホスト名 => { vm_name, ip }"
  value = { for k, v in azurerm_linux_virtual_machine.linux : k => {
    vm_name   = v.name
    ip        = v.private_ip_address
    public_ip = v.public_ip_address
  } }
}

output "rhel_members" {
  description = "RHEL メンバのホスト名一覧 (Yum サーバを除く)"
  value       = keys(var.rhel_members)
}
