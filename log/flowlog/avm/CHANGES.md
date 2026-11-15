# AVM examples/flow-log からの変更点

取得元: https://github.com/Azure/terraform-azurerm-avm-res-network-networkwatcher/tree/main/examples/flow-log
（モジュールは v0.3.2 を Registry から参照）

| ファイル | 変更 |
|---|---|
| main.tf | `source = "../../"` → Registry `Azure/avm-res-network-networkwatcher/azurerm` 0.3.2 |
| variables.tf | region の既定値 `norwayeast` → `japaneast` |
| terraform.tfvars | `enable_telemetry = false` |
| traffic.tf | 追加：通信発生用 B1s VM（サンプルの VM は通信しないため） |

サブスクリプションは環境変数 `ARM_SUBSCRIPTION_ID` で渡す。
| main.tf | `subnet_flowlog` / `nic_flowlog`（NSG 対象）を削除：`NsgFlowLogCreationBlocked`（2025/6/30 以降新規作成不可） |
| dependency.tf | VM モジュールに `encryption_at_host_enabled = false`：サブスクで `Microsoft.Compute/EncryptionAtHost` 未登録のため |

注意: サンプルの Key Vault は消去保護 (purge protection) が既定で有効。`terraform destroy` 後も論理削除の状態で 90 日残り、手動では purge できない (課金はなし)。
