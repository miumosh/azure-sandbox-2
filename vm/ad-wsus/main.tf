locals {
  name = "ad-wsus"

  subnet_servers = cidrsubnet(var.vnet_cidr, 8, 1)  # 10.40.1.0/24: DC / WSUS / Windows・RHEL メンバ
  subnet_proxy   = cidrsubnet(var.vnet_cidr, 8, 2)  # 10.40.2.0/24: Yum (ミラー / Squid) サーバ
  subnet_bastion = cidrsubnet(var.vnet_cidr, 10, 0) # 10.40.0.0/26: AzureBastionSubnet

  dc_ip   = cidrhost(local.subnet_servers, 4)
  wsus_ip = cidrhost(local.subnet_servers, 5)
  win_ip  = cidrhost(local.subnet_servers, 10)
  yum_ip  = cidrhost(local.subnet_proxy, var.yum_servers["yum01"].host_index) # Squid

  squid_port = 3128

  # Windows の KMS (azkms.core.windows.net / kms.core.windows.net)。
  # インターネット拒否下でもライセンス認証だけは通す
  # https://learn.microsoft.com/troubleshoot/azure/virtual-machines/windows/custom-routes-enable-kms-activation
  kms_ips = ["20.118.99.224/32", "40.83.235.53/32", "23.102.135.246/32"]
}

resource "azurerm_resource_group" "this" {
  name     = "rg-${local.name}"
  location = var.location
}

# ----------------------------------------------------------------------------
# VNet / Subnet
#   既定の送信アクセス (default outbound) は使わない。外向きは各 VM の Public IP から出る
# ----------------------------------------------------------------------------
resource "azurerm_virtual_network" "this" {
  name                = "vnet-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  address_space       = [var.vnet_cidr]
}

resource "azurerm_subnet" "servers" {
  name                            = "snet-servers"
  resource_group_name             = azurerm_resource_group.this.name
  virtual_network_name            = azurerm_virtual_network.this.name
  address_prefixes                = [local.subnet_servers]
  default_outbound_access_enabled = false
}

resource "azurerm_subnet" "proxy" {
  name                            = "snet-proxy"
  resource_group_name             = azurerm_resource_group.this.name
  virtual_network_name            = azurerm_virtual_network.this.name
  address_prefixes                = [local.subnet_proxy]
  default_outbound_access_enabled = false
}

resource "azurerm_subnet" "bastion" {
  count = var.enable_bastion ? 1 : 0

  name                 = "AzureBastionSubnet"
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [local.subnet_bastion]
}

# ----------------------------------------------------------------------------
# NSG
#   受信: 自分のグローバル IP (allowed_source_cidr) から RDP 3389 / SSH 22 のみ + VNet 内
#   送信 (servers): KMS 以外のインターネットを拒否 -> WSUS / RHEL は Squid 経由でしか外に出られない
#     (NSG はステートフルなので、自分から入った RDP / SSH の戻り通信は deny-internet-out に掛からない)
# ----------------------------------------------------------------------------
resource "azurerm_network_security_group" "servers" {
  name                = "nsg-servers-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name

  security_rule {
    name                       = "allow-admin-from-me"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = ["22", "3389"]
    source_address_prefix      = var.allowed_source_cidr
    destination_address_prefix = "*"
  }

  dynamic "security_rule" {
    for_each = var.restrict_server_egress ? [1] : []
    content {
      name                         = "allow-kms-out"
      priority                     = 100
      direction                    = "Outbound"
      access                       = "Allow"
      protocol                     = "Tcp"
      source_port_range            = "*"
      destination_port_range       = "1688"
      source_address_prefix        = "*"
      destination_address_prefixes = local.kms_ips
    }
  }

  dynamic "security_rule" {
    for_each = var.restrict_server_egress ? [1] : []
    content {
      name                       = "deny-internet-out"
      priority                   = 4000
      direction                  = "Outbound"
      access                     = "Deny"
      protocol                   = "*"
      source_port_range          = "*"
      destination_port_range     = "*"
      source_address_prefix      = "*"
      destination_address_prefix = "Internet"
    }
  }
}

resource "azurerm_subnet_network_security_group_association" "servers" {
  subnet_id                 = azurerm_subnet.servers.id
  network_security_group_id = azurerm_network_security_group.servers.id
}

resource "azurerm_network_security_group" "proxy" {
  name                = "nsg-proxy-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name

  # Squid (WSUS 用) / ミラー (httpd) は VNet 内からだけ受ける (既定の AllowVnetInBound で足りるが意図を明示)
  security_rule {
    name                       = "allow-squid-mirror-from-vnet"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_ranges    = [tostring(local.squid_port), "80"]
    source_address_prefix      = "VirtualNetwork"
    destination_address_prefix = "*"
  }

  security_rule {
    name                       = "allow-ssh-from-me"
    priority                   = 110
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "22"
    source_address_prefix      = var.allowed_source_cidr
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "proxy" {
  subnet_id                 = azurerm_subnet.proxy.id
  network_security_group_id = azurerm_network_security_group.proxy.id
}

# ----------------------------------------------------------------------------
# Bastion (任意)
# ----------------------------------------------------------------------------
resource "azurerm_public_ip" "bastion" {
  count = var.enable_bastion ? 1 : 0

  name                = "pip-bas-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  allocation_method   = "Static"
  sku                 = "Standard"
}

resource "azurerm_bastion_host" "this" {
  count = var.enable_bastion ? 1 : 0

  name                = "bas-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = var.bastion_sku
  tunneling_enabled   = var.bastion_sku == "Standard" ? true : null

  ip_configuration {
    name                 = "ipconfig1"
    subnet_id            = azurerm_subnet.bastion[0].id
    public_ip_address_id = azurerm_public_ip.bastion[0].id
  }
}
