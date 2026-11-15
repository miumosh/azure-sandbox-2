# ============================================================================
# 入力変数
# ============================================================================
variable "subscription_id" {
  description = "デプロイ先の Subscription ID"
  type        = string
}

variable "location" {
  description = "リージョン (CLI 検証と同じ japaneast)"
  type        = string
  default     = "japaneast"
}

# vnet/flowlog の terraform.tfvars をそのまま流用できるように受け口だけ用意する (未使用)
variable "storage_public_network_access" {
  type    = string
  default = "Disabled"
}
variable "storage_bypass_azure_services" {
  type    = bool
  default = true
}
variable "allowed_client_ips" {
  type    = list(string)
  default = []
}
variable "network_watcher" {
  type = object({
    name                = optional(string)
    resource_group_name = optional(string, "NetworkWatcherRG")
  })
  default = {}
}
variable "create_test_vm" {
  type    = bool
  default = true
}
