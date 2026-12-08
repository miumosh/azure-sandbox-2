# 条件付きアクセス (CA) × Linux VM Entra ログイン — 想定挙動と準備メモ

親ディレクトリの検証 ([`../README.md`](../README.md)) で B2B ゲストが Linux VM に Entra ログインできることを確認したので、
続けて CA で制御できるかを検証しようとした。**CA ポリシーの作成で権限不足となり、検証は中止した** (2026-12-09)。

このドキュメントは

1. 中止までに分かった **事実** (CA を Graph / Terraform で作るのに必要な権限)
2. CA パターンごとの **想定挙動** (公式ドキュメント + 仕組みからの推定。**実機未確認**)
3. 再開する場合の手順

をまとめたもの。

---

## 1. 分かったこと (実機で確認済み)

| 項目 | 内容 |
| --- | --- |
| ライセンス | CA には Entra ID P1 以上が必要。検証テナントには `AAD_PREMIUM` (P1) あり |
| 対象アプリ | テナントに **`Microsoft Azure Linux Virtual Machine Sign-In`** (appId `ce6ff14a-7fdc-4685-bbe0-f6afdfcfa8e0`) の SP が存在。拡張を入れた VM へのログイン時にトークンが発行されるアプリ |
| az CLI では作れない | `az login` で得られる Graph 委任トークンの scope に **`Policy.ReadWrite.ConditionalAccess` が無い** → `az rest` でも Terraform azuread (`use_cli = true`) でも CA は作成不可。セキュリティの既定値群の参照 (`Policy.Read.All`) も 403 |
| 専用アプリで作る場合の必要権限 | `Policy.ReadWrite.ConditionalAccess` + `Policy.Read.All` に加え、**`Application.Read.All` が必須**。アプリ条件 (`includeApplications`) を含む CA を作ると Graph が `403 AccessDenied: Insufficient privileges to create or update policy. Application.Read.All scope is required to add/edit application condition.` を返す |
| Terraform data source | `data "azuread_service_principal"` で対象アプリを引くのにも `Application.Read.All` が要る (無いと SP 一覧で 403) |

---

## 2. CA パターン別の想定挙動 (未検証)

前提: 対象アプリ = `Microsoft Azure Linux Virtual Machine Sign-In`、VM 側は拡張 + RBAC 設定済みで、CA 無しなら Member / Guest ともログインできる状態。

### 2.1 仕組み — CA はどこで評価されるか

```
az ssh vm
  └─ MSAL でトークン要求: scope = https://pas.windows.net/CheckMyAccess/Linux/.default
       (SSH 公開鍵を渡し、Entra が署名した OpenSSH 証明書を受け取る)
       ★ ここで CA が評価される (対象アプリ = Azure Linux VM Sign-In)
  └─ 証明書で sshd に接続 → VM 上の aad_certhandler / PAM が RBAC (pas.windows.net) を確認
```

- CA が評価されるのは **証明書 (トークン) 発行時** だけ。VM 上の sshd / PAM は CA を見ない。
- `az ssh vm` は既定で毎回一時鍵を作って証明書を取り直すため、**新規ログインのたびに CA が評価される**と見込む。
- `az ssh cert` / `az ssh config` で書き出した証明書を使い回す場合は、**証明書の有効期限内 (概ね 1 時間程度) なら CA 有効化後も接続できる**可能性がある。

### 2.2 パターン A: B2B ゲストをブロック (今回実施予定だったもの)

設定: ユーザ = ゲストまたは外部ユーザ → `b2bCollaborationGuest` のみ / 外部テナント = すべて / 許可 = ブロック (`ca/main.tf`)

| ユーザ | 想定結果 |
| --- | --- |
| B2B ゲスト (`userType=Guest`) | `az ssh vm` がトークン取得段階で失敗。`AADSTS53003: Access has been blocked by Conditional Access policies` 相当のエラーで、SSH 接続自体が始まらない |
| Member | 影響なし (ログイン可) |
| ゲストの Azure ポータル / ARM 操作 | 影響なし (対象アプリを VM サインインに限定しているため) |
| ゲストの既存 SSH セッション | 切れない (CA はセッション中に再評価されない) |
| サインインログ | ゲストのサインインが、アプリ `Microsoft Azure Linux Virtual Machine Sign-In` / 結果 `失敗` / 条件付きアクセス `失敗` (ポリシー名付き) で記録される |

確認ポイント:
- ポリシー作成直後は反映に数分かかることがある。ゲストの MSAL キャッシュに有効なトークンが残っていると、それが使われる可能性あり → 確認前に `az account clear` → 再ログインが確実。
- いきなり `enabled` にせず、`enabledForReportingButNotEnforced` (レポート専用) でサインインログの「レポート専用」タブを見てから有効化するのが安全。

### 2.3 ゲスト種別の選び方の注意 (重要)

| guestOrExternalUserTypes | 対象 | 注意 |
| --- | --- | --- |
| `b2bCollaborationGuest` | 招待された外部ユーザ (`userType=Guest`) | 今回の対象 |
| `b2bCollaborationMember` | 外部 ID で認証するが `userType=Member` のユーザ | **個人 MSA でテナントを作った管理者 (UPN が `..._gmail.com#EXT#@...`) もここに該当しうる。** 含めると自分の VM ログインまで止まる |
| `internalGuest` | テナント内アカウントだが `userType=Guest` | 旧来のゲスト運用 |
| `b2bDirectConnectUser` / `otherExternalUser` / `serviceProvider` | Teams 共有チャネル等 / その他 / CSP 等 | VM ログインでは通常無関係 |

### 2.4 その他のパターン (参考)

| パターン | 想定挙動 |
| --- | --- |
| **ゲストに MFA 要求** | `az ssh vm` が claims challenge で失敗し、`az login --scope https://pas.windows.net/CheckMyAccess/Linux/.default` での再ログインを求められる (公式ドキュメントの手順)。**MSA ゲストはホームテナントの MFA を信頼できない** (クロステナントアクセスの受信信頼は Entra テナントのユーザのみ) → リソーステナント側で MFA 登録を求められる。別 Entra テナントのゲストは、受信信頼で「MFA を信頼」すればホーム側の MFA で通る想定 |
| **準拠デバイス / ハイブリッド参加を要求** | 公式ドキュメント上、デバイス条件は **Windows / macOS の Azure CLI でのみ有効**。Linux 上の Azure CLI / Cloud Shell からはブロック扱いになる想定 (デバイス情報を渡せない) |
| **場所 (IP) 条件** | トークン要求元 (= `az` を実行した端末) の IP で評価。Bastion 経由でも評価されるのはクライアント側 IP |
| **全ユーザをブロック** | Member も同様に失敗。**対象アプリを VM サインインに限定していればポータル / CLI 自体からは締め出されない**が、緊急用アカウントは除外しておく |
| **Bastion ポータル接続** | Bastion の「Microsoft Entra ID」認証も同じ対象アプリのトークンを使うため、同じ CA が効く想定 (未確認) |

### 2.5 ログイン可否の判定順 (まとめ)

```
1. CA (トークン発行時)      → ブロック / MFA / デバイス条件などで失敗するとここで終わる
2. RBAC (VM 上で確認)        → VM Administrator/User Login が無ければ Connection closed
                               (ロール剥奪の反映は実測 約 4.5〜5.5 分)
3. sudo                      → Administrator Login のみ NOPASSWD sudo
```

---

## 3. 再開する場合の手順

```bash
# 1. VM 側 (親ディレクトリ)
cd ..
sed -i 's/^enable_entra_login = false/enable_entra_login = true/' terraform.tfvars
terraform apply

# 2. CA 作成用の専用アプリ (Policy.ReadWrite.ConditionalAccess / Policy.Read.All / Application.Read.All に管理者同意)
cd ca
./bootstrap-sp.sh            # -> .env (gitignore 済み)
source .env
terraform init
terraform apply -var policy_state=enabledForReportingButNotEnforced   # まずレポート専用
terraform apply                                                        # 有効化

# 3. ログイン試験 (ゲストは AZURE_CONFIG_DIR を分けて az login 済みにしておく)
GUEST_AZ_DIR=<ゲスト用 az 設定ディレクトリ> ../login-test.sh

# 4. 片付け
terraform destroy
./cleanup-sp.sh
# アプリは 30 日間 deletedItems に残る。即時に消すなら:
#   az rest --method delete --url "https://graph.microsoft.com/v1.0/directory/deletedItems/<app object id>"
```

| ファイル | 内容 |
| --- | --- |
| `bootstrap-sp.sh` / `cleanup-sp.sh` | CA 作成用の専用アプリの作成 / 削除 |
| `main.tf` / `variables.tf` / `providers.tf` / `outputs.tf` | ゲストを Azure Linux VM Sign-In からブロックする CA (azuread プロバイダ) |

## 参考

- [Sign in to a Linux VM by using Microsoft Entra ID and OpenSSH — Enforce Conditional Access policies](https://learn.microsoft.com/en-us/entra/identity/devices/howto-vm-sign-in-azure-ad-linux)
- [Conditional Access: Users and groups (guest or external user types)](https://learn.microsoft.com/en-us/entra/identity/conditional-access/concept-conditional-access-users-groups)
- [Cross-tenant access settings — trust MFA from Microsoft Entra tenants](https://learn.microsoft.com/en-us/entra/external-id/cross-tenant-access-settings-b2b-collaboration)
- [Create a conditionalAccessPolicy (Microsoft Graph) — permissions](https://learn.microsoft.com/en-us/graph/api/conditionalaccessroot-post-policies)
