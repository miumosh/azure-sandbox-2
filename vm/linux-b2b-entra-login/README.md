# Linux VM の Entra ID ログイン: 後付け / 戻し + B2B ゲストのログイン可否 (実機検証)

前回調査 [`../bastion_to_vm_entra_user/research.md`](../bastion_to_vm_entra_user/research.md) §6 / §9 で
「要実機検証」とした **B2B ゲストによる Linux VM への Entra ID ログイン** と、
**既存 VM への後付け・取り外し** を Terraform / Azure CLI で確認した。

検証日: 2026-12-08 / Ubuntu 24.04 LTS (Standard_B2s) / AADSSHLoginForLinux 1.0.3600.2 (aadsshlogin 1.0.036000002)

## 結論

| 問い | 結果 |
| --- | --- |
| 作成済み VM に後から Entra ログインを付けられるか | **できる。** system-assigned MI + 拡張 + RBAC を追加するだけ。VM は in-place 更新で **再作成・再起動なし**。所要 約 70〜80 秒 (Terraform / CLI とも) |
| 外して元に戻せるか | **戻せる。** 拡張削除で `aadsshlogin` パッケージがアンインストールされ、sshd_config / nsswitch / PAM / sudoers はベースラインに戻る。ローカル管理者 (鍵ログイン) は影響なし。ただし **`/etc/aadpasswd` と Entra ユーザのホームディレクトリは残る** (後述) |
| B2B ゲストで Linux VM に Entra ログインできるか | **できた。** MSA (outlook.jp) の B2B ゲスト (`userType=Guest`, `#EXT#` UPN) で `az ssh vm` ログイン成功。sudo 可否も RBAC ロール通り。ロール剥奪で拒否されることも確認 |
| 公式ドキュメントの記載 | Linux 版 (2026-12-08 更新) は guest / B2B / external への言及が **依然なし**。Windows 版は "Guest accounts (B2B users) cannot be used for authentication." と明記 |

> 動作は確認できたが「公式に記載のない挙動」である点は変わらない。本番採用するならサポートに正式確認を取ること。

## 構成

```
[手元 (WSL)] -- az ssh vm (Entra 発行の OpenSSH 証明書) --> PIP:22 (NSG で自分の IP のみ許可)
                                                              │
                                                     [Ubuntu 24.04 VM]
                                                       enable_entra_login = true のときだけ:
                                                        - system-assigned MI
                                                        - 拡張 AADSSHLoginForLinux
                                                        - VM スコープ: VM Administrator Login / VM User Login
                                                        - RG スコープ: Reader (az ssh vm が IP を引くため)
```

Bastion はコスト節約のため使っていない (Bastion 経由の場合の要件は前回調査を参照)。

| ファイル | 内容 |
| --- | --- |
| `main.tf` | RG / VNet / NSG / PIP / VM、`enable_entra_login` で MI・拡張・RBAC を ON/OFF |
| `providers.tf` / `variables.tf` / `outputs.tf` | プロバイダ・変数・出力 |
| `cli-enable.sh` / `cli-disable.sh` | CLI での後付け / 戻し |
| `snapshot.sh` | ローカル管理者で入り、OS 側の Entra 関連状態を `out/<label>.txt` に採取 |
| `login-test.sh` | Member / ゲスト (`AZURE_CONFIG_DIR` を分けた az ログイン) で `az ssh vm` を試す |
| `ca/` | 条件付きアクセス検証 (中止)。想定挙動のまとめと CA の Terraform |

## 使い方

```bash
ssh-keygen -t ed25519 -N "" -f ./id_vm        # ローカル管理者 azureuser 用 (gitignore 済み)
cp terraform.tfvars.sample terraform.tfvars   # subscription_id / 自分の IP / オブジェクト ID
terraform init && terraform apply             # enable_entra_login = false: 素の VM
./snapshot.sh 0-baseline

# --- Terraform で後付け / 戻し ---
#   terraform.tfvars の enable_entra_login = true にして apply -> false にして apply

# --- CLI で後付け / 戻し ---
ADMIN_OIDS="<member-oid>" USER_OIDS="<guest-oid>" ./cli-enable.sh
./cli-disable.sh

# --- ゲストとしてログイン (既存の az ログインを汚さないよう設定ディレクトリを分ける) ---
export AZURE_CONFIG_DIR=$PWD/out/az-guest
az login --tenant <resource-tenant-id> --use-device-code   # ゲストアカウントでサインイン
az ssh vm -g rg-linux-b2b-entra -n vm-linux-b2b-entra

terraform destroy
```

## 検証ユーザ

| ユーザ | userType | ID 発行元 | UPN | 付与ロール |
| --- | --- | --- | --- | --- |
| member@gmail.com | **Member** | MicrosoftAccount | `member_gmail.com#EXT#@<tenant>.onmicrosoft.com` | VM Administrator Login |
| guest@outlook.jp | **Guest** (Accepted) | MicrosoftAccount | `guest_outlook.jp#EXT#@<tenant>.onmicrosoft.com` | VM User Login |

## 検証結果の詳細

### 1. 後付け (Terraform: `enable_entra_login` false -> true)

`azurerm_linux_virtual_machine` は `identity` ブロック追加の **in-place 更新** (12 秒)、拡張作成 52 秒。
OS 側の変化 (`out/0-baseline.txt` → `out/1-enabled-tf.txt`):

| 項目 | 変化 |
| --- | --- |
| パッケージ | `aadsshlogin` 追加 |
| `/etc/nsswitch.conf` | `passwd` / `group` に `aad` 追加 |
| `/etc/ssh/sshd_config` | 末尾に `Match User *@*,????????-????-????-????-????????????` + `AuthorizedKeysCommand /usr/sbin/aad_certhandler %u %k` を追記 (`@` を含むユーザ名 or GUID のみ対象 → ローカルユーザには影響しない) |
| PAM | `/etc/pam.d/common-auth`, `common-account` に aad モジュール |
| sudoers | `/etc/sudoers.d/aad_admins` (`%aad_admins ALL=(ALL) NOPASSWD:ALL`) |
| `/etc/aadpasswd` | 空ファイルで作成。**ログインしたユーザが追記される** |

有効化前の Entra ログインは `Permission denied (publickey)`。

### 2. ログイン結果

| | Member (MSA) | **B2B Guest (MSA)** |
| --- | --- | --- |
| `az ssh vm` | 成功 | **成功** |
| `whoami` | `member@gmail.com` | `guest@outlook.jp` |
| `$HOME` | `/home/member` | `/home/guest` |
| uid | 10968080 | 10249177 |
| グループ | 自 + `admin` + `aad_admins` | 自のみ |
| `sudo -n true` | OK (NOPASSWD) | `a password is required` で拒否 |

- **Linux ユーザ名は `#EXT#` UPN ではなくサインイン名 (メールアドレス)**。前回懸念した `#` を含むユーザ名 / ホームパスの問題は発生しない。ホームは `@` より前の部分。
- `/etc/aadpasswd` には `<サインイン名>:<オブジェクト ID>:<uid>:<gid>:<表示名>:<home>:<shell>` 形式で **Member も Guest も** 記録された (Q&A の「外部/ゲストは /etc/aadpasswd に登録される」という説明と整合)。

### 3. ゲストのロール剥奪 (負例)

`az role assignment delete` でゲストの `Virtual Machine User Login` を削除 (14:32:33) → 14:36:59 まではログイン可、
**14:38:02 に `Connection closed by ... port 22` で拒否**。反映まで **約 4.5〜5.5 分** の遅延がある (RG の Reader は残したまま)。

### 4. 戻し (Terraform: true -> false / CLI: `cli-disable.sh`)

Terraform: ロール削除 → 拡張削除 (31 秒) → VM の `identity` 削除 (in-place 14 秒)。CLI も同等 (約 80 秒)。どちらも結果は同一。

| 項目 | 戻し後 |
| --- | --- |
| VM の identity / 拡張 | `null` / なし。MI のサービスプリンシパルは Entra の deletedItems へ |
| パッケージ / nsswitch / sshd_config / PAM / sudoers | **ベースラインと一致** (`sshd -t` OK) |
| Entra ログイン | Member / Guest とも `Permission denied (publickey)` |
| ローカル管理者 azureuser | 鍵ログイン・sudo とも正常 |
| **`/etc/aadpasswd`** | **残る** (過去にログインしたユーザ名・オブジェクト ID・表示名入り) |
| **`/home/member`, `/home/guest`** | **残る**。所有者はユーザ解決できず数値 UID 表示 (孤立) |
| IMDS | 削除直後は MI のキャッシュ済みトークンを返し続けた (新規発行はされない想定) |

完全に元に戻したい場合は、ローカル管理者で手動削除する:

```bash
sudo rm -f /etc/aadpasswd
sudo rm -rf /home/member /home/guest   # 必要ならバックアップ後
```

### 5. 再有効化

戻した後に再度 `cli-enable.sh` → **同じ uid (10968080 / 10249177) で解決され、残っていたホームディレクトリをそのまま再利用**。
uid はオブジェクト ID から決定的に導出されているとみられる。RBAC 付与直後 (数秒後) でもログインできた。

## 注意点 / 未検証

- 検証したゲストは **MSA (個人 Microsoft アカウント) の B2B ゲスト** のみ。**別の Entra テナント所属ユーザのゲスト** は未検証 (ホームテナントの MFA 信頼 / クロステナントアクセス設定の影響も含む)。
- Member の比較対象も MSA 由来ユーザ。純粋なテナントネイティブユーザ (`user@<tenant>.onmicrosoft.com`) での `whoami` 形式は未採取。
- 条件付きアクセス (対象アプリ `Azure Linux VM Sign-In`) をゲストに適用した場合の挙動は未検証。
- Bastion 経由 (ポータル / `az network bastion ssh --auth-type AAD`) でのゲストログインは未検証 (直接 SSH のみ)。
- 条件付きアクセスのパターンは検証を中止した (CA 作成用アプリの権限不足)。想定挙動と再開手順は [`ca/README.md`](ca/README.md)。
- Terraform で `identity` ブロックを外すと MI は削除されるが、**MI に付けていた他のロール割り当てがあれば孤立する**ので注意。

## 後片付け (2026-12-09)

`terraform destroy` で全リソース削除済み (RG / ロール割り当て残りなし)。CA 作成用アプリも削除し deletedItems からも完全削除済み。

## 参考

- [Sign in to a Linux virtual machine in Azure by using Microsoft Entra ID and OpenSSH](https://learn.microsoft.com/en-us/entra/identity/devices/howto-vm-sign-in-azure-ad-linux)
- [Sign in to a Windows virtual machine in Azure by using Microsoft Entra ID](https://learn.microsoft.com/en-us/entra/identity/devices/howto-vm-sign-in-azure-ad-windows) — ゲスト非サポートの明記あり
- [Q&A: Login to VM via bastion with an entra external account](https://learn.microsoft.com/en-us/answers/questions/5496690/login-to-vm-via-bastion-with-an-entra-external-acc)
