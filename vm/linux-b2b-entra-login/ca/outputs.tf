output "policy_id" {
  value = azuread_conditional_access_policy.block_guest_linux_vm.id
}

output "linux_vm_sign_in_app" {
  value = local.linux_vm_sign_in_app_id
}
