locals {
  name   = "pfc" # private flex consumption
  suffix = random_string.suffix.result

  subnet_fw      = cidrsubnet(var.vnet_cidr, 10, 0) # 10.50.0.0/26   AzureFirewallSubnet
  subnet_fw_mgmt = cidrsubnet(var.vnet_cidr, 10, 1) # 10.50.0.64/26  AzureFirewallManagementSubnet (Basic SKU で必須)
  subnet_func    = cidrsubnet(var.vnet_cidr, 8, 1)  # 10.50.1.0/24   Function 送信 (VNet 統合)
  subnet_pe      = cidrsubnet(var.vnet_cidr, 8, 2)  # 10.50.2.0/24   Private Endpoint (Function 受信 / Storage)
  subnet_vm      = cidrsubnet(var.vnet_cidr, 8, 3)  # 10.50.3.0/24   ビルド VM

  # Private Endpoint の IP を固定 (NSG ルールで宛先に使う)
  pe_ip = {
    func  = cidrhost(local.subnet_pe, 4)
    blob  = cidrhost(local.subnet_pe, 5)
    queue = cidrhost(local.subnet_pe, 6)
    table = cidrhost(local.subnet_pe, 7)
  }
}

resource "random_string" "suffix" {
  length  = 6
  special = false
  upper   = false
}

resource "azurerm_resource_group" "this" {
  name     = "rg-${local.name}"
  location = var.location
}

resource "azurerm_log_analytics_workspace" "this" {
  name                = "log-${local.name}-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
}

# ----------------------------------------------------------------------------
# VNet / Subnet
#   既定の送信アクセスは使わない。外向きは全部 Azure Firewall
# ----------------------------------------------------------------------------
resource "azurerm_virtual_network" "this" {
  name                = "vnet-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  address_space       = [var.vnet_cidr]
}

resource "azurerm_subnet" "fw" {
  name                 = "AzureFirewallSubnet"
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [local.subnet_fw]
}

resource "azurerm_subnet" "fw_mgmt" {
  name                 = "AzureFirewallManagementSubnet"
  resource_group_name  = azurerm_resource_group.this.name
  virtual_network_name = azurerm_virtual_network.this.name
  address_prefixes     = [local.subnet_fw_mgmt]
}

# Function の送信 (VNet 統合)。Flex Consumption は Microsoft.App/environments への委任が必要
resource "azurerm_subnet" "func" {
  name                            = "snet-func-out"
  resource_group_name             = azurerm_resource_group.this.name
  virtual_network_name            = azurerm_virtual_network.this.name
  address_prefixes                = [local.subnet_func]
  default_outbound_access_enabled = false

  # 改善策 (アクセス制限で送信サブネットを許可) を試すときだけ付ける。
  # 付けると、このサブネットから *.azurewebsites.net のパブリック IP 宛の通信が
  # Firewall を通らずサービスエンドポイント経由 (送信元 = サブネット) になる
  dynamic "service_endpoint" {
    for_each = var.function_inbound == "allow_outbound_subnet" ? ["Microsoft.Web"] : []
    content {
      service = service_endpoint.value
    }
  }

  delegation {
    name = "flex"
    service_delegation {
      name    = "Microsoft.App/environments"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "pe" {
  name                              = "snet-pe"
  resource_group_name               = azurerm_resource_group.this.name
  virtual_network_name              = azurerm_virtual_network.this.name
  address_prefixes                  = [local.subnet_pe]
  default_outbound_access_enabled   = false
  private_endpoint_network_policies = "Enabled" # PE に NSG を効かせる (pe_nsg)
}

resource "azurerm_subnet" "vm" {
  name                            = "snet-vm"
  resource_group_name             = azurerm_resource_group.this.name
  virtual_network_name            = azurerm_virtual_network.this.name
  address_prefixes                = [local.subnet_vm]
  default_outbound_access_enabled = false
}

# ----------------------------------------------------------------------------
# Route table: Function 送信 / VM の 0.0.0.0/0 を Firewall へ
#   (VNet 内 = PE 宛はシステムルートで直接届く)
# ----------------------------------------------------------------------------
resource "azurerm_route_table" "to_fw" {
  name                = "rt-to-fw-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name

  route {
    name                   = "default-to-fw"
    address_prefix         = "0.0.0.0/0"
    next_hop_type          = "VirtualAppliance"
    next_hop_in_ip_address = azurerm_firewall.this.ip_configuration[0].private_ip_address
  }
}

resource "azurerm_subnet_route_table_association" "func" {
  subnet_id      = azurerm_subnet.func.id
  route_table_id = azurerm_route_table.to_fw.id
}

resource "azurerm_subnet_route_table_association" "vm" {
  subnet_id      = azurerm_subnet.vm.id
  route_table_id = azurerm_route_table.to_fw.id
}

# ----------------------------------------------------------------------------
# NSG
# ----------------------------------------------------------------------------
# VM: 受信は何も開けない (操作は az vm run-command invoke = Azure の管理プレーン経由)
resource "azurerm_network_security_group" "vm" {
  name                = "nsg-vm-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
}

resource "azurerm_subnet_network_security_group_association" "vm" {
  subnet_id                 = azurerm_subnet.vm.id
  network_security_group_id = azurerm_network_security_group.vm.id
}

# PE サブネット (pe_nsg != off のときだけ)
resource "azurerm_network_security_group" "pe" {
  count = var.pe_nsg == "off" ? 0 : 1

  name                = "nsg-pe-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name

  security_rule {
    name                       = "allow-vm-to-all-pe"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_port_range          = "*"
    destination_port_range     = "443"
    source_address_prefix      = local.subnet_vm
    destination_address_prefix = local.subnet_pe
  }

  security_rule {
    name                         = "allow-func-out-to-storage-pe"
    priority                     = 110
    direction                    = "Inbound"
    access                       = "Allow"
    protocol                     = "Tcp"
    source_port_range            = "*"
    destination_port_range       = "443"
    source_address_prefix        = local.subnet_func
    destination_address_prefixes = [local.pe_ip.blob, local.pe_ip.queue, local.pe_ip.table]
  }

  # ★ 改善策: Function 受信 PE で Function 送信サブネットを許可
  dynamic "security_rule" {
    for_each = var.pe_nsg == "strict_allow_func_outbound" ? [1] : []
    content {
      name                       = "allow-func-out-to-func-pe"
      priority                   = 120
      direction                  = "Inbound"
      access                     = "Allow"
      protocol                   = "Tcp"
      source_port_range          = "*"
      destination_port_range     = "443"
      source_address_prefix      = local.subnet_func
      destination_address_prefix = local.pe_ip.func
    }
  }

  security_rule {
    name                       = "deny-vnet-in"
    priority                   = 4000
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_port_range          = "*"
    destination_port_range     = "*"
    source_address_prefix      = "VirtualNetwork"
    destination_address_prefix = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "pe" {
  count = var.pe_nsg == "off" ? 0 : 1

  subnet_id                 = azurerm_subnet.pe.id
  network_security_group_id = azurerm_network_security_group.pe[0].id
}

# NSG フローログは使わず、拒否の有無は Firewall ログ / 関数側のエラーで判断する

# ----------------------------------------------------------------------------
# Private DNS
# ----------------------------------------------------------------------------
locals {
  private_dns_zones = {
    blob  = "privatelink.blob.core.windows.net"
    queue = "privatelink.queue.core.windows.net"
    table = "privatelink.table.core.windows.net"
    sites = "privatelink.azurewebsites.net"
  }
}

resource "azurerm_private_dns_zone" "this" {
  for_each = local.private_dns_zones

  name                = each.value
  resource_group_name = azurerm_resource_group.this.name
}

resource "azurerm_private_dns_zone_virtual_network_link" "this" {
  for_each = local.private_dns_zones

  name                = "link-${each.key}"
  private_dns_zone_id = azurerm_private_dns_zone.this[each.key].id
  virtual_network_id  = azurerm_virtual_network.this.id
}
