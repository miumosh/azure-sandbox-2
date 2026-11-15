# VNet フローログの保存先ストレージのネットワーク設定 (CLI 検証)

[vnet/flowlog](../../vnet/flowlog/README.md) (Terraform) の続き。
「Public Network Access / Bypass をどう設定すればフローログが書き込まれるか」「出ないときに何が起きているか」を
Azure CLI だけで 8 パターン同時に検証した。

## 結論

| 問い | 答え |
|------|------|
| Public Network Access = `Disabled` で書き込めるか | **書き込める** (bypass = `AzureServices` が条件) |
| bypass (`AzureServices`) は必要か | **必要**。`Enabled` + `Deny` でも必要。不要なのは `Enabled` + `Allow` (全公開) のときか、フローログに UAMI を付けたときだけ |
| プライベートエンドポイントで代替できるか | **できない** (Network Watcher は PE を経由しない) |
| リソースインスタンスルールで代替できるか | **できない** (`networkWatchers` はルールに登録できない) |
| フローログのユーザー割り当て MI (UAMI) で代替できるか | **できる**。`Disabled` + bypass `None` でも、UAMI に `Storage Blob Data Contributor` があれば作成も書き込みも成功 |
| 共有キー無効でもよいか | **よい** (全シナリオで共有キー無効。書き込みは OAuth) |

### 推奨設定 (CLI)

```bash
# A. 信頼されたサービスの例外を使う (一般的)
az storage account update -g <rg> -n <sa> \
  --public-network-access Disabled --default-action Deny --bypass AzureServices \
  --allow-shared-key-access false

az network watcher flow-log create -l japaneast -n <name> --vnet <vnet-id> \
  --storage-account <sa-id> --retention 7 --log-version 2

# B. bypass も外したい場合: フローログに UAMI を付けて RBAC で書かせる
az role assignment create --assignee-object-id <uami-principal-id> --assignee-principal-type ServicePrincipal \
  --role "Storage Blob Data Contributor" --scope <sa-id>
az network watcher flow-log create ... --user-assigned-identity <uami-id>
#   ※ az CLI は ID 中の "resourceGroups" の大文字小文字を厳密に見る。
#     az identity show が返す "/resourcegroups/" (小文字) をそのまま渡すと
#     "Invalid resource ID format for a managed identity" で失敗する
```

## ログが「出ない」ときの切り分け

`Disabled` だと**ポータルのストレージブラウザー / `az storage blob list` は必ず拒否される**ので、書けていても見えない。
データプレーンを使わずに確認する:

```bash
SA_ID=$(az storage account show -g <rg> -n <sa> --query id -o tsv)

# コンテナーの有無 (ARM 経由)
az storage container-rm list --storage-account $SA_ID --query "[].{name:name, modified:lastModifiedTime}" -o table

# 書き込みの成否 (API / 認証方式 / 結果の別、1 分粒度)
az monitor metrics list --resource $SA_ID --metric Transactions --interval PT1M --offset 1h \
  --filter "ApiName eq '*' and Authentication eq '*' and ResponseType eq '*'" -o json |
jq -r '.value[].timeseries[] | ((.metadatavalues|map({(.name.value):.value})|add) as $m
  | .data[] | select((.total//0)>0)
  | "\(.timeStamp[11:16])Z \($m.apiname)/\($m.authentication)/\($m.responsetype)=\(.total)")' | sort
```

| メトリクスの様子 | 状態 | 対処 |
|------------------|------|------|
| `PutBlock` / `PutBlockList` `OAuth/Success` が毎分 | 正常 (見えていないだけ) | 閲覧は PE 経由 / Traffic Analytics |
| `CreateContainer/OAuth/AuthorizationError` が 1〜2 回で、その後なにも無い | 作成後に bypass が外れた (or PE だけで閉じている) | bypass = `AzureServices` に戻す。**再開まで 10 分以上**かかる |
| `PutBlock/OAuth/AuthorizationError` が毎分続く | コンテナー作成後に権限 / bypass を失った (UAMI のロール削除など) | bypass / ロールを戻す |
| 作成時の `CreateContainer` / `PutBlob` (AccountKey) しかない | 同上 (作成後の書き込みが始まっていない) | 同上 |
| 何も無い | フローログ側の問題 | `az network watcher flow-log show` の `enabled` / `targetResourceId`、対象に通信があるか |

**フローログ側の状態は書き込みに失敗していても `Succeeded` / `enabled=true` のまま**なので、フローログを見ても異常に気づけない。

## 検証結果 (2026-11-13, japaneast, az CLI 2.84.0)

全シナリオ共通: Standard_LRS / StorageV2 / 共有キー無効 / サブネット単位のフローログ (v2) / B1s VM が毎分外向き HTTP(S)。
作成後 15〜25 分のストレージメトリクス `Transactions` で判定。

| ID | publicNetworkAccess | defaultAction | bypass | 追加設定 | フローログ作成 | 書き込み |
|----|----|----|----|----|----|----|
| a | Disabled | Deny | AzureServices | - | OK | **OK** (OAuth/Success 68 回) |
| b | Disabled | Deny | None | - | **NG** `StorageCannotBeReached` | **NG** ※1 |
| c | Enabled | Deny | AzureServices | - | OK | **OK** |
| d | Enabled | Deny | None | - | **NG** `StorageCannotBeReached` | **NG** ※1 |
| e | Enabled | Allow | None | - | OK | **OK** |
| f | Disabled | Deny | None | プライベートエンドポイント (blob) | **NG** `StorageCannotBeReached` | **NG** ※1 |
| g | Disabled | Deny | None | リソースインスタンスルール (networkWatchers) | ルール登録が `InvalidValuesForRequestParameters` で失敗 → **NG** `StorageCannotBeReached` | **NG** ※1 |
| h | Disabled | Deny | None | フローログに UAMI + Storage Blob Data Contributor | **OK** | **OK** (OAuth/Success) |

※1 作成時に拒否されるので、一時的に bypass = `AzureServices` にして作成 → 2 分後に `None` へ戻して書き込みを観察した。
いずれも `CreateContainer/OAuth/AuthorizationError` が 1〜2 回出たきりで、その後 20 分以上リトライが見られなかった。

### 追加テスト

| 操作 (13:02Z) | 結果 |
|------|------|
| b の bypass を `AzureServices` に戻す | **13:15Z に `CreateContainer` / `PutBlock` OAuth/Success** で再開。フローログの再作成は不要だが**約 13 分**かかった |
| h の UAMI からロールを削除 | 13:04Z から `PutBlock/OAuth/AuthorizationError` が毎分 (1〜4 回)。UAMI の権限で書いていたことの裏付け |

### わかったこと

- **フローログ作成時に到達性チェックがある**: 作成 API の中で `CreateContainer` + `PutBlob` が **AccountKey 認証**で 1 回ずつ走る
  (共有キー無効でも成功する内部経路)。ここで信頼されたサービスとして通れないと `StorageCannotBeReached` で作成自体が失敗する。
  前回 (Terraform) 検証で「発生元不明」としていた AccountKey の `CreateContainer` / `PutBlob` はこれ
- 作成後の実際の書き込みは **OAuth** (bypass 経由でも UAMI 経由でも)
- UAMI を付けたフローログは、bypass 無しでも作成時チェックを通る (UAMI の RBAC で判定されているとみられる)
- プライベートエンドポイントは Network Watcher の書き込みには使われない
- bypass を外す → 戻すの反映: 外したときは 2〜3 分 (前回検証)、戻したときの再開は約 13 分 (今回)

## Traffic Analytics (Log Analytics) への転送

「ストレージには出ているのに LAW (NTANetAnalytics) に届かない」という別環境の症状を受けて、同じサブスクリプションで検証した。

**結論 (2026-11-14 更新)**
- 初回の TA は、届くまでに約 5 時間かかった。
- 待っている間は、TA によるストレージの読み取りも DCR の受信も 0 で、エラーも出ない。
- 11-13 の CLI と Terraform の検証は、1〜3 時間で削除していたため「届かない」と判断していた。届く前に消していた可能性が高い。
- 詳しくは [docs/ta-verification-2026-11-14.md](docs/ta-verification-2026-11-14.md) を参照。
- 2026-11-15 追記: パブリックアクセス無効 + `bypass=AzureServices` のストレージでも、4 パターンすべて約 5.5 時間後に LAW に届いた。`Logging` / `Metrics` の追加も共有キーも不要だった ([bypass/README.md](bypass/README.md))。

### 検証した構成 (japaneast)

| 日付 | 環境 | 作り方 | 対象 | ストレージ | 観測時間 | LAW |
|------|------|--------|------|-----------|---------|-----|
| 11-13 | CLI a / c / e / h | 作成後 `flow-log update --workspace --traffic-analytics true --interval 10` | サブネット | a: Disabled+bypass / c: Enabled+Deny+bypass / e: 全公開 / h: UAMI | 約 3 時間で削除 | 0 件 |
| 11-13 | CLI v | `flow-log create --workspace ... ` で一括作成 | VNet | 全公開 + 共有キー有効 | 約 1.3 時間で削除 | 0 件 |
| 11-13 | Terraform (`terraform/`) | `azurerm_network_watcher_flow_log` + `traffic_analytics` | VNet | Disabled+bypass+共有キー無効 | 約 1 時間で削除 | 0 件 |
| 11-14 | AVM (`avm/`) | AVM `examples/flow-log` (azapi) | VNet | 全公開 + 共有キー有効 | 約 8.5 時間 | **作成から約 4 時間 57 分後に到着**、以降継続 |
| 11-14 | Policy (`policy/`) | 組み込みポリシー (DINE) + 修復タスク | VNet | 全公開 + 共有キー有効 | 約 5.7 時間 | 0 件 (未着のまま削除) |

**TA が動き出すと何が変わるか**
- ストレージに `GetBlob` / `ListBlobs` が 10〜15 分ごとに来るようになる。認証方式は `TrustedAccess`。
- DCR の `RowsReceived_Count` が 0 より大きくなる。
- 届く順番は `NTATopologyDetails` が先で、その約 12 分後に `NTANetAnalytics` / `NTAIpDetails`。

**有効化時の権限チェック**
- 有効化する ID の権限が足りないと、作成時に `TAUserDoesNotHavePermissions` で失敗する。
- RG 単位の Contributor やサブスクリプションの Reader では不足で、サブスクリプションの Contributor で通った。
- 作成時にエラーになるので、「作成は成功したのに届かない」症状の原因ではない。

以下の「確認したステータス」と「次の手」は、11-13 時点 (1〜3 時間経過時点) の記録。

- **フローログの ARM 定義は Terraform 版と CLI 版で名前以外完全一致** (`recordTypes: ""` / `enabledFilteringCriteria: ""` はサーバー既定値で、どちらでも入る)
- 共有キー有効 / 全公開のストレージでも届かない → **ストレージのネットワーク設定・共有キーは原因ではない**

### 確認したステータス (すべて正常・エラーなし)

| 対象 | 結果 |
|------|------|
| フローログ | `Succeeded` / `enabled` / TA `enabled` / interval 10 / workspaceId・Region・ResourceId 正しい |
| ストレージ | `PutBlock` / `PutBlockList` OAuth/Success 毎分。Blob の中身にフロー (flowTuples) あり。**TA による読み取り (GetBlob / ListBlobs) は有効化時の 1 回のみで、定期的な読み取りが一度も無い** |
| DCR / DCE (`NWTA-*`) | `NetworkTrafficAnalyticsService` が LAW の RG に自動作成 (有効化直後 + 10 分後に再更新、Succeeded)。DCR メトリクス (ApiCallReceived / RowsReceived / TransformationErrors / RowsDropped 等) **すべて 0** |
| LAW | Resource Health `Available`。PerGB2018 / 上限なし / ローカル認証有効 / 取り込みパブリック有効。NTA* テーブルは定義済みで 0 件。`_LogOperation` も空 |
| プロバイダー | Microsoft.Network / Insights / OperationalInsights / Storage すべて Registered |
| アクティビティログ / Service Health | 関連エラー・イベントなし |

→ 制御プレーン (DCR / DCE 作成) は動いているが、**TA の処理ジョブがストレージを読みに来ていない**。
利用者側から観測できるログ・ステータスは出尽くしており、原因は TA 内部 (サブスクリプション初回の遅延 or 処理の不具合) と推定。

### 次の手 (11-14 の結果を反映)
- まず **5〜6 時間以上** 待つ。判断は LAW ではなく、ストレージの `GetBlob` / `ListBlobs` (`TrustedAccess`) と DCR の `RowsReceived_Count` で行う
- それでも TA が読みに来なければ、ストレージの `bypass AzureServices` と、有効化した ID の権限を確認する
- それでも動かなければ Azure サポート (Network Watcher / Traffic Analytics) に問い合わせる。添付する情報は次の 3 つ
  - フローログのリソース ID
  - DCR の immutableId
  - ストレージに TA の読み取りが来ていないことを示すメトリクス

### 切り分けに使ったコマンド

```bash
# LAW (NTA テーブル)
az monitor log-analytics query -w <workspace-customer-id> \
  --analytics-query "union withsource=T NTA* | where TimeGenerated > ago(6h) | summarize n=count(), lastT=max(TimeGenerated) by T" -o table

# TA がストレージを読みに来ているか (Put 以外の API)
az monitor metrics list --resource <sa-id> --metric Transactions --interval PT5M --offset 2h \
  --filter "ApiName eq '*' and Authentication eq '*' and ResponseType eq '*'" -o json |
jq -r '.value[].timeseries[] | ((.metadatavalues|map({(.name.value):.value})|add) as $m
  | select($m.apiname|test("^Put")|not) | .data[] | select((.total//0)>0)
  | "\(.timeStamp[11:16])Z \($m.apiname)/\($m.authentication)/\($m.responsetype)=\(.total)")' | sort

# DCR が受信しているか
az monitor metrics list --resource <dcr-id> --metric ApiCallReceived_Count RowsReceived_Count --interval PT1H --offset 3h -o table
```

### 参考になった情報
- [microsoft/AzureMonitorCommunity #254](https://github.com/microsoft/AzureMonitorCommunity/issues/254):
  NWTA の DCR / DCE を消すと、同名 LAW を作り直しても届かなくなる (別名 LAW なら復旧)。今回は初回作成から届かないので別症状
- [Network Watcher FAQ](https://learn.microsoft.com/en-us/azure/network-watcher/frequently-asked-questions#traffic-analytics):
  NWTA DCR / DCE を操作しない / ロックしない、NSP 配下の LAW は非対応、初回は 30 分以上かかることがある
- [RBAC permissions](https://learn.microsoft.com/en-us/azure/network-watcher/required-rbac-permissions#traffic-analytics):
  有効化する人には LAW の `sharedkeys/action` と LAW サブスクリプションでの DCR / DCE 権限が必要。管理グループ継承の権限は非対応

## スクリプト

| ファイル | 内容 |
|----------|------|
| `env.sh` | 共通設定とシナリオ定義 (`SCENARIOS`) |
| `01-setup.sh` | RG / VNet / NSG / UAMI と、シナリオごとのサブネット + VM + ストレージ + フローログを作成。作成済みはスキップ (再実行で再開できる)。作成時の拒否は `.state.result` に記録 |
| `02-check.sh [offset]` | フローログ状態 / コンテナー / PutBlock 系メトリクスを一覧表示 |
| `99-cleanup.sh` | フローログ (NetworkWatcherRG 側) と RG を削除 |
| `terraform/` | Traffic Analytics 比較用の Terraform (VNet 対象 + Disabled ストレージ + LAW + TA 10 分)。`terraform.tfvars` に subscription_id を書いて `terraform apply` / `destroy` |
| `avm/` | AVM `avm-res-network-networkwatcher` v0.3.2 の `examples/flow-log` を最小限の変更で動かしたもの (変更点は `avm/CHANGES.md`)。`ARM_SUBSCRIPTION_ID` を設定して `terraform apply` / `destroy` |
| `bypass/` | bypass (`AzureServices` / `AzureServices,Logging,Metrics`) × 共有キー (有効 / 無効) の 4 パターン別に VNet + VM + Disabled ストレージ + LAW + フローログ (TA 10 分) を作る Terraform。`./check.sh` で書き込み / TA の読み取り / DCR / LAW を一覧表示 |
| `policy/setup.sh` / `policy/cleanup.sh` | 組み込みポリシー「Configure virtual network to enable Flow Log and Traffic Analytics」を RG に割り当て、修復タスクでフローログ + TA を作らせる。cleanup はポリシー MI のロール割り当て (サブスクリプション / NetworkWatcherRG) も削除する |

## ドキュメント一覧

| ドキュメント | 内容 |
|-------------|------|
| [README.md](README.md) (本書) | ストレージ設定の検証 (11-13)、TA の検証結果のまとめ、スクリプト一覧 |
| [docs/ta-verification-2026-11-14.md](docs/ta-verification-2026-11-14.md) | AVM サンプルとポリシーによる TA 検証のタイムライン (UTC、ログ形式) と結果。初回の TA は約 5 時間かかること、TA の読み取りは `TrustedAccess` であること、有効化時の権限チェック、ポリシーの癖、確認コマンド |
| [bypass/README.md](bypass/README.md) | パブリックアクセス無効 + bypass のストレージで TA が LAW まで届くかの検証。bypass (`AzureServices` のみ / `+Logging,Metrics`) × 共有キー (有効 / 無効) の 4 パターン。**結果: 4 パターンとも約 5.5 時間後に LAW に到達。bypass は `AzureServices` だけでよく、共有キーも不要** |
| [docs/non-required-shared-key-reason.md](docs/non-required-shared-key-reason.md) | フローログ + TA に共有キーが不要であることの検証根拠 (認証方式の内訳) と、「共有キーが必要」という情報の出所の推測 (FAQ の「キーを先に試す」記述、RBAC の `listKeys`、`ListServiceSas` など)、注意点と推奨設定 |
| [avm/CHANGES.md](avm/CHANGES.md) | AVM サンプルから変更した点 (NSG フローログの削除、EncryptionAtHost の無効化など) とその理由 |

Traffic Analytics を試すとき (CLI):

```bash
az network watcher flow-log update -l japaneast -n <flowlog> \
  --workspace <law-resource-id> --traffic-analytics true --interval 10
# ※ --workspace の ID は "resourceGroups" の大文字小文字を正規化して渡す (UAMI と同じ CLI の癖)
```

```bash
./01-setup.sh
# 15 分ほど待つ
./02-check.sh 40m
./99-cleanup.sh
```

費用: B1s × 8 台 + ストレージ 8 個で 1 時間あたり数十円程度。終わったら `99-cleanup.sh`。

## 参考

- [Virtual network flow logs](https://learn.microsoft.com/en-us/azure/network-watcher/vnet-flow-logs-overview)
- [Network Watcher FAQ - flow logs with a storage account behind a firewall](https://learn.microsoft.com/en-us/azure/network-watcher/frequently-asked-questions)
- [Trusted Azure services](https://learn.microsoft.com/en-us/azure/storage/common/storage-network-security-trusted-azure-services)
- [Guidelines & limitations: Azure Storage firewall](https://learn.microsoft.com/en-us/azure/storage/common/storage-network-security-limitations)
