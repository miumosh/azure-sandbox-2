# ----------------------------------------------------------------------------
# ビルド VM (Ubuntu 24.04 = Python 3.12)
#   Public IP なし。操作はすべて az vm run-command invoke (deploy.sh)
#   外向きは Firewall (apt / PyPI / Azure CLI / Entra ID / ARM のみ)
#   Storage / Function (scm) へは PE 経由
# ----------------------------------------------------------------------------
resource "random_password" "vm" {
  length      = 20
  special     = true
  min_upper   = 1
  min_lower   = 1
  min_numeric = 1
  min_special = 1
}

resource "azurerm_network_interface" "vm" {
  name                = "nic-build-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name

  ip_configuration {
    name                          = "ipconfig1"
    subnet_id                     = azurerm_subnet.vm.id
    private_ip_address_allocation = "Static"
    private_ip_address            = cidrhost(local.subnet_vm, 4)
  }
}

resource "azurerm_linux_virtual_machine" "build" {
  name                            = "vm-build-${local.name}"
  location                        = azurerm_resource_group.this.location
  resource_group_name             = azurerm_resource_group.this.name
  size                            = var.vm_size
  admin_username                  = "azureuser"
  admin_password                  = random_password.vm.result
  disable_password_authentication = false
  network_interface_ids           = [azurerm_network_interface.vm.id]

  os_disk {
    caching              = "ReadWrite"
    storage_account_type = "StandardSSD_LRS"
    disk_size_gb         = 30
  }

  source_image_reference {
    publisher = "Canonical"
    offer     = "ubuntu-24_04-lts"
    sku       = "server"
    version   = "latest"
  }

  identity {
    type = "SystemAssigned"
  }

  # Run Command の結果送信やゲストエージェントは管理プレーン経由なので Firewall の許可は不要
}

# VM の MI -> Storage (Zip を直接置く / 出力の確認)、Function (OneDeploy)
resource "azurerm_role_assignment" "vm_storage" {
  scope                = azurerm_storage_account.this.id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_linux_virtual_machine.build.identity[0].principal_id
}

resource "azurerm_role_assignment" "vm_func" {
  scope                = azurerm_function_app_flex_consumption.this.id
  role_definition_name = "Website Contributor"
  principal_id         = azurerm_linux_virtual_machine.build.identity[0].principal_id
}

# VM の自動シャットダウン (消し忘れ対策, JST 23:00)
resource "azurerm_dev_test_global_vm_shutdown_schedule" "build" {
  virtual_machine_id    = azurerm_linux_virtual_machine.build.id
  location              = azurerm_resource_group.this.location
  enabled               = true
  daily_recurrence_time = "2300"
  timezone              = "Tokyo Standard Time"

  notification_settings {
    enabled = false
  }
}
