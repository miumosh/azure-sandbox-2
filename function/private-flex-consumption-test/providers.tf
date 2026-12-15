# ============================================================================
# Flex Consumption (完全閉域) + Azure Firewall + ビルド VM 検証環境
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
      version = "~> 3.7"
    }
  }
}

provider "azurerm" {
  features {
    resource_group {
      prevent_deletion_if_contains_resources = false
    }
    # Storage はパブリック無効 (手元から data plane に届かない)。
    # data plane を読みに行かないようにしないと plan / apply が 403 で止まる
    storage {
      data_plane_available = false
    }
  }

  subscription_id     = var.subscription_id
  storage_use_azuread = true
}
