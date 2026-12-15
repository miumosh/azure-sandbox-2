# Flex Consumption 完全閉域デプロイ検証

Azure Functions **Flex Consumption (Python)** を、Function とデプロイ用 Storage の両方を完全閉域にして動かし、
**閉域の VM でビルドした Zip を OneDeploy すると、デプロイ自体は成功するのにデプロイセンターでエラー (タイムアウト等) になる**
事象と、その改善策を確かめる。

確かめたいこと:

1. ベースライン (完全閉域) で事象が再現するか
2. 改善策「**Function の受信側で Function の送信 (VNet 統合サブネット) を許可する**」で解消するか
3. 代わりに「**Azure サービスを許可する**」で解消するか (内部でよしなに通るか)

- インフラ / パターン切り替え: Terraform (`terraform.tfvars` または `-var`)
- ビルド / デプロイ / 確認: `deploy.sh` (az CLI。VM 上の作業は `az vm run-command invoke`)

## 構成

```
                                   Internet (api.open-meteo.com / apt / PyPI / Entra ID / ARM)
                                        ▲
                          ┌─────────────┴─────────────┐
                          │ Azure Firewall (Basic)    │ FQDN 許可リスト以外は拒否 (ログ -> Log Analytics)
  vnet-pfc 10.50.0.0/16   │ AzureFirewallSubnet .0.0/26│
                          └─────▲───────────────▲─────┘
                    UDR 0/0 -> FW│               │UDR 0/0 -> FW
   ┌─────────────────────────────┴──┐   ┌────────┴──────────────────────┐
   │ snet-func-out 10.50.1.0/24     │   │ snet-vm 10.50.3.0/24          │
   │  (Microsoft.App/environments   │   │  vm-build-pfc (Ubuntu 24.04,  │
   │   委任, VNet 統合 = 送信)      │   │  Python 3.12, Public IP なし) │
   │  Function の実体がここから出る │   │  ビルド -> Zip -> OneDeploy   │
   └──────────────┬─────────────────┘   └────────┬──────────────────────┘
                  │ (VNet 内)                    │ (VNet 内)
   ┌──────────────▼──────────────────────────────▼─────────────────────┐
   │ snet-pe 10.50.2.0/24   (pe_nsg で NSG を付け外し)                  │
   │  .4 pe-func  (sites: 本体 + scm)   <- Function 受信                │
   │  .5 pe-st-blob / .6 queue / .7 table <- Storage (Zip / 出力 / ホスト)│
   └───────────────────────────────────────────────────────────────────┘
   Private DNS: privatelink.{azurewebsites.net, blob, queue, table}
```

| リソース | 内容 |
| --- | --- |
| Function App `func-pfc-xxxxxx` | Flex Consumption (FC1), Python 3.12, 2GB。システム割り当て MI。`fetch` (タイマー 5 分毎) / `ping` (HTTP) |
| Storage `stpfcxxxxxx` | 共有キー無効・MI 認証。`app-package` (デプロイ Zip)、`output` (取得結果)、ホスト用 blob/queue/table |
| Azure Firewall Basic | Function → `api.open-meteo.com` のみ / VM → apt・PyPI・Azure CLI・Entra ID・ARM のみ |
| VM `vm-build-pfc` | B2s。ビルドとデプロイ実行。MI に Storage Blob Data Contributor + Function の Website Contributor |
| Log Analytics | Firewall ログ (`AZFWApplicationRule` / `AZFWNetworkRule`)、関数ログ (`FunctionAppLogs`) |

関数 (`src/function_app.py`): API を `requests` で取得し、`output/<日時>.json` に Blob 出力バインド (MI) で保存。
JSON にはビルド ID が入るので、どの Zip が動いているか分かる。

## 検証パターン (変数)

改善策の「受信で送信を許可」が **どの層の話か** が 2 通り考えられるので、両方を変数にしている。

| 変数 | 値 | 意味 |
| --- | --- | --- |
| `function_inbound` | `private` (既定) | Function の publicNetworkAccess = Disabled。PE のみ |
| | `allow_outbound_subnet` | publicNetworkAccess = Enabled + アクセス制限 既定 Deny + **snet-func-out を Allow** (サービスエンドポイント Microsoft.Web 付与)。※ 改善策 (アクセス制限解釈) |
| | `allow_service_tag` | publicNetworkAccess = Enabled + アクセス制限 既定 Deny + **サービスタグ `AzureCloud` を Allow** (`function_allowed_service_tags` で変更可)。※「Azure サービス許可」解釈 1 |
| `pe_nsg` | `off` (既定) | PE サブネットに NSG なし (VNet 内は全通) |
| | `strict` | 閉域でよくある「VNet 内も既定拒否」。VM → PE、Function 送信 → Storage PE だけ許可 = **Function 送信 → Function 受信 PE は拒否** |
| | `strict_allow_func_outbound` | `strict` + **Function 送信 → Function 受信 PE を許可**。※ 改善策 (NSG 解釈) |
| `storage_inbound` | `private` (既定) | Storage の publicNetworkAccess = Disabled |
| | `trusted_services` | publicNetworkAccess = Enabled + 既定 Deny + **信頼された Azure サービスを許可**。※「Azure サービス許可」解釈 2 (Disabled のままだとこの例外は効かない) |

### 検証マトリクス (推奨順)

| # | function_inbound | pe_nsg | storage_inbound | 見たいこと |
| --- | --- | --- | --- | --- |
| 1 | private | off | private | ベースライン。事象が再現するか |
| 2 | private | strict | private | VNet 内拒否で事象が出る / 悪化するか |
| 3 | private | strict_allow_func_outbound | private | 改善策 (NSG 解釈) で 2 が直るか |
| 4 | allow_outbound_subnet | off (or 再現した NSG) | private | 改善策 (アクセス制限解釈) で 1 が直るか |
| 5 | allow_service_tag | 同上 | private | AzureCloud 許可で直るか (= 4 の代わりになるか) |
| 6 | private | 同上 | trusted_services | Storage の信頼済みサービス許可で直るか |

各ケースの判定 (`./deploy.sh case` が全部 `out/` に記録する):

| 観点 | どこで見るか |
| --- | --- |
| OneDeploy の結果 | `onedeploy` の exit_code / elapsed / stderr (タイムアウト・エラーメッセージ) |
| デプロイセンターの表示 | `status` の deploymentStatus (status / errors / ログ) ※ポータルのデプロイセンターも併せて確認 |
| 実際に新しい Zip が動いたか | `check` の `/api/ping` の build_id、`output/*.json` の build_id |
| 関数が同期されたか | `status` の関数一覧に `fetch` / `ping` が出るか |
| 外に何をしに行って落ちたか | `fwlog` (Firewall の Deny)。Function (10.50.1.x) からの拒否があれば、閉域で足りない宛先が分かる |

## 手順

```bash
cp terraform.tfvars.sample terraform.tfvars   # subscription_id を設定 (済み)
terraform init
terraform apply                  # 約 15〜20 分 (Firewall が長い)

./deploy.sh vmprep               # VM に python3-venv / zip / Azure CLI (初回のみ)
./deploy.sh case                 # #1 ベースライン: build -> onedeploy -> 3 分待ち -> status / check / fwlog

# パターンを変えて繰り返す (tfvars を書き換えても、-var でもよい)
terraform apply -var pe_nsg=strict
./deploy.sh case
terraform apply -var pe_nsg=strict_allow_func_outbound
./deploy.sh case
terraform apply -var function_inbound=allow_outbound_subnet
./deploy.sh case
...

terraform destroy                # 終わったら必ず (コストの 8 割が Firewall: cost.md)
```

個別ステップ: `./deploy.sh build | onedeploy | blobdeploy | status | check | fwlog` (`./deploy.sh` で一覧)。
`blobdeploy` は OneDeploy を使わず Zip を `app-package` に直接置いて restart する参考パターン
(Flex がどの Blob 名を読むかは onedeploy 後の `check` の app-package 一覧で確認してから使う)。

## 注意 / 前提

- **リモートビルドはしない** (`--build-remote false`)。依存は VM で `pip install --target .python_packages/lib/site-packages`。
  VM (Ubuntu 24.04) の Python 3.12 と Function の `python_version` を揃えること (ネイティブ拡張の ABI)。
- Storage がパブリック無効なので、Terraform は data plane を読まない設定 (`features.storage.data_plane_available = false`)、
  コンテナーは ARM 経由 (`storage_account_id`) で作る。Blob の中身の確認は VM から (`check`)。
- `allow_outbound_subnet` / `allow_service_tag` は **Function のパブリックエンドポイントを開ける** (既定 Deny + 許可ルール)。
  「完全閉域」の要件からは外れるので、効いた場合もその点を含めて評価する。特に AzureCloud は Azure 上の他テナントも含む。
- `allow_outbound_subnet` にすると snet-func-out にサービスエンドポイント Microsoft.Web が付き、そのサブネットから
  `*.azurewebsites.net` のパブリック IP 宛は Firewall を通らなくなる (Private DNS で PE に解決される名前は従来どおり PE)。
- VM は JST 23:00 に自動シャットダウン。翌日は `az vm start -g rg-pfc -n vm-build-pfc`。
- コスト: `cost.md` (固定費 約 80 円/時、1 日 約 1,950 円)。

## 検証結果 (2026-12-16, japaneast)

ログ: `out/` (各ケースの build / onedeploy / status / check / fwlog)

| # | function_inbound | pe_nsg | storage_inbound | OneDeploy | 新しい Zip の稼働 |
| --- | --- | --- | --- | --- | --- |
| 1 | private | off | private | ✅ exit 0, 128s `Deployment was successful.` | ✅ |
| 2 | private | **strict** | private | ❌ exit 1, 441s `Deployment was successful with Error: The request was canceled due to the configured HttpClient.Timeout of 100 seconds elapsing.` (**事象再現**) | ✅ |
| 3 | private | **strict_allow_func_outbound** | private | ✅ exit 0, 125s | ✅ |
| 4 | allow_outbound_subnet | strict | private | ❌ #2 と同じ 100 秒タイムアウト | ✅ |
| 5 | allow_service_tag (AzureCloud) | strict | private | ❌ 同上 | ✅ |
| 6 | private | strict | trusted_services | ❌ 同上 | ✅ |

### 結論

- 事象の原因は、デプロイ処理 (Kudu) が **VNet 統合サブネット (Function 送信) から自分自身の受信 PE** へアクセスしようとして、
  PE サブネットの NSG (VNet 内既定拒否) に止められること。kudu-state 上は `Kudu-RemoveWorkersStep` で止まり 100 秒タイムアウト。
  Zip のアップロードと関数の反映は済んでいるので「デプロイは成功、デプロイセンターではエラー」になる。
- 改善策「Function の受信で Function の送信を許可」は **正しい**。効くのは **PE サブネットの NSG で
  snet-func-out → Function 受信 PE の TCP 443 を許可** する形 (#3)。
- 「Azure サービスを許可」系 (アクセス制限で送信サブネット / AzureCloud を許可、Storage の信頼済みサービス許可) では **直らない** (#4〜#6)。
  アプリのホスト名は Private DNS で PE に解決され、通信は PE 経由で NSG に掛かるため、パブリックエンドポイント側の許可は効かない。
  #4 / #5 はパブリックエンドポイントを開ける副作用だけが残る。
- Function の送信サブネットからの Firewall 拒否は全ケースで 0 件 (外向き通信は原因ではない)。

### 別の落とし穴: 自動で入るキー接続文字列 `AzureWebJobsStorage`

- Flex を作成すると、**アカウントキー入りの `AzureWebJobsStorage` 接続文字列が自動で追加される** (Terraform では未指定)。
- 接続文字列は `AzureWebJobsStorage__accountName` (MI) より優先されるため、Storage の共有キーが無効だと 403 でホストが起動しない。
  OneDeploy は `Kudu-SyncTriggerStep` 503 → CLI では `Failed to fetch host key` (exit 3) で失敗し、ping も `Function host is not running` (503)。
- 設定を削除すれば MI で正常起動する。`function.tf` の `terraform_data.remove_key_based_webjobs_storage` で作成直後に削除している
  (Terraform は以後この設定を差分にしない)。
- 本番で同様の失敗が出た場合は、ネットワーク (NSG) とあわせてこの設定の有無も確認すること。

### 未確認

- ポータルのデプロイセンターの表示そのもの (ARM の `deploymentStatus` は空。判定は CLI 出力と Storage 上の `kudu-state-*.json` で行った)。
