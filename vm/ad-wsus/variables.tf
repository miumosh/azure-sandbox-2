variable "subscription_id" {
  description = "検証対象のサブスクリプション ID"
  type        = string
}

variable "location" {
  description = "リージョン"
  type        = string
  default     = "japaneast"
}

variable "vnet_cidr" {
  description = "VNet のアドレス空間 (/16 を想定。サブネットはここから切り出す)"
  type        = string
  default     = "10.40.0.0/16"
}

variable "allowed_source_cidr" {
  description = "RDP (3389) / SSH (22) を許可する送信元 (自分のグローバル IP/32)"
  type        = string
}

variable "admin_username" {
  description = "全 VM 共通のローカル管理者名。DC 昇格後はドメイン管理者 (<NetBIOS>\\<この名前>) になる"
  type        = string
  default     = "azureuser"
}

variable "admin_ssh_public_key_path" {
  description = "RHEL / Yum サーバのローカル管理者用 SSH 公開鍵"
  type        = string
  default     = "./id_vm.pub"
}

# ----------------------------------------------------------------------------
# Active Directory
# ----------------------------------------------------------------------------
variable "domain_name" {
  description = "AD ドメインの FQDN"
  type        = string
  default     = "corp.sandbox.test"
}

variable "domain_netbios_name" {
  description = "AD ドメインの NetBIOS 名 (15 文字以内)"
  type        = string
  default     = "CORP"
}

# ----------------------------------------------------------------------------
# OS / サイズ
# ----------------------------------------------------------------------------
variable "dc_os" {
  description = "DC の OS (2022 / 2025)"
  type        = string
  default     = "2025"
  validation {
    condition     = contains(["2022", "2025"], var.dc_os)
    error_message = "dc_os は 2022 または 2025。"
  }
}

variable "wsus_os" {
  description = "WSUS サーバの OS (2022 / 2025)。OS 標準の WSUS 役割 + WID を使う"
  type        = string
  default     = "2025"
  validation {
    condition     = contains(["2022", "2025"], var.wsus_os)
    error_message = "wsus_os は 2022 または 2025。"
  }
}

variable "rhel_members" {
  description = "RHEL メンバ (キー = VM 名 / ホスト名)。sku は RedHat:RHEL の SKU、host_index は snet-servers 内のホスト番号、yum は参照する Yum サーバ (yum_servers のキー、同じメジャーバージョンのもの)"
  type = map(object({
    sku        = string
    host_index = number
    yum        = string
  }))
  default = {
    rhel88  = { sku = "88-gen2", host_index = 20, yum = "yum02" }
    rhel102 = { sku = "10_2-gen2", host_index = 21, yum = "yum01" }
  }
  validation {
    condition     = alltrue([for k, v in var.rhel_members : contains(keys(var.yum_servers), v.yum)])
    error_message = "rhel_members の yum は yum_servers のキーを指定する。"
  }
}

variable "yum_servers" {
  description = <<-EOT
    Yum (RHUI ミラー) サーバ (キー = VM 名 / ホスト名)。RHUI の証明書とリポジトリはメジャーバージョンごとなので、
    ミラーしたい RHEL と同じメジャーにする。Squid (WSUS 用) は yum01 だけに入れる
      sku            : RedHat:RHEL の SKU
      host_index     : snet-proxy 内のホスト番号
      mirror_disk_gb : ミラー用データディスク (GB)
      mirror_repos   : ミラーする RHUI のリポジトリ ID
      releasever     : reposync の releasever。マイナー版まで指定する (メジャー版だけだと最新マイナー版が混ざる)
  EOT
  type = map(object({
    sku            = string
    host_index     = number
    mirror_disk_gb = number
    mirror_repos   = list(string)
    releasever     = string
  }))
  default = {
    # 手順書 (update-commands/yum.md) の全件取得は RELEASEVER=10.2 で BaseOS 53GB + AppStream 63GB + 公開中の世代が必要
    yum01 = {
      sku            = "10_2-gen2"
      host_index     = 4
      mirror_disk_gb = 256
      mirror_repos   = ["rhel-10-baseos-rhui-rpms", "rhel-10-appstream-rhui-rpms"]
      releasever     = "10.2"
    }
    # 本番の Yum サーバと同じ RHEL 8.8。8.8 EUS は終了 (RHUI が 404) のため、setup.sh mirror が
    # RHUI クライアントを非 EUS (rhui-azure-rhel8) に切り替え、非 EUS の 8.8 固定パスから取得する
    yum02 = {
      sku            = "88-gen2"
      host_index     = 5
      mirror_disk_gb = 128
      mirror_repos   = ["rhel-8-for-x86_64-baseos-rhui-rpms", "rhel-8-for-x86_64-appstream-rhui-rpms"]
      releasever     = "8.8"
    }
  }
  validation {
    condition     = contains(keys(var.yum_servers), "yum01")
    error_message = "yum01 は Squid (WSUS 用プロキシ) を兼ねるため必須。"
  }
}

variable "mirror_disk_type" {
  description = "Yum サーバのミラー用データディスクの種類 (StandardSSD_LRS / Premium_LRS)。変更には VM の割り当て解除が必要。B1ms では VM 側のディスク帯域が上限になるため Premium にしても速くならない"
  type        = string
  default     = "StandardSSD_LRS"
}

variable "vm_sizes" {
  description = "役割ごとの VM サイズ"
  type = object({
    dc     = string
    wsus   = string
    member = string
    rhel   = string
    yum    = string
  })
  default = {
    dc     = "Standard_B2s"
    wsus   = "Standard_B2ms" # WSUS (IIS + WID) はメモリ 8GB 推奨
    member = "Standard_B2s"
    rhel   = "Standard_B1ms" # vCPU クォータ (既定 10) に収めるため 1 vCPU
    yum    = "Standard_B1ms" # 手順書 (update-commands/yum.md) の全件取得を急ぐときだけ Standard_E2bds_v5 + mirror_disk_type=Premium_LRS (約 3 倍速、約 +36 円/h)
  }
}

variable "wsus_content_disk_gb" {
  description = "WSUS コンテンツ用データディスクのサイズ (GB)"
  type        = number
  default     = 128
}

# ----------------------------------------------------------------------------
# ネットワーク制御 / 接続手段
# ----------------------------------------------------------------------------
variable "restrict_server_egress" {
  description = "true: snet-servers からインターネットへの直接通信を NSG で拒否する (KMS のみ許可)。Windows Update / RHUI は Yum サーバの Squid 経由に限定される"
  type        = bool
  default     = true
}

variable "enable_bastion" {
  description = "Azure Bastion も作るか。全 VM に Public IP があるので通常は不要 (約 30 円/時 増える)"
  type        = bool
  default     = false
}

variable "bastion_sku" {
  description = "Bastion の SKU。Basic: ポータルからのみ / Standard: az network bastion rdp|ssh (ネイティブクライアント) も可"
  type        = string
  default     = "Basic"
}
