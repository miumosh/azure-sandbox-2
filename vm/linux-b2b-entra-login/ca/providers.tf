# ============================================================================
# Azure Linux VM Sign-In に対する条件付きアクセス (B2B ゲストをブロック) 検証用
#   認証: bootstrap-sp.sh で作った専用アプリ (source .env で ARM_* を読み込む)
#   ※ az CLI の委任トークンには Policy.ReadWrite.ConditionalAccess が無い
# ============================================================================
terraform {
  required_version = "~> 1.15.5"

  required_providers {
    azuread = {
      source  = "hashicorp/azuread"
      version = "~> 3.0"
    }
  }
}

provider "azuread" {
  use_cli = false # ARM_CLIENT_ID / ARM_CLIENT_SECRET / ARM_TENANT_ID を使う
}
