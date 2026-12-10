# ============================================================================
# VM 本体のみ。OS 内の構成 (DC 昇格 / ドメイン参加 / WSUS / Squid / dnf プロキシ) は
# setup.sh が Run Command で順番に流し込む (再起動を挟むため Terraform の拡張では扱わない)
# ============================================================================

# Run Command のパラメータで渡すため記号は "-_" に限定し、先頭は英字に固定する
resource "random_password" "admin" {
  length           = 20
  min_upper        = 2
  min_lower        = 2
  min_numeric      = 2
  min_special      = 2
  override_special = "-_"
}

locals {
  admin_password = "Az${random_password.admin.result}"

  windows_skus = {
    "2022" = "2022-datacenter-g2"
    "2025" = "2025-datacenter-g2"
  }

  # キー = Azure の VM 名 / コンピュータ名 (15 文字以内)
  windows_vms = {
    dc01 = {
      sku  = local.windows_skus[var.dc_os]
      size = var.vm_sizes.dc
      ip   = local.dc_ip
      # DC 自身も自分を DNS に向ける (昇格前は応答しないが、昇格処理自体は DNS 不要)
      dns = [local.dc_ip]
    }
    wsus01 = {
      sku  = local.windows_skus[var.wsus_os]
      size = var.vm_sizes.wsus
      ip   = local.wsus_ip
      dns  = [local.dc_ip]
    }
    win2201 = {
      sku  = local.windows_skus["2022"]
      size = var.vm_sizes.member
      ip   = local.win_ip
      dns  = [local.dc_ip]
    }
  }

  # RHEL / Yum は Azure 既定 DNS (168.63.129.16) のまま。プロキシは IP で指定する
  linux_vms = merge(
    { for k, v in var.rhel_members : k => {
      sku       = v.sku
      size      = var.vm_sizes.rhel
      subnet_id = azurerm_subnet.servers.id
      ip        = cidrhost(local.subnet_servers, v.host_index)
    } },
    { for k, v in var.yum_servers : k => {
      sku       = v.sku
      size      = var.vm_sizes.yum
      subnet_id = azurerm_subnet.proxy.id
      ip        = cidrhost(local.subnet_proxy, v.host_index)
    } },
  )
}

# ----------------------------------------------------------------------------
# Public IP (全 VM。検証用に手元から直接 RDP / SSH する。NSG で自分の IP のみ許可)
# ----------------------------------------------------------------------------
resource "azurerm_public_ip" "vm" {
  for_each = toset(concat(keys(local.windows_vms), keys(local.linux_vms)))

  name                = "pip-${each.key}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  allocation_method   = "Static"
  sku                 = "Standard"
}

# ----------------------------------------------------------------------------
# Windows (DC / WSUS / メンバ 2022)
# ----------------------------------------------------------------------------
resource "azurerm_network_interface" "win" {
  for_each = local.windows_vms

  name                = "nic-${each.key}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  dns_servers         = each.value.dns

  ip_configuration {
    name                          = "ipconfig1"
    subnet_id                     = azurerm_subnet.servers.id
    private_ip_address_allocation = "Static"
    private_ip_address            = each.value.ip
    public_ip_address_id          = azurerm_public_ip.vm[each.key].id
  }
}

resource "azurerm_windows_virtual_machine" "win" {
  for_each = local.windows_vms

  name                  = "vm-${each.key}"
  computer_name         = each.key
  location              = azurerm_resource_group.this.location
  resource_group_name   = azurerm_resource_group.this.name
  size                  = each.value.size
  admin_username        = var.admin_username
  admin_password        = local.admin_password
  network_interface_ids = [azurerm_network_interface.win[each.key].id]
  timezone              = "Tokyo Standard Time"

  # 更新は WSUS (GPO) に任せる。Azure 側の自動パッチは使わない
  patch_mode                = "Manual"
  automatic_updates_enabled = false

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
  }

  source_image_reference {
    publisher = "MicrosoftWindowsServer"
    offer     = "WindowsServer"
    sku       = each.value.sku
    version   = "latest"
  }

  boot_diagnostics {}

  # NSG が付いてから作る (初回起動時から KMS 以外の直接通信を止める)
  depends_on = [
    azurerm_subnet_network_security_group_association.servers,
  ]
}

# WSUS コンテンツ用データディスク (setup.sh で W: にフォーマット)
resource "azurerm_managed_disk" "wsus_content" {
  name                 = "disk-wsus01-content"
  location             = azurerm_resource_group.this.location
  resource_group_name  = azurerm_resource_group.this.name
  storage_account_type = "StandardSSD_LRS"
  create_option        = "Empty"
  disk_size_gb         = var.wsus_content_disk_gb
}

resource "azurerm_virtual_machine_data_disk_attachment" "wsus_content" {
  managed_disk_id    = azurerm_managed_disk.wsus_content.id
  virtual_machine_id = azurerm_windows_virtual_machine.win["wsus01"].id
  lun                = 0
  caching            = "None"
}

# Yum サーバのミラー用データディスク (setup.sh で /var/www/html/mirror にマウント)
resource "azurerm_managed_disk" "mirror" {
  for_each = var.yum_servers

  name                 = "disk-${each.key}-mirror"
  location             = azurerm_resource_group.this.location
  resource_group_name  = azurerm_resource_group.this.name
  storage_account_type = var.mirror_disk_type
  create_option        = "Empty"
  disk_size_gb         = each.value.mirror_disk_gb
}

resource "azurerm_virtual_machine_data_disk_attachment" "mirror" {
  for_each = var.yum_servers

  managed_disk_id    = azurerm_managed_disk.mirror[each.key].id
  virtual_machine_id = azurerm_linux_virtual_machine.linux[each.key].id
  lun                = 0
  caching            = "ReadOnly"
}

# yum01 だけだった頃の state をそのまま引き継ぐ (ディスクを作り直さない)
moved {
  from = azurerm_managed_disk.mirror
  to   = azurerm_managed_disk.mirror["yum01"]
}

moved {
  from = azurerm_virtual_machine_data_disk_attachment.mirror
  to   = azurerm_virtual_machine_data_disk_attachment.mirror["yum01"]
}

# ----------------------------------------------------------------------------
# RHEL (メンバ 8.8 / 10.2 + Yum サーバ 10.2 / 8.8)。すべて PAYG (RHUI 利用)
# ----------------------------------------------------------------------------
resource "azurerm_network_interface" "linux" {
  for_each = local.linux_vms

  name                = "nic-${each.key}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name

  ip_configuration {
    name                          = "ipconfig1"
    subnet_id                     = each.value.subnet_id
    private_ip_address_allocation = "Static"
    private_ip_address            = each.value.ip
    public_ip_address_id          = azurerm_public_ip.vm[each.key].id
  }
}

resource "azurerm_linux_virtual_machine" "linux" {
  for_each = local.linux_vms

  name                  = "vm-${each.key}"
  computer_name         = each.key
  location              = azurerm_resource_group.this.location
  resource_group_name   = azurerm_resource_group.this.name
  size                  = each.value.size
  admin_username        = var.admin_username
  network_interface_ids = [azurerm_network_interface.linux[each.key].id]

  admin_ssh_key {
    username   = var.admin_username
    public_key = file(var.admin_ssh_public_key_path)
  }

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
  }

  source_image_reference {
    publisher = "RedHat"
    offer     = "RHEL"
    sku       = each.value.sku
    version   = "latest"
  }

  boot_diagnostics {}

  depends_on = [
    azurerm_subnet_network_security_group_association.servers,
    azurerm_subnet_network_security_group_association.proxy,
  ]
}
