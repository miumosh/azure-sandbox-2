# ----------------------------------------------------------------------------
# Azure Firewall (Basic)
#   Function 送信 -> 外部 API、ビルド VM -> apt / PyPI / Azure CLI だけ許可。他は暗黙拒否
#   拒否ログは Log Analytics (AZFWApplicationRule / AZFWNetworkRule) で確認する
#   (deploy.sh fwlog)。閉域で「何が外に出ようとして落ちたか」の確認にも使う
# ----------------------------------------------------------------------------
resource "azurerm_public_ip" "fw" {
  name                = "pip-fw-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  allocation_method   = "Static"
  sku                 = "Standard"
}

resource "azurerm_public_ip" "fw_mgmt" {
  name                = "pip-fw-mgmt-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  allocation_method   = "Static"
  sku                 = "Standard"
}

resource "azurerm_firewall_policy" "this" {
  name                = "afwp-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = "Basic"
}

resource "azurerm_firewall" "this" {
  name                = "afw-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku_name            = "AZFW_VNet"
  sku_tier            = "Basic"
  firewall_policy_id  = azurerm_firewall_policy.this.id

  ip_configuration {
    name                 = "ipconfig"
    subnet_id            = azurerm_subnet.fw.id
    public_ip_address_id = azurerm_public_ip.fw.id
  }

  management_ip_configuration {
    name                 = "mgmt"
    subnet_id            = azurerm_subnet.fw_mgmt.id
    public_ip_address_id = azurerm_public_ip.fw_mgmt.id
  }
}

resource "azurerm_firewall_policy_rule_collection_group" "this" {
  name               = "rcg-${local.name}"
  firewall_policy_id = azurerm_firewall_policy.this.id
  priority           = 100

  application_rule_collection {
    name     = "allow-app"
    priority = 100
    action   = "Allow"

    # Function (VNet 統合) -> 外部 API
    rule {
      name              = "func-to-api"
      source_addresses  = [local.subnet_func]
      destination_fqdns = var.api_fqdns
      protocols {
        type = "Https"
        port = 443
      }
    }

    # ビルド VM -> パッケージ取得 (apt / PyPI / Azure CLI のインストール)
    rule {
      name             = "vm-to-packages"
      source_addresses = [local.subnet_vm]
      destination_fqdns = [
        "azure.archive.ubuntu.com",
        "archive.ubuntu.com",
        "security.ubuntu.com",
        "packages.microsoft.com",
        "aka.ms",
        "azurecliprod.blob.core.windows.net",
        "pypi.org",
        "files.pythonhosted.org",
      ]
      protocols {
        type = "Http"
        port = 80
      }
      protocols {
        type = "Https"
        port = 443
      }
    }

    # ビルド VM -> Entra ID / ARM (az login --identity, az functionapp deployment ...)
    # Function の scm / Storage は Private DNS で PE に解決されるので Firewall を通らない
    rule {
      name              = "vm-to-azure-control-plane"
      source_addresses  = [local.subnet_vm]
      destination_fqdns = ["login.microsoftonline.com", "management.azure.com"]
      protocols {
        type = "Https"
        port = 443
      }
    }
  }
}

resource "azurerm_monitor_diagnostic_setting" "fw" {
  name                           = "to-law"
  target_resource_id             = azurerm_firewall.this.id
  log_analytics_workspace_id     = azurerm_log_analytics_workspace.this.id
  log_analytics_destination_type = "Dedicated"

  enabled_log { category = "AZFWApplicationRule" }
  enabled_log { category = "AZFWNetworkRule" }
}
