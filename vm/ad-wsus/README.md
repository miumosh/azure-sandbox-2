# AD + WSUS + Yum ミラー + RHEL メンバ 検証環境

Windows Server は **OS 標準の WSUS 役割 (WID)** から、RHEL は **Yum サーバ上の RHUI ミラー** から更新を受ける。
Yum サーバは RHUI の証明書がメジャーバージョンごとなので 2 台: **yum01 (RHEL 10.2, + WSUS 用 Squid)** と **yum02 (RHEL 8.8, 本番の Yum サーバと同じ版)**。
メンバサーバはインターネットに直接出られない。

| 経路 | 仕組み |
| --- | --- |
| Windows → 更新 | メンバ → wsus01 (GPO) → **yum01 の Squid (WSUS 専用プロキシ)** → Microsoft Update |
| RHEL 10 → 更新 | メンバ → **yum01 の httpd (ミラー)**。ミラーは yum01 が RHUI から `dnf reposync` で取得 (10.2 固定) |
| RHEL 8 → 更新 | メンバ → **yum02 の httpd (ミラー)**。ミラーは yum02 が RHUI から `dnf reposync` で取得 (8.8 固定) |

- インフラ (VNet / NSG / Public IP / VM / データディスク、任意で Bastion): Terraform
- OS 内の構成 (DC 昇格・ドメイン参加・WSUS・Squid・ミラー・dnf の参照先): `setup.sh` が `az vm run-command invoke` で流し込む
  (DC 昇格やドメイン参加で再起動を挟むので、VM 拡張ではなく順番を制御できる CLI で行う)

## 構成

```
                                      Internet
                                         ▲  (各 VM の Public IP から。手元の IP -> RDP/SSH のみ受信)
             ┌───────────────────────────┼───────────────────────────────────────────────┐
             │ vnet-ad-wsus 10.40.0.0/16 │                                               │
             │  snet-proxy 10.40.2.0/24  │ (インターネット可)                            │
             │   ┌───────────────────────┴──────────────┐ ┌──────────────────────────┐   │
             │   │ yum01 (RHEL 10.2, PAYG)  10.40.2.4   │ │ yum02 (RHEL 8.8, PAYG)   │   │
             │   │  Squid :3128 (WSUS 専用、許可リスト) │ │  10.40.2.5               │   │
             │   │  httpd :80  /mirror/<repoid>/ (10.2) │ │  httpd :80 /mirror/ (8.8)│   │
             │   │   データディスク 256GB               │ │   データディスク 128GB   │   │
             │   └──────▲────────────────▲──────────────┘ └────────────▲─────────────┘   │
             │  CONNECT │                │ HTTP (dnf)                  │ HTTP (dnf)      │
             │  snet-servers 10.40.1.0/24  (NSG: Internet 拒否、KMS 1688 のみ許可)      │
             │   ┌──────┴─────────┐  ┌───┴──────────────────────┐ ┌────┴─────────────┐   │
             │   │ wsus01 (2025)  │  │ rhel102 (RHEL 10.2) .1.21│ │ rhel88 (RHEL 8.8)│   │
             │   │ WSUS + WID     │  │  -> yum01                │ │  .1.20 -> yum02  │   │
             │   │ :8530  .1.5    │  └──────────────────────────┘ └──────────────────┘   │
             │   └──────▲─────────┘   RHEL メンバは RHUI リポジトリを無効化し             │
             │          │ GPO          local-mirror.repo で Yum サーバのミラーだけを見る │
             │   ┌──────┴─────────┐  win2201 (2022) .1.10                                 │
             │   │ dc01 (2025)    │   ドメイン参加、GPO で WSUS を参照                    │
             │   │ AD DS + DNS .1.4                                                       │
             │   └────────────────┘                                                      │
             │  全 VM に Public IP。NSG で自分の IP から 3389 / 22 のみ許可              │
             └───────────────────────────────────────────────────────────────────────────┘
```

| VM | OS / サイズ | 役割 |
| --- | --- | --- |
| `dc01` | Windows Server 2025 / B2s | AD DS フォレストルート + DNS (フォワーダー 168.63.129.16)。WSUS クライアント GPO を配布 |
| `wsus01` | Windows Server 2025 / B2ms | WSUS (WID)。上流は Microsoft Update、Squid 経由。コンテンツは データディスク `W:\WSUS` |
| `win2201` | Windows Server 2022 / B2s | AD メンバ。GPO で WSUS を参照 |
| `yum01` | RHEL 10.2 (PAYG) / B1ms | RHUI ミラー (reposync + httpd) と WSUS 用 Squid。全件取得を急ぐときだけ E2bds_v5 + Premium SSD に一時変更 (`cost.md`) |
| `yum02` | RHEL 8.8 (PAYG) / B1ms | RHUI ミラー (reposync + httpd) のみ。RHEL 8.8 固定 (本番の Yum サーバと同じ版) |
| `rhel102` | RHEL 10.2 (PAYG) / B1ms | dnf の参照先を yum01 のミラーに切り替え |
| `rhel88` | RHEL 8.8 (PAYG) / B1ms | dnf の参照先を yum02 のミラーに切り替え |

### Yum サーバ (yum01 / yum02): RHUI ミラー

Yum サーバとミラー対象は `terraform.tfvars` の `yum_servers` (sku / ミラーするリポジトリ / releasever / ディスク)、
各メンバがどの Yum サーバを見るかは `rhel_members.*.yum` で決める。`setup.sh` は `terraform output` から読む。

| | yum01 | yum02 |
| --- | --- | --- |
| OS | RHEL 10.2 (`10_2-gen2`) | RHEL 8.8 (`88-gen2`) |
| ミラー対象 | `rhel-10-baseos-rhui-rpms` / `rhel-10-appstream-rhui-rpms` | `rhel-8-for-x86_64-baseos-rhui-rpms` / `rhel-8-for-x86_64-appstream-rhui-rpms` |
| releasever | `10.2` | `8.8` |
| 公開 URL | `http://10.40.2.4/mirror/<repoid>/` | `http://10.40.2.5/mirror/<repoid>/` |
| データディスク | 256GB (手順書の全件取得用) | 128GB (簡易同期用) |
| その他 | WSUS 用 Squid を兼ねる | ミラーのみ |

#### yum01 (RHEL 10.2)

- データディスク (LUN0, 256GB, Standard SSD) を `/var/www/html/mirror` にマウントし、httpd で `http://10.40.2.4/mirror/<repoid>/` として公開
- **現在の公開内容は手順書 `update-commands/yum.md` で取得・検証・公開したもの** (RHEL **10.2** 固定、旧版を含む全件。BaseOS 54GB / AppStream 64GB)
  - 手順書用の非公開作業領域 `/var/www/html/mirror/.work/{stage,old,failed}` (httpd で 403)。公開領域と同じファイルシステム上に置き、`mv` で入れ替える
  - 手順書とレビュー指摘への修正点・実機の実行結果は `update-commands/fix.md`。パッチ適用 (メンバ側) の手順書は `update-commands/rhel.md`
- 簡易同期 (`./setup.sh mirror` / `mirrorsync`): `dnf reposync --releasever=10.2 --newest-only --download-metadata --delete` (各パッケージの最新版のみ)
  - 対象: `rhel-10-baseos-rhui-rpms` / `rhel-10-appstream-rhui-rpms` (`MIRROR_REPOS` で変更可)、releasever は `MIRROR_RELEASEVER` (既定 `10.2`)
  - **releasever はマイナー版まで指定する**。`10` だと RHUI は最新マイナー版 (検証時 10.3) を返し、10.2 のメンバに 10.3 のパッケージが混ざる
  - 手順書で公開した後 (`.work/old` に世代がある) は、旧版を消さないよう簡易同期を拒否する (`MIRROR_SYNC_FORCE=1` で強行)
  - `--newest-only` でも上流のメタデータには旧版が載るため、メタデータ上の件数・サイズとミラーの実体が一致しない (ダウングレード等で 404 になる)
  - **定期同期 (timer / cron) は設定しない**。裏で `systemd-run --unit=mirror-sync` として動く
- yum01 自身の PAYG の RHUI 証明書で取得する。**RHUI の証明書とリポジトリはメジャーバージョンごと** なので、
  yum01 はミラー対象と同じ RHEL 10 にしている。RHEL 8 は yum02 が担う

#### yum02 (RHEL 8.8)

- Marketplace の `88-gen2` は **EUS** のイメージ (`rhui-azure-rhel8-eus`、`/etc/dnf/vars/releasever = 8.8`)。
  8.8 EUS は終了しており、RHUI は EUS 8.8 のリポジトリに **404** を返す (rhel88 で確認済みの事象と同じ)
- そこで `./setup.sh mirror` (`scripts/yum-mirror.sh`) が RHUI クライアントを **非 EUS (`rhui-azure-rhel8`) に切り替える**
  (Microsoft の手順どおり `rhui-microsoft-azure-rhel8.config` から入れる)。`/etc/dnf/vars/releasever = 8.8` は残す
- 非 EUS の RHUI に `releasever=8.8` を渡すと `.../content/dist/rhel8/rhui/8.8/...` という **8.8 で凍結されたリポジトリ** になる。
  中身は 8.8 GA から 8.9 GA までに出た更新 (kernel は `4.18.0-477.27.1.el8_8` まで、`redhat-release` は 8.8 まで) で、8.9 / 8.10 は混ざらない
  - `releasever=8` だと 8.10 の最新 (kernel `4.18.0-553.x.el8_10`、`redhat-release-8.10`) になる
  - 8.8 の EUS 期間中に出た更新 (8.9 GA 以降の `el8_8` の z-stream) は EUS リポジトリにしか無いので、このミラーには入らない
- yum02 自身も releasever 8.8 のままなので、httpd などは 8.8 のパッケージ (`el8_8`) で入り、OS は 8.8 のまま
- 簡易同期 (`./setup.sh mirror yum02`) は yum01 と同じ `dnf reposync --newest-only --download-metadata --delete`

#### メンバ側

- `scripts/rhel-client.sh`: イメージ既定の `rh-cloud*.repo` を `enabled=0` にし、
  `/etc/yum.repos.d/local-mirror.repo` (gpgcheck=1, Red Hat の鍵) で `rhel_members.*.yum` の Yum サーバを参照する。メンバは RHUI に一切アクセスしない

### Squid (yum01, WSUS 専用)

- 許可リスト方式。宛先は WSUS のファイアウォール要件にある Microsoft Update のドメインのみ、送信元は VNet のみ
- `cache deny all` (中継のみ)。履歴は `/var/log/squid/access.log` (`./setup.sh squidlog`)

### WSUS

- `Install-WindowsFeature UpdateServices-WidDB, UpdateServices-Services` (OS 標準機能、SQL Server なし)
- 同期元は Microsoft Update、プロキシは `yum01:3128`、言語は英語と日本語のみ
- 製品: `Microsoft Server operating system-21H2` (2022) / `Microsoft Server Operating System-24H2` (2025)。
  分類: Critical Updates / Security Updates / Update Rollups / Updates
- 自動同期と自動承認は **設定しない**。承認はクライアントが「必要」と報告した更新だけを `./setup.sh approve` で行う
- GPO `WSUS Client Settings` (ドメインルートにリンク): `WUServer=http://wsus01.<domain>:8530`、`UseWUServer=1`、
  `AUOptions=3` (自動ダウンロード、インストールは通知)、更新ソース (`SetPolicyDrivenUpdateSourceFor*`) を WSUS に固定
- Azure 側の自動パッチは使わない (`patch_mode = "Manual"`)

### ネットワーク

- 検証用なので **全 VM に Public IP (Standard / 静的)** を付け、手元から直接 RDP / SSH する。
  受信は NSG で `allowed_source_cidr` (自分のグローバル IP) からの 3389 / 22 だけ許可
- `snet-servers` は NSG で `Internet` 宛てを拒否 (`restrict_server_egress = true`)。
  Windows のライセンス認証 (KMS: `azkms.core.windows.net` 等) の TCP 1688 だけ許可
- `snet-proxy` (yum01 / yum02) は 3128 (Squid) / 80 (ミラー) を VNet 内からのみ受ける
- 既定の送信アクセス (default outbound access) は無効。外向き通信は各 VM の Public IP から出る
- Run Command / VM エージェントは 168.63.129.16 (WireServer) 経由なので NSG の影響を受けない
- Bastion は既定で作らない (`enable_bastion = true` で追加可)

## 検証結果 (2026-12-09)

| 項目 | 結果 |
| --- | --- |
| AD | `corp.sandbox.test` フォレスト作成、wsus01 / win2201 のドメイン参加 OK |
| WSUS 同期 | Squid 経由で Microsoft Update と同期成功 (更新 168 件)。dc01 / wsus01 / win2201 がクライアント登録 |
| WSUS 配信 | 必要と報告された Security 更新 5 件を承認 → WSUS がコンテンツ 13,236MB を取得 → win2201 に 2022 の累積更新 (KB5133464) と .NET 累積更新 (KB5139776) をインストール成功 |
| 直接インターネット | dc01 / wsus01 / win2201 / rhel102 から遮断されていることを確認 |
| RHUI ミラー (簡易同期) | 最新版のみで BaseOS 1.9GB (970 rpm) + AppStream 8.1GB (4,754 rpm)、初回同期 約 5 分 |
| RHUI ミラー (手順書 `yum.md`) | RHEL 10.2 固定・全件で BaseOS 54GB (7,511 rpm) + AppStream 64GB (14,618 rpm)。全 RPM の署名 OK、公開切替・HTTP 確認まで完了。B1ms では約 22MB/s (ディスク帯域律速) だったため、取得中だけ E2bds_v5 + Premium SSD + 並行取得にして約 71MB/s、約 35 分。取得後に B1ms + Standard SSD へ戻した |
| パッチ適用 (手順書 `rhel.md`) | rhel102 (作り直した 10.2) に `upgrade --security` で 40 件適用、10.3 のパッケージ混入 0 件、`systemctl reboot` 後に新カーネル (211.74.1.el10_2) で起動。詳細は `update-commands/fix.md` |
| RHEL 10.2 (rhel102) | ミラーのみで `dnf check-update` 326 件。`dnf install httpd-tools` で依存を含めて yum01 の httpd から取得 (httpd access_log で確認) |
| RHEL 8.8 (rhel88) 当初 | イメージは EUS (`/etc/dnf/vars/releasever = 8.8`、`rhui-azure-rhel8-eus`)。RHUI が EUS 8.8 のリポジトリ URL に **HTTP 404** を返し `dnf makecache` が失敗 (8.8 EUS は 2025-05 に終了)。このため停止していた |
| **yum02 (RHEL 8.8) 追加 (2026-12-10)** | RHUI クライアントを非 EUS (`rhui-azure-rhel8`) に切り替え、`releasever=8.8` で取得成功。簡易同期 (最新版のみ) で BaseOS 1.6GB (1,818 rpm) + AppStream 12GB (7,973 rpm)、約 6 分 (B1ms)。yum02 自身は 8.8 のまま (httpd も `el8_8`) |
| **RHEL 8.8 (rhel88) → yum02** | `local-mirror.repo` で yum02 だけを参照し `dnf makecache` / `check-update` 成功、パッケージ取得も yum02 の httpd から (access_log で 200 を確認)。直接インターネットは遮断。8.9 / 8.10 のパッケージ混入 0 件。**`check-update` は 0 件**: イメージ (`88-gen2` の `8.8.2024040517`) に 2024-04 までの EUS の更新 (kernel `477.51.1.el8_8`) が適用済みで、非 EUS の 8.8 リポジトリ (8.9 GA で凍結、kernel `477.27.1.el8_8` まで) より新しいため。8.8 EUS は終了しており、8.8 向けにこれより新しい更新はない |

## 使い方

```bash
cp terraform.tfvars.sample terraform.tfvars   # subscription_id / allowed_source_cidr を記入
terraform init && terraform apply
./setup.sh all                                # 引数なしで各ステップの説明を表示
```

詳しい手順とログイン方法は `RUNBOOK.local.md` にまとめている (環境固有の情報を含むため git 対象外)。

## ファイル

| ファイル | 内容 |
| --- | --- |
| `main.tf` | RG / VNet / サブネット / NSG / Bastion (任意) |
| `vms.tf` | Windows 3 台 + RHEL (メンバ + yum01 / yum02)、各 VM の Public IP、WSUS / ミラー用データディスク、管理者パスワード生成 |
| `cost.md` | 概算コスト (1 時間 / 1 日 / 1 か月) |
| `update-commands/yum.md` / `rhel.md` / `fix.md` | Yum 取得 (ミラー公開) 手順書 / RHEL パッチ適用手順書 / 元手順からの修正点と実機結果 |
| `update-commands/versions.md` | マイナー版の固定・EUS・証明書の仕組み、10.3 混在の経緯、本番 (GCE) での注意点 |
| `variables.tf` / `outputs.tf` / `providers.tf` | 変数・出力・プロバイダ |
| `setup.sh` | Run Command で OS 構成を流し込むオーケストレーション |
| `scripts/yum-proxy.sh` | Squid (WSUS 専用、許可リスト、キャッシュなし) |
| `scripts/yum-mirror.sh` / `mirror-status.sh` | ミラー構築 (ディスク・httpd・reposync 起動) / 同期状況 |
| `scripts/rhel-client.sh` / `rhel-check.sh` | dnf の参照先をミラーに切り替え / 確認 |
| `scripts/dc-promote.ps1` / `dc-check.ps1` / `dc-post.ps1` | DC 昇格 / 起動確認 / DNS フォワーダー + GPO |
| `scripts/win-join.ps1` / `win-check-domain.ps1` | ドメイン参加 / 確認 |
| `scripts/wsus-install.ps1` / `wsus-sync.ps1` / `wsus-status.ps1` / `wsus-approve.ps1` | WSUS 導入 / 製品・分類 + 同期 / 状況 / 承認 |
| `scripts/win-wu-check.ps1` / `win-install-updates.ps1` | クライアント側の検索 / インストール |

## 注意点

- japaneast の地域 vCPU クォータ (既定 10) に収めるため、RHEL は 1 vCPU (B1ms) にしている。Windows 3 台 × 2 + RHEL 4 台 × 1 = **10 / 10** (停止中の VM も数える)。
  yum01 を一時的に E2bds_v5 にするにはクォータの引き上げ申請が必要 (または他の VM を一時的に削除)
- DC 昇格は AD DS 機能のインストール後に再起動が必要になることがある。`setup.sh dc` が再起動を挟んで自動で再試行する
- WSUS は役割インストール直後から `ContentDir` に既定値が入る。postinstall 済みかは IIS の `WSUS Administration` サイトの有無で判定している
- WSUS は Microsoft が非推奨 (新機能の追加なし) を発表済み。Windows Server 2025 には引き続き含まれている
- 承認した更新のコンテンツは大きい (Security 5 件で 約 13GB)。WSUS のデータディスクは 128GB
- 管理者パスワード (DSRM も同じ) は Terraform state と Run Command のパラメータに平文で入る。検証用途に限る
- Run Command (v1) は 1 回 90 分まで、出力は末尾 4KB まで。WSUS の本同期・ミラー同期は待たずに戻り、状況確認で待つ
- RHEL メンバは AD に参加させていない (WSUS / Yum の検証には不要)。参加させる場合は `realmd sssd adcli` をミラーから入れ、
  VNet か NIC の DNS を dc01 に向ける
- 概算コストは [cost.md](cost.md)
