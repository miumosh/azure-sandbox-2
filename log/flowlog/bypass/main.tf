# ============================================================================
# ストレージの bypass パターン別に、VNet フローログ + Traffic Analytics (LAW) を作る
#
#   共通   : publicNetworkAccess=Disabled / defaultAction=Deny
#            VNet 対象フローログ v2 / TA 10 分 / パターンごとに新規 LAW
#            B1s VM (パブリック IP なし) が毎分外向き HTTP(S)
#   可変   : network_rules.bypass / shared_access_key_enabled  (var.patterns)
#
# 確認ポイント (1 日後)
#   - ストレージへの書き込み : PutBlock / PutBlockList (OAuth)
#   - TA の読み取り          : GetBlob / ListBlobs (Authentication=TrustedAccess)
#   - LAW                    : NTANetAnalytics / NTAIpDetails / NTATopologyDetails
# ============================================================================
resource "random_string" "suffix" {
  length  = 5
  upper   = false
  special = false
}

locals {
  sfx  = random_string.suffix.result
  tags = { project = "vnet-flowlog-bypass", env = "sandbox" }
}

data "azurerm_network_watcher" "this" {
  name                = "NetworkWatcher_${var.location}"
  resource_group_name = "NetworkWatcherRG"
}

resource "azurerm_resource_group" "this" {
  name     = "rg-flowlog-bypass-${local.sfx}"
  location = var.location
  tags     = local.tags
}

# ---- ネットワーク (パターンごと) --------------------------------------------
resource "azurerm_virtual_network" "this" {
  for_each            = var.patterns
  name                = "vnet-${each.key}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  address_space       = [each.value.cidr]
  tags                = local.tags
}

resource "azurerm_subnet" "vm" {
  for_each                        = var.patterns
  name                            = "snet-vm"
  resource_group_name             = azurerm_resource_group.this.name
  virtual_network_name            = azurerm_virtual_network.this[each.key].name
  address_prefixes                = [cidrsubnet(each.value.cidr, 8, 1)]
  default_outbound_access_enabled = true
}

# ---- ストレージ (Disabled + Deny、bypass と共有キーはパターン別) --------------
resource "azurerm_storage_account" "this" {
  for_each                 = var.patterns
  name                     = "stflbp${local.sfx}${substr(md5(each.key), 0, 6)}"
  resource_group_name      = azurerm_resource_group.this.name
  location                 = azurerm_resource_group.this.location
  account_tier             = "Standard"
  account_replication_type = "LRS"
  account_kind             = "StorageV2"

  public_network_access = "Disabled"
  network_rules {
    default_action = "Deny"
    bypass         = each.value.bypass
  }

  shared_access_key_enabled       = each.value.shared_key
  allow_nested_items_to_be_public = false
  min_tls_version                 = "TLS1_2"

  tags = merge(local.tags, { pattern = each.key })
}

# ---- Log Analytics (パターンごとに新規) --------------------------------------
resource "azurerm_log_analytics_workspace" "this" {
  for_each            = var.patterns
  name                = "law-flowlog-bypass-${local.sfx}-${each.key}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location
  sku                 = "PerGB2018"
  retention_in_days   = 30
  tags                = merge(local.tags, { pattern = each.key })
}

# ---- VNet フローログ + Traffic Analytics -----------------------------------
resource "azurerm_network_watcher_flow_log" "this" {
  for_each             = var.patterns
  name                 = "fl-bypass-${local.sfx}-${each.key}"
  network_watcher_name = data.azurerm_network_watcher.this.name
  resource_group_name  = data.azurerm_network_watcher.this.resource_group_name
  location             = data.azurerm_network_watcher.this.location

  target_resource_id = azurerm_virtual_network.this[each.key].id
  storage_account_id = azurerm_storage_account.this[each.key].id
  enabled            = true
  version            = 2

  retention_policy {
    enabled = true
    days    = 7
  }

  traffic_analytics {
    enabled               = true
    workspace_id          = azurerm_log_analytics_workspace.this[each.key].workspace_id
    workspace_region      = azurerm_log_analytics_workspace.this[each.key].location
    workspace_resource_id = azurerm_log_analytics_workspace.this[each.key].id
    interval_in_minutes   = 10
  }

  tags = merge(local.tags, { pattern = each.key })
}

# ---- 検証用 VM (毎分外向き通信) ----------------------------------------------
resource "tls_private_key" "vm" {
  algorithm = "ED25519"
}

resource "azurerm_network_interface" "vm" {
  for_each            = var.patterns
  name                = "nic-vm-${each.key}"
  resource_group_name = azurerm_resource_group.this.name
  location            = azurerm_resource_group.this.location

  ip_configuration {
    name                          = "ipconfig1"
    subnet_id                     = azurerm_subnet.vm[each.key].id
    private_ip_address_allocation = "Dynamic"
  }
  tags = local.tags
}

resource "azurerm_linux_virtual_machine" "this" {
  for_each                        = var.patterns
  name                            = "vm-flbp-${each.key}"
  resource_group_name             = azurerm_resource_group.this.name
  location                        = azurerm_resource_group.this.location
  size                            = "Standard_B1s"
  admin_username                  = "azureuser"
  disable_password_authentication = true
  network_interface_ids           = [azurerm_network_interface.vm[each.key].id]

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

# ---- 出力 (確認用) -----------------------------------------------------------
output "resource_group_name" { value = azurerm_resource_group.this.name }

output "patterns" {
  value = {
    for k, v in var.patterns : k => {
      bypass                = v.bypass
      shared_key            = v.shared_key
      flow_log_name         = azurerm_network_watcher_flow_log.this[k].name
      storage_account_id    = azurerm_storage_account.this[k].id
      workspace_customer_id = azurerm_log_analytics_workspace.this[k].workspace_id
      workspace_id          = azurerm_log_analytics_workspace.this[k].id
    }
  }
}
