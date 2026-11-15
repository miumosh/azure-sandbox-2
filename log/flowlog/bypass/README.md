# bypass パターン別: パブリックアクセス無効ストレージ + VNet フローログ + Traffic Analytics

## 目的
1. **ストレージの publicNetworkAccess を Disabled にし、bypass だけを設定した構成** で、フローログが LAW (Traffic Analytics) まで届くかを確かめる
2. **bypass は `AzureServices` だけで足りるか** を確かめる (`Logging` / `Metrics` は不要か)
3. **共有キーを無効にしても TA が読めるか** を確かめる
   - 前回の AVM 環境 (共有キー有効) では、TA サービスが `ListServiceSas` (アカウントキーで署名する SAS) を呼んでいた
   - 共有キーが無効だと TA が読めない可能性がある

## 構成 (japaneast)

| パターン | bypass | 共有キー | VNet | フローログ作成 |
|---------|--------|---------|------|---------------|
| `azsvc` | `AzureServices` | 有効 | 10.60.0.0/16 | 2026-11-14 23:05Z |
| `azsvc-log-met` | `AzureServices, Logging, Metrics` | 有効 | 10.61.0.0/16 | 2026-11-14 23:05Z |
| `azsvc-nokey` | `AzureServices` | **無効** | 10.62.0.0/16 | 2026-11-14 23:19Z |
| `azsvc-log-met-nokey` | `AzureServices, Logging, Metrics` | **無効** | 10.63.0.0/16 | 2026-11-14 23:19Z |

共通の設定:
- **ストレージ**: `publicNetworkAccess=Disabled` / `defaultAction=Deny`
- **フローログ**: VNet 対象 / v2 / 保持 7 日 / **TA 10 分間隔**
- **VM**: B1s / パブリック IP なし / 毎分外向き HTTP(S)
- パターンごとに VNet・VM・ストレージ・LAW・フローログを分けて、相互に影響しないようにした
- 4 本ともフローログの作成は成功した (共有キーが無効でも作成時の検証は通る)

`bypass=None` は作成時の検証で `StorageCannotBeReached` になり作成自体ができないことを確認済み (README の検証 b / d) のため、対象外とした。

## 予想と判断基準

| 観測 | 意味 |
|------|------|
| `PutBlock` / `PutBlockList` (OAuth) が毎分ある | フローログの書き込みは成功 |
| `GetBlob` / `ListBlobs` (`TrustedAccess`) が 10〜15 分毎にある | TA が読みに来ている (bypass が効いている) |
| DCR `RowsReceived` > 0 / LAW に `NTANetAnalytics` | LAW まで到達 |

- 前回の検証では、初回の TA は作成から約 5 時間後に動き始めた ([../docs/ta-verification-2026-11-14.md](../docs/ta-verification-2026-11-14.md))。そのため 1 日待ってから判断する。
- `Logging` / `Metrics` はストレージ自身のログやメトリクス (Storage Analytics) を書き込むための例外で、フローログや TA とは関係ないと考えている。予想は「bypass の違いでは差が出ない」。
- 共有キーを無効にすると TA が読めない可能性がある。その場合は、書き込み (PutBlock) はあるのに `GetBlob` / `ListBlobs` が来ない、または失敗として現れるはず。

## 手順

```bash
terraform init
terraform apply          # terraform.tfvars に subscription_id
./check.sh 26h           # 1 日後に確認 (引数はメトリクスの遡り期間)
terraform destroy
```

## 結果 (2026-11-15 13:02Z 確認)

**4 パターンすべて LAW まで到達した。**

| パターン | bypass | 共有キー | 作成 | TA 初回読み取り | NTANetAnalytics 初着 | 作成→初着 | NTANetAnalytics 件数 | DCR RowsReceived |
|---------|--------|---------|------|----------------|---------------------|----------|---------------------|-----------------|
| `azsvc` | AzureServices | 有効 | 23:05Z | 04:17Z | 04:46Z | 約 5h41m | 411 | 771 |
| `azsvc-log-met` | +Logging,Metrics | 有効 | 23:05Z | 04:32Z | 04:44Z | 約 5h39m | 409 | 763 |
| `azsvc-nokey` | AzureServices | **無効** | 23:19Z | 04:47Z | 04:53Z | 約 5h34m | 361 | 706 |
| `azsvc-log-met-nokey` | +Logging,Metrics | **無効** | 23:19Z | 04:47Z | 04:54Z | 約 5h35m | 411 | 766 |

ストレージのトランザクション (約 14 時間分、4 パターンともほぼ同じ傾向):
- 書き込み: `PutBlock` / `PutBlockList` は `OAuth/Success` (約 800 件)
- TA の読み取り: `GetBlob` / `ListBlobs` / `GetBlockList` / `GetBlobProperties` は **すべて `TrustedAccess/Success`**。共有キーを無効にしても失敗はなかった

### 結論
1. **`publicNetworkAccess=Disabled` + `defaultAction=Deny` + bypass だけで、フローログは LAW (Traffic Analytics) まで届く。**
2. **bypass は `AzureServices` だけで十分。** `Logging` / `Metrics` を足しても、到着時刻と件数に差はなかった。
3. **共有キーは不要。** TA の読み取りは信頼されたサービスの経路 (`TrustedAccess`) で行われ、共有キーが無効でも成功した。
   - 前回の AVM 環境で見えた `ListServiceSas` の呼び出しは、実際の読み取りには使われていないと考えられる。
4. **初回の TA は、作成から約 5.5 時間後に動き出した。** 前回の AVM 環境 (約 5 時間) と同じ傾向が 4 パターンすべてで再現した。それ以降は 10〜15 分ごとに継続して届いている。
5. 届く順番は `NTATopologyDetails` が最初で、その後に `NTANetAnalytics` / `NTAIpDetails` が続く。

推奨されるストレージ設定 (CLI):

```bash
az storage account update -g <rg> -n <sa> \
  --public-network-access Disabled --default-action Deny --bypass AzureServices \
  --allow-shared-key-access false
```

### 補足
- 4 パターンとも `CreateContainer/OAuth/ClientOtherError = 2` が記録された。コンテナーが既にあるときの作成要求 (409 Conflict) と考えられ、実害はない。
- 共有キーを無効にしたストレージでも、作成時の検証 (`CreateContainer` / `PutBlob`) が `AccountKey/Success` と記録された。Network Watcher の作成時検証が、通常の共有キー認証とは別の扱いになっていると考えられる。理由は確認していない。
