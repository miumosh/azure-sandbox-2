variable "subscription_id" {
  description = "検証対象のサブスクリプション ID"
  type        = string
}

variable "location" {
  description = "リージョン (Flex Consumption 対応リージョン)"
  type        = string
  default     = "japaneast"
}

variable "vnet_cidr" {
  description = "VNet のアドレス空間 (/16 を想定。サブネットはここから切り出す)"
  type        = string
  default     = "10.50.0.0/16"
}

variable "python_version" {
  description = "Function の Python バージョン。ビルド VM (Ubuntu 24.04 = 3.12) と必ず揃える"
  type        = string
  default     = "3.12"
}

variable "api_url" {
  description = "関数が Cron で叩く外部 API (キー不要のもの)"
  type        = string
  default     = "https://api.open-meteo.com/v1/forecast?latitude=35.68&longitude=139.76&current=temperature_2m,wind_speed_10m"
}

variable "api_fqdns" {
  description = "Firewall で Function (snet-func-out) からの通信を許可する FQDN (api_url のホスト)"
  type        = list(string)
  default     = ["api.open-meteo.com"]
}

variable "fetch_schedule" {
  description = "タイマートリガーの CRON (6 フィールド, UTC)"
  type        = string
  default     = "0 */5 * * * *"
}

variable "vm_size" {
  description = "ビルド VM のサイズ"
  type        = string
  default     = "Standard_B2s"
}

# ----------------------------------------------------------------------------
# 検証パターン (ここを切り替えて terraform apply -> deploy する)
# ----------------------------------------------------------------------------
variable "function_inbound" {
  description = <<-EOT
    Function App の受信 (パブリックエンドポイント側) の設定
      private               : publicNetworkAccess = Disabled (PE のみ)。ベースライン
      allow_outbound_subnet : publicNetworkAccess = Enabled + アクセス制限で既定 Deny、
                              Function の送信用サブネット (snet-func-out) だけ Allow
                              (snet-func-out に Microsoft.Web サービスエンドポイントを付ける)
      allow_service_tag     : publicNetworkAccess = Enabled + アクセス制限で既定 Deny、
                              function_allowed_service_tags (既定 AzureCloud) だけ Allow
  EOT
  type        = string
  default     = "private"
  validation {
    condition     = contains(["private", "allow_outbound_subnet", "allow_service_tag"], var.function_inbound)
    error_message = "private / allow_outbound_subnet / allow_service_tag のいずれか"
  }
}

variable "function_allowed_service_tags" {
  description = "function_inbound = allow_service_tag のときに許可するサービスタグ (AzureCloud / AppService など)"
  type        = list(string)
  default     = ["AzureCloud"]
}

variable "pe_nsg" {
  description = <<-EOT
    PE サブネット (snet-pe) の NSG。閉域環境でよくある「VNet 内も既定拒否」を再現する
      off                        : NSG なし (VNet 内は全通)
      strict                     : VM -> 全 PE、Function 送信 -> Storage PE だけ許可。他の VNet 内受信は拒否
                                   (= Function 送信 -> Function 受信 PE は拒否される)
      strict_allow_func_outbound : strict + Function 送信 (snet-func-out) -> Function 受信 PE を許可
  EOT
  type        = string
  default     = "off"
  validation {
    condition     = contains(["off", "strict", "strict_allow_func_outbound"], var.pe_nsg)
    error_message = "off / strict / strict_allow_func_outbound のいずれか"
  }
}

variable "storage_inbound" {
  description = <<-EOT
    Storage の受信設定
      private          : publicNetworkAccess = Disabled (PE のみ)。ベースライン
      trusted_services : publicNetworkAccess = Enabled + 既定 Deny + 「信頼された Azure サービス」例外 (bypass AzureServices)
                         ※ publicNetworkAccess = Disabled のままだとこの例外は効かない
  EOT
  type        = string
  default     = "private"
  validation {
    condition     = contains(["private", "trusted_services"], var.storage_inbound)
    error_message = "private / trusted_services のいずれか"
  }
}
