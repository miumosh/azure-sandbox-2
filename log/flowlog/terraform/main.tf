# ============================================================================
# CLI 検証 (../01-setup.sh) との比較用: 同じ構成を Terraform で作り、
# Traffic Analytics で LAW (NTANetAnalytics) にデータが届くかを確認する
#
#   - フローログ対象: VNet
#   - ストレージ    : Disabled + Deny + bypass AzureServices + 共有キー無効 (CLI のシナリオ a 相当)
#   - TA            : 10 分間隔 / 新規 LAW
#   - VM            : B1s / パブリック IP なし / 毎分外向き HTTP(S)
# ============================================================================
resource "random_string" "suffix" {
  length  = 5
  upper   = false
  special = false
}

locals {
  suffix = random_string.suffix.result
  name   = "flowlog-tf-${local.suffix}"
  tags   = { project = "vnet-flowlog-tf-compare", env = "sandbox" }
}

data "azurerm_network_watcher" "this" {
  name                = coalesce(var.network_watcher.name, "NetworkWatcher_${var.location}")
  resource_group_name = var.network_watcher.resource_group_name
}

resource "azurerm_resource_group" "this" {
  name     = "rg-${local.name}"
  location = var.location
  tags     = local.tags
}

# ---- ネットワーク ------------------------------------------------------------
resource "azurerm_virtual_network" "this" {
  name                = "vnet-${local.name}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  address_space       = ["10.40.0.0/16"]
  tags                = local.tags
}

resource "azurerm_subnet" "vm" {
  name                            = "snet-vm"
  resource_group_name             = azurerm_resource_group.this.name
  virtual_network_name            = azurerm_virtual_network.this.name
  address_prefixes                = ["10.40.1.0/24"]
  default_outbound_access_enabled = true
}

resource "azurerm_network_security_group" "this" {
  name                = "nsg-${local.name}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  tags                = local.tags
}

resource "azurerm_subnet_network_security_group_association" "vm" {
  subnet_id                 = azurerm_subnet.vm.id
  network_security_group_id = azurerm_network_security_group.this.id
}

# ---- ストレージ (CLI シナリオ a 相当) ---------------------------------------
resource "azurerm_storage_account" "this" {
  name                     = "stfltf${local.suffix}"
  resource_group_name      = azurerm_resource_group.this.name
  location                 = azurerm_resource_group.this.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
  account_kind             = "StorageV2"

  public_network_access = "Disabled"
  network_rules {
    default_action = "Deny"
    bypass         = ["AzureServices"]
  }

  shared_access_key_enabled       = false
  default_to_oauth_authentication = true
  allow_nested_items_to_be_public = false
  min_tls_version                 = "TLS1_2"

  tags = local.tags
}

# ---- Log Analytics ----------------------------------------------------------
resource "azurerm_log_analytics_workspace" "this" {
  name                = "law-${local.name}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  sku                 = "PerGB2018"
  retention_in_days   = 30
  tags                = local.tags
}

# ---- VNet フローログ + Traffic Analytics -----------------------------------
resource "azurerm_network_watcher_flow_log" "this" {
  name                 = "fl-${local.name}"
  network_watcher_name = data.azurerm_network_watcher.this.name
  resource_group_name  = data.azurerm_network_watcher.this.resource_group_name
  location             = data.azurerm_network_watcher.this.location

  target_resource_id = azurerm_virtual_network.this.id
  storage_account_id = azurerm_storage_account.this.id
  enabled            = true
  version            = 2

  retention_policy {
    enabled = true
    days    = 1
  }

  traffic_analytics {
    enabled               = true
    workspace_id          = azurerm_log_analytics_workspace.this.workspace_id
    workspace_region      = azurerm_log_analytics_workspace.this.location
    workspace_resource_id = azurerm_log_analytics_workspace.this.id
    interval_in_minutes   = 10
  }

  tags = local.tags
}

# ---- 検証用 VM (毎分外向き通信) ----------------------------------------------
resource "tls_private_key" "vm" {
  algorithm = "ED25519"
}

resource "azurerm_network_interface" "vm" {
  name                = "nic-vm-${local.name}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location

  ip_configuration {
    name                          = "ipconfig1"
    subnet_id                     = azurerm_subnet.vm.id
    private_ip_address_allocation = "Dynamic"
  }
  tags = local.tags
}

resource "azurerm_linux_virtual_machine" "this" {
  name                            = "vm-fltf-${local.suffix}"
  resource_group_name             = azurerm_resource_group.this.name
  location                        = azurerm_resource_group.this.location
  size                            = "Standard_B1s"
  admin_username                  = "azureuser"
  disable_password_authentication = true
  network_interface_ids           = [azurerm_network_interface.vm.id]

  admin_ssh_key {
    username   = "azureuser"
    public_key = tls_private_key.vm.public_key_openssh
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "Standard_LRS"
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }

  custom_data = base64encode(<<-EOT
    #cloud-config
    write_files:
      - path: /etc/cron.d/flowlog-traffic
        content: |
          * * * * * root curl -s -o /dev/null -m 10 https://www.microsoft.com/ ; curl -s -o /dev/null -m 10 http://example.com/
  EOT
  )

  tags = local.tags
}

# ---- 出力 --------------------------------------------------------------------
output "resource_group_name" { value = azurerm_resource_group.this.name }
output "storage_account_id" { value = azurerm_storage_account.this.id }
output "workspace_customer_id" { value = azurerm_log_analytics_workspace.this.workspace_id }
output "flow_log_name" { value = azurerm_network_watcher_flow_log.this.name }
