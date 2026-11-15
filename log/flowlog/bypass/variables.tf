# ============================================================================
# 入力変数
# ============================================================================
variable "subscription_id" {
  description = "デプロイ先の Subscription ID"
  type        = string
}

variable "location" {
  description = "リージョン (これまでの検証と同じ japaneast)"
  type        = string
  default     = "japaneast"
}

# パターンごとに VNet / VM / ストレージ / LAW / フローログを丸ごと分けて作る
#   ストレージは共通で publicNetworkAccess=Disabled + defaultAction=Deny
#   bypass (AzureServices のみ / +Logging,Metrics) x 共有キー (有効 / 無効) の 4 パターン
variable "patterns" {
  description = "パターン名 => { bypass, shared_key, cidr }"
  type = map(object({
    bypass     = list(string)
    shared_key = bool
    cidr       = string
  }))
  default = {
    azsvc = {
      bypass     = ["AzureServices"]
      shared_key = true
      cidr       = "10.60.0.0/16"
    }
    azsvc-log-met = {
      bypass     = ["AzureServices", "Logging", "Metrics"]
      shared_key = true
      cidr       = "10.61.0.0/16"
    }
    azsvc-nokey = {
      bypass     = ["AzureServices"]
      shared_key = false
      cidr       = "10.62.0.0/16"
    }
    azsvc-log-met-nokey = {
      bypass     = ["AzureServices", "Logging", "Metrics"]
      shared_key = false
      cidr       = "10.63.0.0/16"
    }
  }
}
