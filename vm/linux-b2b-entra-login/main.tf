locals {
  name = "linux-b2b-entra"

  # ログインロールを付与するユーザ (ロール名 => オブジェクト ID) の組を平坦化
  login_role_assignments = var.enable_entra_login ? merge(
    { for id in var.admin_login_object_ids : "admin-${id}" => { role = "Virtual Machine Administrator Login", object_id = id } },
    { for id in var.user_login_object_ids : "user-${id}" => { role = "Virtual Machine User Login", object_id = id } },
  ) : {}

  # az ssh vm が VM / NIC / PIP を読んで IP を解決するため Reader も付ける
  reader_object_ids = var.enable_entra_login ? toset(concat(var.admin_login_object_ids, var.user_login_object_ids)) : toset([])
}

resource "azurerm_resource_group" "this" {
  name     = "rg-${local.name}"
  location = var.location
}

# ----------------------------------------------------------------------------
# Network (Bastion は使わず、PIP + NSG で自分の IP からの 22 だけ許可)
# ----------------------------------------------------------------------------
resource "azurerm_virtual_network" "this" {
  name                = "vnet-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  address_space       = ["10.20.0.0/16"]
}

resource "azurerm_subnet" "vm" {
  name                 = "snet-vm"
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = ["10.20.1.0/24"]
}

resource "azurerm_network_security_group" "vm" {
  name                = "nsg-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name

  security_rule {
    name                       = "allow-ssh-from-me"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "22"
    source_address_prefix      = var.allowed_ssh_source_cidr
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "vm" {
  subnet_id                 = azurerm_subnet.vm.id
  network_security_group_id = azurerm_network_security_group.vm.id
}

resource "azurerm_public_ip" "vm" {
  name                = "pip-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  allocation_method   = "Static"
  sku                 = "Standard"
}

resource "azurerm_network_interface" "vm" {
  name                = "nic-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name

  ip_configuration {
    name                          = "ipconfig1"
    subnet_id                     = azurerm_subnet.vm.id
    private_ip_address_allocation = "Dynamic"
    public_ip_address_id          = azurerm_public_ip.vm.id
  }
}

# ----------------------------------------------------------------------------
# VM (最初は Entra ログイン無し = MI 無し / 拡張無しの素の Ubuntu)
# ----------------------------------------------------------------------------
resource "azurerm_linux_virtual_machine" "this" {
  name                  = "vm-${local.name}"
  location              = azurerm_resource_group.this.location
  resource_group_name   = azurerm_resource_group.this.name
  size                  = var.vm_size
  admin_username        = "azureuser"
  network_interface_ids = [azurerm_network_interface.vm.id]

  admin_ssh_key {
    username   = "azureuser"
    public_key = file(var.admin_ssh_public_key_path)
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

  # AADSSHLoginForLinux は system-assigned MI が必須 (無いと exit code 22)
  dynamic "identity" {
    for_each = var.enable_entra_login ? [1] : []
    content {
      type = "SystemAssigned"
    }
  }
}

# ----------------------------------------------------------------------------
# Entra ログイン (後付け / 戻しの対象)
# ----------------------------------------------------------------------------
resource "azurerm_virtual_machine_extension" "aad_ssh_login" {
  count = var.enable_entra_login ? 1 : 0

  name                       = "AADSSHLoginForLinux"
  virtual_machine_id         = azurerm_linux_virtual_machine.this.id
  publisher                  = "Microsoft.Azure.ActiveDirectory"
  type                       = "AADSSHLoginForLinux"
  type_handler_version       = "1.0"
  auto_upgrade_minor_version = true
}

resource "azurerm_role_assignment" "login" {
  for_each = local.login_role_assignments

  scope                = azurerm_linux_virtual_machine.this.id
  role_definition_name = each.value.role
  principal_id         = each.value.object_id
  principal_type       = "User"
}

resource "azurerm_role_assignment" "reader" {
  for_each = local.reader_object_ids

  scope                = azurerm_resource_group.this.id
  role_definition_name = "Reader"
  principal_id         = each.value
  principal_type       = "User"
}
