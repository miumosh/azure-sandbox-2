# VNet フローログ + Traffic Analytics に共有キーは不要 — 検証結果と「必要」説の出所

## 結論

- VNet フローログのストレージへの書き込みにも、Traffic Analytics (TA) の読み取りと LAW への転送にも、**ストレージの共有キー (`allowSharedKeyAccess`) は不要**。
- `publicNetworkAccess=Disabled` + `defaultAction=Deny` + `bypass=AzureServices` + 共有キー無効の構成で、LAW (`NTANetAnalytics`) まで届くことを実測で確認した (2026-11-15)。
- 「共有キーが必要」という情報が広まっているのは、公式ドキュメントにある「**まずキーで試し、失敗したらトークンに切り替える**」という実装の記述などが、必須要件と誤読されたためと推測される。

## 1. 検証結果 (根拠)

詳細は [../bypass/README.md](../bypass/README.md) を参照。

### 構成 (japaneast)
- ストレージ: `publicNetworkAccess=Disabled` / `defaultAction=Deny`
- フローログ: VNet 対象 / v2 / TA 10 分間隔 / パターンごとに新規 LAW
- 変えたのは bypass と共有キーだけ (4 パターン)

### 結果

| パターン | bypass | 共有キー | TA 初回読み取り | NTANetAnalytics 初着 | 作成→初着 | NTANetAnalytics 件数 |
|---------|--------|---------|----------------|---------------------|----------|---------------------|
| `azsvc` | AzureServices | 有効 | 04:17Z | 04:46Z | 約 5h41m | 411 |
| `azsvc-log-met` | +Logging,Metrics | 有効 | 04:32Z | 04:44Z | 約 5h39m | 409 |
| `azsvc-nokey` | AzureServices | **無効** | 04:47Z | 04:53Z | 約 5h34m | 361 |
| `azsvc-log-met-nokey` | +Logging,Metrics | **無効** | 04:47Z | 04:54Z | 約 5h35m | 411 |

### ストレージ側の認証方式 (共有キー無効パターンのトランザクション内訳、約 14 時間分)

| 処理 | API | 認証方式 / 結果 | 件数 |
|------|-----|----------------|------|
| フローログ作成時の検証 | `CreateContainer` / `PutBlob` | `AccountKey/Success` | 各 1 |
| フローログの書き込み | `PutBlock` / `PutBlockList` | `OAuth/Success` | 約 850 / 約 820 |
| TA の読み取り | `GetBlob` / `ListBlobs` / `GetBlockList` / `GetBlobProperties` | `TrustedAccess/Success` | 約 320 / 約 200 / 約 50 / 約 100 |

- **書き込みは OAuth (Entra ID トークン)、TA の読み取りは信頼されたサービス経路 (`TrustedAccess`)** で、どちらも共有キーに依存していない。
- 共有キーが有効なパターンと比べても、件数・到着時刻に差はなかった。

### 補足: 共有キー無効なのに `AccountKey/Success` が記録された
共有キーを無効にしたストレージでも、作成時の検証 (`CreateContainer` / `PutBlob`) が `AccountKey/Success` と記録された。
- 通常は、共有キーを無効にすると AccountKey 認証は拒否される。
- Network Watcher の作成時検証が、通常の共有キー認証とは別の扱いになっていると考えられる。理由は確認していない。
- いずれにしても、この検証が失敗してもフローログの作成は止まらず (FAQ のフォールバック)、その後の書き込みは OAuth で行われる。

## 2. 「共有キーが必要」説の出所 (推測)

はっきりした一次情報 (「共有キーが必須」と明記したドキュメント) は見つからなかった。代わりに、**「キーを使っている」と読める記述が複数あり、それが必須要件と誤解されて広まった**可能性が高い。

### (1) FAQ の「キーで接続し、失敗したらトークン」という記述 — 最有力

[Network Watcher FAQ](https://learn.microsoft.com/en-us/azure/network-watcher/frequently-asked-questions) の「Why do I see some 403 errors in storage account activity logs?」:

> Network Watcher has a built-in fallback mechanism that it uses when connecting to a storage account behind a firewall (firewall enabled). It tries to connect to the storage account using a key, and if that fails, it switches to a token. In this case, a 403 error is logged in the storage account activity log.

- 意味は「**まずキーを試し、だめならトークン (OAuth) を使う**」で、キーは必須ではない。
- 「キーで接続する」の部分だけを拾うと、「共有キーが必要」と読めてしまう。
- 今回の観測 (作成時は `AccountKey`、書き込みは `OAuth`) と一致する。

### (2) RBAC ドキュメントで、フローログに `listKeys` などが必要とされている

[Azure RBAC permissions for Network Watcher](https://learn.microsoft.com/en-us/azure/network-watcher/required-rbac-permissions) のフローログの項目に、次の権限が載っている。
- `Microsoft.Storage/storageAccounts/listKeys/Action`
- `listAccountSas/Action`
- `listServiceSas/Action`

「キーや SAS を取得する権限が要る」→「キーで書き込んでいる」→「共有キーが必要」と推論されやすい。実際には (1) の「キーを先に試す」動作のための権限と考えられる。

### (3) NSG フローログ時代の情報 (推測、一次情報は未確認)

- 古い NSG フローログは、キーで書き込む前提だった。
- 当時は「ストレージのキーをローテーションすると書き込みが止まる」といった注意書きやトラブル事例が出回っていた。
- マネージド ID や OAuth に対応する前のこうした情報が、VNet フローログにもそのまま当てはめられている可能性がある。

### (4) TA サービスが SAS を発行している

- 2026-11-14 の AVM 環境 (共有キー有効) で、TA サービスのプリンシパルが `Microsoft.Storage/storageAccounts/ListServiceSas/action` を呼んでいた。SAS はアカウントキーで署名するので、「キー必須」の連想を補強する。
- ただし 2026-11-15 の検証では、共有キーが無効でも TA の読み取りは `TrustedAccess` で成功した。**SAS は実際の読み取りには使われていない (または、使えなくても他の経路で読める)** と考えられる。

### (5) 一般論の混同 (AI による一般化を含む)

- 「共有キーを無効にすると AzCopy・Storage Explorer・一部の Azure サービスが動かなくなる」という一般的な注意喚起は、[Microsoft Q&A](https://learn.microsoft.com/en-us/answers/questions/401852/im-getting-error-message-key-based-authentication?page=2) などに数多くある。
- これが (1)〜(4) の断片と混ざり、「フローログには共有キーが必要」という断定に変わったと考えられる。

## 3. 共有キーを無効にするときの注意点

| 項目 | 内容 |
|------|------|
| 403 の記録 | 作成時の「キーでの試行」が失敗すると、ストレージのアクティビティログ / メトリクスに 403 が記録されることがある (FAQ に記載)。監視で 403 を拾っている場合は誤検知に注意 |
| bypass | `publicNetworkAccess=Disabled` または `defaultAction=Deny` の場合、`bypass=AzureServices` は**必須**。書き込み (作成時の検証含む) と TA の読み取りの両方がこの経路を通る。`Logging` / `Metrics` は不要 |
| 初回の遅延 | TA は初回、作成から約 5〜6 時間データが届かない。共有キーの設定とは無関係で、共有キー有効でも同じだった。判断は 6 時間以上待ってから行う |
| 自分で Blob を読む場合 | フローログの Blob をユーザーやツールで読むときは、共有キーではなく Entra ID 認証 (`--auth-mode login` + `Storage Blob Data Reader` など) を使う |

## 4. 推奨設定 (CLI)

```bash
az storage account update -g <rg> -n <sa> \
  --public-network-access Disabled \
  --default-action Deny \
  --bypass AzureServices \
  --allow-shared-key-access false

az network watcher flow-log create -l <region> -n <flowlog> \
  --vnet <vnet-id> --storage-account <sa-id> \
  --log-version 2 --retention <days> \
  --traffic-analytics true --workspace <law-resource-id> --interval 10
```

## 5. 参考

- [Network Watcher FAQ](https://learn.microsoft.com/en-us/azure/network-watcher/frequently-asked-questions): キーを先に試し、失敗したらトークンに切り替える動作 / ファイアウォール付きストレージ (信頼されたサービス) / TA の初回
- [Azure RBAC permissions for Network Watcher](https://learn.microsoft.com/en-us/azure/network-watcher/required-rbac-permissions)
- [Microsoft Q&A: key based authentication error](https://learn.microsoft.com/en-us/answers/questions/401852/im-getting-error-message-key-based-authentication?page=2)
- 本リポジトリ内の関連記録
  - [../bypass/README.md](../bypass/README.md): bypass × 共有キーの 4 パターン検証
  - [ta-verification-2026-11-14.md](ta-verification-2026-11-14.md): AVM / Policy による TA 検証 (`ListServiceSas` の観測、初回の遅延)
  - [../README.md](../README.md): ストレージ設定の検証 (11-13)、全体のまとめ
