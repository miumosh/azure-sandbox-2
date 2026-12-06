# ============================================================================
# Defender for Cloud 継続エクスポート (Alerts / Assessments -> Log Analytics) 検証用
# ============================================================================
terraform {
  required_version = "~> 1.15.5"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 5.10.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.9.0"
    }
  }
}

provider "azurerm" {
  features {
    resource_group {
      prevent_deletion_if_contains_resources = false
    }
    log_analytics_workspace {
      # destroy 後に同名で作り直せるよう、論理削除せず完全に削除する
      permanently_delete_on_destroy = true
    }
  }

  subscription_id = var.subscription_id
}

data "azurerm_subscription" "current" {}
