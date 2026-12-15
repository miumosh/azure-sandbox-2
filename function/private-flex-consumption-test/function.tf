# ----------------------------------------------------------------------------
# Storage (1 アカウントで兼用)
#   app-package : デプロイ用 Zip の置き場 (Flex のデプロイストレージ)
#   output      : 関数が API から取ってきた JSON の出力先
#   その他       : AzureWebJobsStorage (タイマーのロック等。blob / queue / table)
#   共有キー無効、認証はすべてマネージド ID
# ----------------------------------------------------------------------------
resource "azurerm_storage_account" "this" {
  name                            = "st${local.name}${local.suffix}"
  location                        = azurerm_resource_group.this.location
  resource_group_name             = azurerm_resource_group.this.name
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  shared_access_key_enabled       = false
  allow_nested_items_to_be_public = false
  public_network_access_enabled   = var.storage_inbound == "trusted_services"

  network_rules {
    default_action = "Deny"
    bypass         = var.storage_inbound == "trusted_services" ? ["AzureServices"] : ["None"]
  }
}

resource "azurerm_storage_container" "package" {
  name                  = "app-package"
  storage_account_id    = azurerm_storage_account.this.id
  container_access_type = "private"
}

resource "azurerm_storage_container" "output" {
  name                  = "output"
  storage_account_id    = azurerm_storage_account.this.id
  container_access_type = "private"
}

locals {
  storage_pe = {
    blob  = local.pe_ip.blob
    queue = local.pe_ip.queue
    table = local.pe_ip.table
  }
}

resource "azurerm_private_endpoint" "storage" {
  for_each = local.storage_pe

  name                = "pe-st-${each.key}-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = azurerm_subnet.pe.id

  private_service_connection {
    name                           = "psc-st-${each.key}"
    private_connection_resource_id = azurerm_storage_account.this.id
    subresource_names              = [each.key]
    is_manual_connection           = false
  }

  ip_configuration {
    name               = "ip-${each.key}"
    private_ip_address = each.value
    subresource_name   = each.key
    member_name        = each.key
  }

  private_dns_zone_group {
    name                 = "default"
    private_dns_zone_ids = [azurerm_private_dns_zone.this[each.key].id]
  }
}

# ----------------------------------------------------------------------------
# Function App (Flex Consumption, Python, Linux)
# ----------------------------------------------------------------------------
resource "azurerm_service_plan" "this" {
  name                = "asp-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  os_type             = "Linux"
  sku_name            = "FC1"
}

locals {
  func_open = var.function_inbound != "private"
}

resource "azurerm_function_app_flex_consumption" "this" {
  name                = "func-${local.name}-${local.suffix}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  service_plan_id     = azurerm_service_plan.this.id

  runtime_name           = "python"
  runtime_version        = var.python_version
  instance_memory_in_mb  = 2048
  maximum_instance_count = 40

  # デプロイ用 Zip の置き場 (Blob コンテナー)。Function の MI で読む
  storage_container_type      = "blobContainer"
  storage_container_endpoint  = "${azurerm_storage_account.this.primary_blob_endpoint}${azurerm_storage_container.package.name}"
  storage_authentication_type = "SystemAssignedIdentity"

  # 送信: VNet 統合
  virtual_network_subnet_id = azurerm_subnet.func.id

  # 受信: function_inbound で切り替え
  public_network_access_enabled                  = local.func_open
  https_only                                     = true
  webdeploy_publish_basic_authentication_enabled = false

  identity {
    type = "SystemAssigned"
  }

  app_settings = {
    # AzureWebJobsStorage も MI (共有キー無効のため)
    "AzureWebJobsStorage__accountName" = azurerm_storage_account.this.name
    "AzureWebJobsStorage__credential"  = "managedidentity"
    "API_URL"                          = var.api_url
    "FETCH_SCHEDULE"                   = var.fetch_schedule
    "OUTPUT_CONTAINER"                 = azurerm_storage_container.output.name
  }

  site_config {
    # Firewall を経由させる (VNet 統合の全トラフィックを VNet へ)
    vnet_route_all_enabled = true

    ip_restriction_default_action     = local.func_open ? "Deny" : "Allow"
    scm_ip_restriction_default_action = local.func_open ? "Deny" : "Allow"
    scm_use_main_ip_restriction       = true

    dynamic "ip_restriction" {
      for_each = var.function_inbound == "allow_outbound_subnet" ? [1] : []
      content {
        name                      = "allow-func-outbound-subnet"
        priority                  = 100
        action                    = "Allow"
        virtual_network_subnet_id = azurerm_subnet.func.id
      }
    }

    dynamic "ip_restriction" {
      for_each = var.function_inbound == "allow_service_tag" ? var.function_allowed_service_tags : []
      content {
        name        = "allow-${lower(ip_restriction.value)}"
        priority    = 100 + ip_restriction.key
        action      = "Allow"
        service_tag = ip_restriction.value
      }
    }
  }

  lifecycle {
    # デプロイ (OneDeploy) で付く設定は Terraform で戻さない
    ignore_changes = [app_settings["WEBSITE_RUN_FROM_PACKAGE"], tags]
  }
}

# 作成時にアカウントキー入りの AzureWebJobsStorage (接続文字列) が自動で入る。
# 共有キー無効の Storage ではこれで認証できず、しかも __accountName (MI) より優先されるため
# ホストが起動しない (= OneDeploy の SyncTrigger が 503 で失敗する)。作成直後に消す。
# Terraform は以後この設定を差分として扱わない (再追加しない) ことを確認済み
resource "terraform_data" "remove_key_based_webjobs_storage" {
  triggers_replace = [azurerm_function_app_flex_consumption.this.id]

  provisioner "local-exec" {
    command = "az functionapp config appsettings delete -g ${azurerm_resource_group.this.name} -n ${azurerm_function_app_flex_consumption.this.name} --setting-names AzureWebJobsStorage -o none"
  }
}

# Function 受信用 PE (sites = 本体 + scm)
resource "azurerm_private_endpoint" "func" {
  name                = "pe-func-${local.name}"
  location            = azurerm_resource_group.this.location
  resource_group_name = azurerm_resource_group.this.name
  subnet_id           = azurerm_subnet.pe.id

  private_service_connection {
    name                           = "psc-func"
    private_connection_resource_id = azurerm_function_app_flex_consumption.this.id
    subresource_names              = ["sites"]
    is_manual_connection           = false
  }

  ip_configuration {
    name               = "ip-sites"
    private_ip_address = local.pe_ip.func
    subresource_name   = "sites"
    member_name        = "sites"
  }

  private_dns_zone_group {
    name                 = "default"
    private_dns_zone_ids = [azurerm_private_dns_zone.this["sites"].id]
  }
}

# Function の MI -> Storage (ホスト用 blob/queue/table + デプロイパッケージ + 出力)
resource "azurerm_role_assignment" "func_storage" {
  for_each = toset([
    "Storage Blob Data Owner",
    "Storage Queue Data Contributor",
    "Storage Table Data Contributor",
  ])

  scope                = azurerm_storage_account.this.id
  role_definition_name = each.value
  principal_id         = azurerm_function_app_flex_consumption.this.identity[0].principal_id
}

# 関数の実行ログ / ホストログ (プラットフォーム経由で送られるので Firewall は通らない)
resource "azurerm_monitor_diagnostic_setting" "func" {
  name                       = "to-law"
  target_resource_id         = azurerm_function_app_flex_consumption.this.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.this.id

  enabled_log { category = "FunctionAppLogs" }
}
