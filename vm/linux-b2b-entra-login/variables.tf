variable "subscription_id" {
  description = "検証対象のサブスクリプション ID"
  type        = string
}

variable "location" {
  description = "リージョン"
  type        = string
  default     = "japaneast"
}

variable "vm_size" {
  description = "VM サイズ。既存 VM に拡張を後付けする場合はメモリ 1GB 以上が必須"
  type        = string
  default     = "Standard_B2s"
}

variable "allowed_ssh_source_cidr" {
  description = "SSH (22/tcp) を許可する送信元 (自分のグローバル IP/32)"
  type        = string
}

variable "admin_ssh_public_key_path" {
  description = "ローカル管理者 (azureuser) の公開鍵パス。Entra ログインを外した後の戻り道として使う"
  type        = string
  default     = "./id_vm.pub"
}

# ----------------------------------------------------------------------------
# Entra ログインの ON / OFF
#   false -> true : 既存 VM への後付け (system-assigned MI + 拡張 + RBAC)
#   true  -> false: 戻し (拡張削除 + MI 削除 + RBAC 削除)
# ----------------------------------------------------------------------------
variable "enable_entra_login" {
  description = "Entra ID ログイン (AADSSHLoginForLinux + system-assigned MI + RBAC) を有効にするか"
  type        = bool
  default     = false
}

variable "admin_login_object_ids" {
  description = "Virtual Machine Administrator Login (sudo 可) を付与する Entra ユーザのオブジェクト ID"
  type        = list(string)
  default     = []
}

variable "user_login_object_ids" {
  description = "Virtual Machine User Login (sudo 不可) を付与する Entra ユーザのオブジェクト ID (B2B ゲストなど)"
  type        = list(string)
  default     = []
}
