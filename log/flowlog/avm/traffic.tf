# ============================================================================
# 追加ファイル (AVM サンプルには無い)
#   サンプルの VM は通信を発生させず、VNet の dns_servers (10.0.0.4/5) も実在しないため、
#   フローが確実に出るよう IP 直指定で毎分外向き通信する B1s VM を同じサブネットに追加する。
# ============================================================================
resource "tls_private_key" "traffic" {
  algorithm = "ED25519"
}

resource "azurerm_network_interface" "traffic" {
  location            = azurerm_resource_group.this.location
  name                = "nic-traffic"
  resource_group_name = azurerm_resource_group.this.name

  ip_configuration {
    name                          = "ipconfig1"
    subnet_id                     = azurerm_subnet.subnet.id
    private_ip_address_allocation = "Dynamic"
  }
  tags = local.tags
}

resource "azurerm_linux_virtual_machine" "traffic" {
  admin_username                  = "azureuser"
  location                        = azurerm_resource_group.this.location
  name                            = "vm-traffic"
  network_interface_ids           = [azurerm_network_interface.traffic.id]
  resource_group_name             = azurerm_resource_group.this.name
  size                            = "Standard_B1s"
  disable_password_authentication = true

  admin_ssh_key {
    username   = "azureuser"
    public_key = tls_private_key.traffic.public_key_openssh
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
          * * * * * root curl -s -o /dev/null -m 10 http://1.1.1.1/ ; curl -sk -o /dev/null -m 10 https://8.8.8.8/
  EOT
  )
  tags = local.tags
}
