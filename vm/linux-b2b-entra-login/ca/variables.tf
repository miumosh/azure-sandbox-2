variable "policy_state" {
  description = "enabled / disabled / enabledForReportingButNotEnforced (レポート専用)"
  type        = string
  default     = "enabled"

  validation {
    condition     = contains(["enabled", "disabled", "enabledForReportingButNotEnforced"], var.policy_state)
    error_message = "policy_state は enabled / disabled / enabledForReportingButNotEnforced のいずれか。"
  }
}

variable "guest_or_external_user_types" {
  description = <<-EOT
    対象にするゲスト / 外部ユーザの種類。
    既定は B2B コラボレーションゲスト (userType=Guest) のみ。
    b2bCollaborationMember を入れると MSA 由来 Member (テナント作成者など) も対象になるので注意。
  EOT
  type        = list(string)
  default     = ["b2bCollaborationGuest"]
}
