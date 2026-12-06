# Defender for Cloud の継続エクスポートで Alerts / Assessments を Log Analytics に送る (Terraform)

Defender for Cloud の **継続的なエクスポート** (`Microsoft.Security/automations`) を Terraform で作り、
セキュリティアラート (Alerts) と推奨事項の評価結果 (Assessments) を Log Analytics ワークスペースへ送る。
Defender プランは一番安い **Defender for Key Vault (PerKeyVault)** だけを有効にする。

## 構成

```
Defender for Cloud (サブスクリプション全体)
 ├─ Alerts      (rule_set なし = 全重要度・全プランのアラート)
 └─ Assessments (rule_set なし = 全推奨事項)
        │  継続エクスポート "ExportToWorkspace" (action.type = Workspace)
        ▼
Log Analytics ワークスペース
 ├─ SecurityAlert           ← Alerts
 └─ SecurityRecommendation  ← Assessments
```

| ファイル | 内容 |
|----------|------|
| `main.tf` | RG / Log Analytics / Defender for Key Vault プラン / 継続エクスポート |
| `providers.tf` / `variables.tf` / `outputs.tf` | プロバイダ・変数・出力 |

## 使い方

```bash
cp terraform.tfvars.sample terraform.tfvars   # subscription_id を書く
terraform init
terraform apply
```

### サンプルアラートで検証する

```bash
SUB=$(az account show --query id -o tsv)
# サンプルアラートの API は centralus / westeurope でしか受け付けない
az rest --method post \
  --url "https://management.azure.com/subscriptions/$SUB/providers/Microsoft.Security/locations/centralus/alerts/default/simulate?api-version=2022-01-01" \
  --body '{"properties":{"kind":"Bundles","bundles":["KeyVaults"]}}'

W=$(terraform output -raw log_analytics_workspace_customer_id)
az monitor log-analytics query -w $W --analytics-query \
  "SecurityAlert | project TimeGenerated, AlertName, AlertSeverity, ProductName | take 20" -o table
az monitor log-analytics query -w $W --analytics-query \
  "SecurityRecommendation | summarize count() by RecommendationState" -o table
```

### 継続エクスポート設定を確認する

サブスクリプション内の継続エクスポート (`Microsoft.Security/automations`) を一覧する。
ポータルでは Defender for Cloud > 環境設定 > サブスクリプション > 継続的なエクスポート で見られるが、
表示されるのは名前が `ExportToWorkspace` / `ExportToEventHub` のものだけなので、API で見るのが確実。

```bash
SUB=$(az account show --query id -o tsv)
az rest --method get \
  --url "https://management.azure.com/subscriptions/$SUB/providers/Microsoft.Security/automations?api-version=2023-12-01-preview" \
  --query "value[].{name:name, id:id, enabled:properties.isEnabled, scopes:properties.scopes[].scopePath, actions:properties.actions, sources:properties.sources}" \
  -o json
```

`sources[].ruleSets` が `null` ならフィルタ無し (全件エクスポート)。

## SecurityCenterFree / Security (Security and Audit) ソリューションとは

**継続エクスポートでデータが届かない最大の原因**。

> **検証結果 (2026-12-06)**
> 1. ソリューション無しで automation を作成 → アラートを出しても 1 時間近く何も届かない
> 2. 後から SecurityCenterFree を追加 → テーブル定義はできるが、データは 0 件のまま (20 分以上)
> 3. **automation を作り直した (`terraform apply -replace=...`) → 約 3 分で `SecurityAlert` に届いた**
>
> 4. この順序を `depends_on` で固定した `main.tf` で destroy → apply し直し、サンプルアラート 5 件 +
>    カスタム評価 1 件を発生 → **約 3.5 分で SecurityAlert 5 件 / SecurityRecommendation 1 件がすべて届いた**
>
> つまり **「SecurityCenterFree が先、automation が後」の順序が必須**。既存環境で届かない場合は、
> ソリューションを追加した上で automation を作り直す (削除して再作成 / `-replace`) こと。

Log Analytics の「ソリューション」(`Microsoft.OperationsManagement/solutions`、旧 OMS ギャラリーの仕組み) の一種で、
ワークスペースに **Defender for Cloud 用のテーブル (`SecurityAlert` / `SecurityRecommendation` など) を
有効化する** 役割を持つ。ソリューションが無いワークスペースでは、継続エクスポートの設定 (automation) は
問題なく作れても、データは取り込まれず、テーブルもできない。

| ソリューション名 | プラン (product) | 中身 | 費用 |
|------------------|------------------|------|------|
| `SecurityCenterFree` | `OMSGallery/SecurityCenterFree` | Defender for Cloud の無料版用。継続エクスポートのテーブルを有効化する | 無料 |
| `Security` (Security and Audit) | `OMSGallery/Security` | 強化されたセキュリティ (旧 Azure Security Center Standard / Defender for Servers) 用。上記に加えて `SecurityEvent` (Windows セキュリティイベント) などのテーブルも持つ | ソリューション自体は無料。ただしワークスペース単位の Defender for Servers 課金 (旧方式) と結び付くことがあるので、エクスポート目的なら不要 |

- 公式ドキュメント: 「宛先ワークスペースでデータを見るには、Security and Audit か SecurityCenterFree のどちらかを有効にする必要がある」
  ([Benefits of continuous export](https://learn.microsoft.com/azure/defender-for-cloud/benefits-of-continuous-export))
- 既存環境で直すときの手順:
  1. `az resource list --resource-type Microsoft.OperationsManagement/solutions` でソリューションの有無を確認
  2. 無ければ追加 (`azurerm_log_analytics_solution`)
  3. automation を作り直す (`terraform apply -replace=azurerm_security_center_automation.<name>`)
  4. サンプルアラートを出して `SecurityAlert | count` を確認 (数分で届く)
- ポータルの継続エクスポート画面から保存した場合は SecurityCenterFree が追加されるとみられる
  (公式の権限要件に「ソリューションが無い場合は solutions/action が必要」とあることからの推測。未検証)。
  そのため「ポータルでは届くのに IaC だと届かない」という差が出うる
- **Terraform / REST API / Bicep で automation だけ作っても追加されない**ので、ここでは
  `azurerm_log_analytics_solution` で明示的に作っている (`main.tf`)
- ワークスペースに付いているか確認するには:

  ```bash
  az resource list --resource-type Microsoft.OperationsManagement/solutions \
    --query "[].{name:name, rg:resourceGroup}" -o table
  # 例: SecurityCenterFree(law-defender-export-xxxx)
  ```

- 必要な権限 (公式): ソリューションが既にあれば `Microsoft.OperationsManagement/solutions/read`、
  無い場合は追加のために `Microsoft.OperationsManagement/solutions/action` が要る
- ソリューションを追加すると、ワークスペースに `SecurityAlert` / `SecurityRecommendation` などの
  **テーブル定義 (スキーマ) がすぐできる**。追加前は `SecurityAlert | count` 自体が「テーブルが無い」エラーになる。
  ポータルでテーブルが見えていても、データが入っているとは限らない (`| count` で確認する)

### Security (Security and Audit) が必要になるのはどんな場合か

**継続エクスポートの宛先として使うだけなら SecurityCenterFree で十分**。
`Security` が必要 (または自動で追加される) のは、そのワークスペースを **サーバーのセキュリティデータの収集先** として使う場合。
以下は一般的な情報で、この環境では検証していない。

| 使い方 | 理由 |
|--------|------|
| Defender for Servers (特に Plan 2) のデータの収集先にする | Defender for Servers を有効にすると、エージェントの送信先ワークスペースに Defender for Cloud が `Security` ソリューションを自動で追加する |
| Windows のセキュリティイベント (`SecurityEvent`) を Defender for Cloud 経由で集める | `SecurityEvent` などの「サーバー向けセキュリティテーブル」は `Security` ソリューションが提供する |
| Defender for Servers Plan 2 の「1 台あたり 1 日 500 MB の無料取り込み」を使う | 特典の対象は `Security` ソリューションのあるワークスペースの、対象のセキュリティテーブル (SecurityEvent など) |
| 旧方式 (MMA ベース) の機能: ファイル整合性の監視 (`ConfigurationChange`)、セキュリティベースライン (`SecurityBaseline`) など | これらのテーブルも `Security` 側に含まれる |
| 旧方式のワークスペース単位の課金 (ワークスペースに接続したサーバーに課金) | 現在はサブスクリプション単位の課金 (`Microsoft.Security/pricings`) が標準。旧方式は新規には使わない |

- Microsoft Sentinel を使う場合は `SecurityInsights` という別のソリューションになる。
  Sentinel の Windows セキュリティイベントのコネクタでも `SecurityEvent` テーブルを使う
- 手で `Security` を追加すると、Defender for Servers の課金や旧方式の動作と結び付くことがある。
  エクスポートだけが目的なら追加しない

## Assessments を検証用に発生させる (カスタム評価)

Assessments はストリーミングでは **推奨事項の状態 (Healthy / Unhealthy) が変わったときだけ** 送られる。
既存の推奨事項は状態が変わらないと何も届かず、実際のリソースを作っても評価には数時間かかる。
そこで、**API でカスタム評価を作り、任意のリソースに対して状態を変える** と、すぐに状態変化を起こせる (無料)。

```bash
SUB=$(az account show --query id -o tsv)
ID=$(python3 -c "import uuid;print(uuid.uuid4())")         # 評価の ID (GUID)
TARGET=$(terraform output -raw log_analytics_workspace_id)  # 評価の対象にするリソース (何でもよい)

# 1. カスタム評価の定義 (assessmentMetadata) をサブスクリプションに作る
az rest --method put \
  --url "https://management.azure.com/subscriptions/$SUB/providers/Microsoft.Security/assessmentMetadata/$ID?api-version=2021-06-01" \
  --body '{"properties":{"displayName":"[TEST] continuous export check","description":"test","assessmentType":"CustomerManaged","severity":"Low"}}'

# 2. 対象リソースの評価結果を Unhealthy にする -> 状態変化としてエクスポートされる
az rest --method put \
  --url "https://management.azure.com$TARGET/providers/Microsoft.Security/assessments/$ID?api-version=2021-06-01" \
  --body '{"properties":{"resourceDetails":{"source":"Azure"},"status":{"code":"Unhealthy","cause":"Test","description":"export test"}}}'

# (任意) Healthy に変えればもう 1 件送られる
az rest --method put \
  --url "https://management.azure.com$TARGET/providers/Microsoft.Security/assessments/$ID?api-version=2021-06-01" \
  --body '{"properties":{"resourceDetails":{"source":"Azure"},"status":{"code":"Healthy"}}}'

# 確認
W=$(terraform output -raw log_analytics_workspace_customer_id)
az monitor log-analytics query -w $W --analytics-query \
  "SecurityRecommendation | where RecommendationDisplayName startswith '[TEST]' | project TimeGenerated, RecommendationDisplayName, RecommendationState, IsSnapshot" -o table
# ※ RecommendationName にも GUID ではなく表示名が入る

# 後片付け (評価結果 -> 定義の順に消す)
az rest --method delete --url "https://management.azure.com$TARGET/providers/Microsoft.Security/assessments/$ID?api-version=2021-06-01"
az rest --method delete --url "https://management.azure.com/subscriptions/$SUB/providers/Microsoft.Security/assessmentMetadata/$ID?api-version=2021-06-01"
```

- カスタム評価は Defender for Cloud の推奨事項一覧にも出る (`[TEST] ...`)。検証が終わったら消す
- 週 1 回の全件スナップショットも欲しい場合は、`source { event_source = "AssessmentsSnapshot" }` を追加する
  (ポータルの「エクスポートの頻度: スナップショット」に相当)。レコードは `IsSnapshot == true` で見分けられる

## ポイント / ハマりどころ

- **Alerts を全件取り込む = `source` に `rule_set` を書かない**。
  ポータルの既定は重要度でフィルタした rule_set が入るが、Terraform で `rule_set` を省略すると
  API 上も `ruleSets` 無しになり、全重要度 (High / Medium / Low / Informational) が対象になる
- **`action.type` は `Workspace`**。`loganalytics` は azurerm v5 ではバリデーションエラー
  (`EventHub` / `LogicApp` / `Workspace` のみ)
- **名前は `ExportToWorkspace` にする**。この名前でないとポータルの
  [環境設定] > [継続的なエクスポート] 画面に表示されない (別名でもエクスポート自体は動く)
- **Defender for Key Vault の `PerTransaction` サブプランは廃止済み**。新規に有効化すると
  `400 InvalidInputError ... this sub plan is deprecated` になるので `PerKeyVault` を使う。
  Key Vault が無いサブスクリプションなら課金 0、初回有効化から 30 日は無料試用
- Assessments は無料の Foundational CSPM で出るので、有料プランが必要なのは Alerts だけ
- テーブル (`SecurityAlert` / `SecurityRecommendation`) は事前作成不要。最初のレコードが届いた時点で自動作成される
- 継続エクスポートは**設定後に発生したイベントだけ**を送る。Assessments は状態変化時のほか、
  定期的にスナップショットも送られるので、作成直後はしばらく (数十分〜) 待つ必要がある
- 継続エクスポートのリソース (automation) は RG 配下に作られるが、scope はサブスクリプション全体

## 後片付け

```bash
terraform destroy   # Key Vault プランは Free に戻る
```
