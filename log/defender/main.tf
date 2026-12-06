resource "random_string" "suffix" {
  length  = 4
  upper   = false
  special = false
}

locals {
  suffix = random_string.suffix.result
  tags = {
    purpose = "defender-continuous-export"
  }
}

# ============================================================================
# 宛先: リソースグループ / Log Analytics ワークスペース
# ============================================================================
resource "azurerm_resource_group" "this" {
  name     = "rg-defender-export-${local.suffix}"
  location = var.location
  tags     = local.tags
}

resource "azurerm_log_analytics_workspace" "this" {
  name                = "law-defender-export-${local.suffix}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location

  sku               = "PerGB2018"
  retention_in_days = var.log_analytics_retention_in_days
  daily_quota_gb    = var.log_analytics_daily_quota_gb

  tags = local.tags
}

# ============================================================================
# ワークスペースの SecurityCenterFree ソリューション (必須)
#
#   継続エクスポートの宛先ワークスペースには "SecurityCenterFree" か "Security" (Security and Audit)
#   ソリューションが必要。これが無いと automation は作成できてもワークスペースに
#   SecurityAlert / SecurityRecommendation が一切入らない。
#   Terraform / REST API で automation を作るだけでは追加されないので明示的に作る。
#   さらに、automation より「先に」作ること (検証結果: 後から追加しても automation を
#   作り直すまでデータは届かなかった)。
#   https://learn.microsoft.com/azure/defender-for-cloud/benefits-of-continuous-export
# ============================================================================
resource "azurerm_log_analytics_solution" "security_center_free" {
  solution_name         = "SecurityCenterFree"
  location              = azurerm_log_analytics_workspace.this.location
  resource_group_name   = azurerm_resource_group.this.name
  workspace_resource_id = azurerm_log_analytics_workspace.this.id
  workspace_name        = azurerm_log_analytics_workspace.this.name

  plan {
    publisher = "Microsoft"
    product   = "OMSGallery/SecurityCenterFree"
  }

  tags = local.tags
}

# ============================================================================
# Defender プラン: 最安の Defender for Key Vault (Key Vault 単位課金)
#
#   - PerKeyVault: Key Vault 1 つあたりの月額課金。Key Vault が無ければ 0 円
#     (PerTransaction は廃止済みで、新規有効化すると 400 InvalidInputError になる)
#   - 初回有効化から 30 日間は無料試用 (freeTrialRemainingTime = P30D)
#   - Alerts を出すには何らかの有料 (Standard) プランが必要。Assessments (推奨事項) は
#     無料の Foundational CSPM で出るため、プラン有効化は Alerts のためだけ
#   - サンプルアラート (検証用) も KeyVaults を指定して生成できる
#   - destroy すると Free に戻る
# ============================================================================
resource "azurerm_security_center_subscription_pricing" "keyvaults" {
  resource_type = "KeyVaults"
  tier          = "Standard"
  subplan       = "PerKeyVault"
}

# ============================================================================
# 継続エクスポート (Microsoft.Security/automations)
#
#   - name を "ExportToWorkspace" にするとポータルの
#     [環境設定] > [継続的なエクスポート] > [Log Analytics ワークスペース] タブに表示される
#     (別名でも動作はするがポータル上は見えない)
#   - source に rule_set を書かない = フィルタ無し = 全件エクスポート
#       Alerts      -> SecurityAlert テーブル (全重要度・全プラン)
#       Assessments -> SecurityRecommendation テーブル
#   - scopes はサブスクリプション全体
# ============================================================================
resource "azurerm_security_center_automation" "export_to_workspace" {
  name                = "ExportToWorkspace"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name

  description = "Continuous export of Defender for Cloud alerts and assessments to Log Analytics"
  enabled     = true

  scopes = [data.azurerm_subscription.current.id]

  action {
    type        = "Workspace"
    resource_id = azurerm_log_analytics_workspace.this.id
  }

  # Alerts は rule_set なし = 全重要度 (High/Medium/Low/Informational) を取り込む
  source {
    event_source = "Alerts"
  }

  source {
    event_source = "Assessments"
  }

  tags = local.tags

  # 【必須】SecurityCenterFree より後に作る。
  #   automation を先に作ると、後からソリューションを追加しても何も届かない
  #   (検証: automation を作り直したら約 3 分で SecurityAlert に届いた)。
  # プランは Alerts の発生源なので先に有効化しておく (こちらは順序の明示のみ)
  depends_on = [
    azurerm_log_analytics_solution.security_center_free,
    azurerm_security_center_subscription_pricing.keyvaults,
  ]
}
