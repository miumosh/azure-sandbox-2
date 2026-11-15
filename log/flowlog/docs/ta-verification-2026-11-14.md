# Traffic Analytics 検証ログ (2026-11-14): AVM サンプル / Azure Policy

前日 (2026-11-13) の CLI / Terraform 検証で「ストレージには書かれるが LAW (NTA*) に届かない」状態になった。
これを受けて、**実績のある作り方** でも同じになるかを確かめた。

| ID | 作り方 | ディレクトリ |
|----|--------|-------------|
| AVM | AVM 公式 `Azure/avm-res-network-networkwatcher` v0.3.2 の `examples/flow-log` (azapi, API 2023-11-01) | [`../avm/`](../avm/) |
| POL | 組み込みポリシー「Configure virtual network to enable Flow Log and Traffic Analytics」(`3e9965dc-…`, DINE, ARM テンプレート API 2022-09-01) + 修復タスク | [`../policy/`](../policy/) |

共通条件:
- サブスクリプションとリージョン (japaneast) は前日と同じ
- 操作ユーザーはサブスクリプション直付けの Owner
- TA の間隔は 10 分、LAW は新規作成
- VM は毎分外向きに通信させる

## タイムライン (UTC)

時刻はアクティビティログとコマンド出力によるもの。`caller=TA` は DCR / DCE を自動作成した TA サービスのプリンシパル (Network Traffic Analytics のサービス) を表す。

```text
---- AVM ----------------------------------------------------------------------
14:1x  terraform apply (サンプル原文 + Registry 参照 / region=japaneast / telemetry off / 通信用 VM 追加)
14:16:21 FAILED  flowLogs/write fl-subnet, fl-nic  … NsgFlowLogCreationBlocked
                 (NSG フローログは 2025/6/30 以降新規作成不可。サンプルが古い)
14:16:38 OK      flowLogs/write fl-vnet (VNet 対象, TA 10 分)               caller=ユーザー
14:18:10 FAILED  サンプルの VM … encryptionAtHost 機能未登録
14:2x  NSG フローログ 2 本を削除し、VM の encryption_at_host を無効化して再 apply → 成功
14:26:25 OK      dataCollectionEndpoints/write NWTA-<avm-ws>…               caller=TA
14:26:30 OK      dataCollectionRules/write     NWTA-<avm-ws>…               caller=TA
                 (フローログ作成の 10 分後に TA が DCR / DCE を作成 = TA の制御プレーンは動作)
14:51  ストレージ: PutBlock/PutBlockList (OAuth) 継続。TA の GetBlob / ListBlobs は 0。NTA* テーブルなし
15:27  同上 (作成から 70 分)
17:08  同上 (作成から 2 時間 50 分)

---- POL ----------------------------------------------------------------------
14:15  RG / LAW / ストレージ (既定 = 公開・共有キー有効) / VNet / VM を作成
14:17  ポリシーを RG スコープに割り当て (システム割り当て MI)
       MI に Contributor を付与 (検証 RG と NetworkWatcherRG)
14:21  コンプライアンス評価: VNet = NonCompliant
14:32  修復タスク 1 を作成
14:49:53 FAILED  flowLogs/write (caller=ポリシー MI)
                 … TAUserDoesNotHavePermissions
                   "User does not have permissions to enable Traffic Analytics"
                 ※ フローログ自体は provisioningState=Failed で残る
14:52  MI にサブスクリプションの Reader を追加
14:54  修復タスク 2 → Succeeded だがデプロイは行われない
       (Failed のフローログが enabled / TA enabled / interval 10 を満たすため、
        existenceCondition 上「準拠」と判定された)
14:55:34 OK      Failed のフローログを削除
15:08  再評価 → 修復タスク 3
15:25:46 FAILED  flowLogs/write … TAUserDoesNotHavePermissions (サブスクリプションの Reader でも不足)
16:35:19 MI にサブスクリプションの Contributor を付与 (ユーザー承認済み)
16:35:27 OK      Failed のフローログを削除
16:45  再評価 → 修復タスク 4
16:59:14 OK      dataCollectionEndpoints/write NWTA-<pol-ws>…               caller=TA
16:59:17 OK      dataCollectionRules/write     NWTA-<pol-ws>…               caller=TA
16:59:22 OK      flowLogs/write (caller=ポリシー MI) → Succeeded
17:09:13 OK      flowLogs/write (caller=ポリシー MI, 再 PUT)
17:09:14 OK      DCE / DCR を TA が再書き込み
17:08  ストレージ: TA の GetBlob / ListBlobs は 0。NTA* テーブルなし
       (以降、両環境とも利用者側の操作はなし)

---- AVM: TA が自発的に動き出す ------------------------------------------------
17:02〜18:20  5 分毎の監視: 両環境とも NTA* テーブルなし / TA の読み取り 0
18:58    ストレージに TA の読み取り開始: GetBlob/TrustedAccess=10, ListBlobs/TrustedAccess=4
         DCR RowsReceived_Count=45 (初の受信)
         ★ フローログ作成 (14:16:38) から 約 4 時間 42 分後。きっかけとなる操作はアクティビティログに無い
18:59:34 NTATopologyDetails  初レコード (取り込み 19:01:56)
19:10:03 OK      storageAccounts/ListServiceSas/action                    caller=TA
19:11:06 NTAIpDetails        初レコード (取り込み 19:13:58)
19:11:08 NTANetAnalytics     初レコード (取り込み 19:13:52)
19:13〜22:41  15 分毎に GetBlob/ListBlobs (TrustedAccess)。DCR 受信 14〜37 行/15 分。NTANetAnalytics は継続して増加
22:42    最終確認: NTANetAnalytics 234 / NTAIpDetails 94 / NTATopologyDetails 31 件

---- POL --------------------------------------------------------------------
22:42    最終確認 (作成 16:59 から 約 5 時間 43 分): NTA* テーブルなし / TA の読み取り 0 / DCR 受信 0
         ストレージへの PutBlock/PutBlockList は継続 (435 / 417)

---- 後片付け ----------------------------------------------------------------
22:5x  POL: フローログ / 修復タスク / 割り当て / MI のロール割り当て (サブスクリプションの Reader・Contributor, NetworkWatcherRG の Contributor) / RG を削除 (policy/cleanup.sh)
       AVM: terraform destroy (22 リソース)。22:51 完了
       残存確認: RG / フローログ / ポリシー割り当て / MI のロール割り当てはすべてなし
       例外: Key Vault kv-cnst は AVM モジュールの既定で消去保護が有効なため purge 不可
             (論理削除のまま 2027-02-12 に自動消去。課金なし)
```

## 結果

| | AVM | POL |
|---|---|---|
| フローログ作成 | 14:16:38 成功 (NSG 対象の 2 本は作成不可) | 16:59:22 成功 (MI に**サブスクリプションの Contributor** を付けて 4 回目で成功) |
| DCR / DCE (`NWTA-*`) 自動作成 | 14:26 (作成の 10 分後) | 16:59 (作成と同時)、17:09 に再書き込み |
| TA のストレージ読み取り開始 | **18:58 (作成から約 4 時間 42 分後)** | 22:42 時点でなし (約 5 時間 43 分経過) |
| LAW (NTANetAnalytics) 初着 | **19:13 取り込み (作成から約 4 時間 57 分後)** | 22:42 時点でなし |

### わかったこと

1. **このサブスクリプションでも TA は正常に動いた。ただし初回は約 5 時間かかった。**
   - 待っている間は TA によるストレージの読み取りが 0 で、DCR の受信も 0。エラーはどこにも出ない。
   - そのため、外から見ると「壊れている」状態と区別がつかない。
   - 前日 (11-13) の検証は、CLI が約 3 時間、Terraform が約 1 時間、CLI v が約 1.3 時間で削除していた。**届く前に消していた可能性が高い**。
2. **TA の読み取りは「信頼されたサービス」(`Authentication=TrustedAccess`) として行われる。**
   - ストレージを Disabled または Deny にする場合、`bypass AzureServices` は TA の読み取りにも必要と考えられる。
   - 今回の AVM 環境のストレージは全公開だったので、この点は推定。
3. **TA の有効化時には、有効化する ID に対して権限チェック (`TAUserDoesNotHavePermissions`) がある。**
   - RG 単位の Contributor (検証 RG と NetworkWatcherRG) やサブスクリプションの Reader では通らず、**サブスクリプションの Contributor** で通った。
   - ドキュメント上は、DCR / DCE の write と delete が「LAW のサブスクリプション」に対して必要とされている。
   - 権限が足りないと**作成時にエラーになる**ので、「作成は成功したのに届かない」症状の原因にはならない。
4. **組み込みポリシーの癖**
   - 失敗して `provisioningState=Failed` になったフローログも、existenceCondition (enabled / TA enabled / interval) を満たすため「準拠」と判定され、修復が何もしなくなる。
   - 再試行するには、Failed のフローログを削除してから再評価と修復を行う。
   - 評価と修復は、それぞれ 10〜20 分かかる。
5. **AVM の `examples/flow-log` (2026-11 時点) は、そのままではデプロイできない。**
   - NSG フローログは新規作成できない (`NsgFlowLogCreationBlocked`)。
   - サンプルの VM は EncryptionAtHost 機能の登録が前提になっている。
6. **POL は約 5.7 時間で届かなかった。**
   - AVM より初着が遅いだけなのか、Failed の作成と削除を 2 回繰り返したことが影響したのかは切り分けていない。
   - 2 回目以降の有効化の方が速いのかも、未確認。

### 別環境への示唆

- 「CLI で作ったら届かない」は、**初回の遅延 (数時間) の間に判断した可能性がある**。まず 5〜6 時間以上待ち、次の 2 点を確認する。
  - ストレージ メトリクスに `GetBlob` / `ListBlobs` (`TrustedAccess`) が出ているか
  - DCR の `RowsReceived_Count` が 0 より大きいか
- TA が読みに来ているのに LAW に届かない場合は、別の問題 (DCR / DCE を操作していないか、LAW の設定など) を疑う。
- 読みにも来ていない場合は、次の 2 点を確認する。
  - ストレージが Disabled または Deny なら `bypass AzureServices`
  - 有効化した ID の権限 (作成時にエラーが出ていないか)

### 確認に使ったコマンド

```bash
# TA の読み取り (TrustedAccess) が来ているか
az monitor metrics list --resource <sa-id>/blobServices/default --metric Transactions \
  --interval PT15M --aggregation Total --offset 9h \
  --filter "ApiName eq '*' and Authentication eq '*'" -o json |
jq -r '.value[0].timeseries[] | ((.metadatavalues|map({(.name.value):.value})|add) as $m
  | select($m.apiname|test("^(GetBlob|ListBlobs)$")) | .data[] | select((.total//0)>0)
  | "\(.timeStamp[11:16])Z \($m.apiname)/\($m.authentication)=\(.total)")' | sort

# DCR の受信
az monitor metrics list --resource <NWTA-dcr-id> --metric RowsReceived_Count --interval PT15M --offset 9h -o table

# LAW (テーブルが 1 つも無いと BadArgumentError になる = 未着)
az monitor log-analytics query -w <workspace-customer-id> \
  --analytics-query "union withsource=T NTA* | summarize n=count(), firstT=min(TimeGenerated), firstIngest=min(ingestion_time()) by T" -o table
```
