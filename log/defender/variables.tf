variable "subscription_id" {
  description = "検証対象のサブスクリプション ID"
  type        = string
}

variable "location" {
  description = "リソースグループ / Log Analytics / 継続エクスポート設定のリージョン"
  type        = string
  default     = "japaneast"
}

variable "log_analytics_retention_in_days" {
  description = "Log Analytics の保持日数"
  type        = number
  default     = 30
}

variable "log_analytics_daily_quota_gb" {
  description = "Log Analytics の日次取り込み上限 (GB)。無制限は -1"
  type        = number
  default     = 1
}
