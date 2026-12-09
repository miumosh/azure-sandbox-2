# RHEL のマイナー版固定と EUS（Azure RHUI）

RHEL のメンバサーバを特定のマイナー版（例：10.2）に固定したまま更新するときに知っておくべきことをまとめる。対象は次の3点。

- 取得元（RHUI）がどのマイナー版の内容を返すか
- EUS とは何か、証明書で何が制限されているか
- 検証中に 10.2 のサーバへ 10.3 のパッケージが混ざった件

確認日は 2026-12-09。確認環境は Azure japaneast の PAYG の RHEL 10.2（yum01）。

## 1. 用語

| 用語 | 意味 |
|---|---|
| メジャー版 | RHEL 8、9、10。RHUI の証明書とリポジトリはメジャー版ごとに分かれる |
| マイナー版 | 10.0、10.1、10.2、10.3 …。およそ半年ごとに新しい版が出る |
| z-stream（バッチ更新） | あるマイナー版向けのセキュリティ修正やバグ修正。パッケージの release に `el10_2` のように版が付く |
| 通常の（EUS でない）repo | 常に**最新のマイナー版**の流れ。10.3 が出ると、10.2 向けの z-stream は止まり、以後は 10.3 向けの修正だけが届く |
| EUS（Extended Update Support） | 特定のマイナー版に対し、次のマイナー版が出た後も z-stream の提供を続ける延長サポート。対象のマイナー版と期間は Red Hat が決める（RHEL 8 では偶数のマイナー版 8.2〜8.8 が対象。期間などの詳細は Red Hat の Life Cycle ページで確認すること） |

## 2. releasever と、RHUI が返す内容

RHUI の repo の URL には `$releasever` が入っており、この値で返す内容が決まる。

```text
https://rhui4-1.microsoft.com/pulp/repos/content/dist/rhel10/rhui/$releasever/x86_64/baseos/os    ← 通常
https://rhui4-1.microsoft.com/pulp/repos/content/eus/rhel10/rhui/$releasever/x86_64/baseos/os     ← EUS
```

実機での確認結果（BaseOS。AppStream も同じ傾向）：

| 指定 | 返る内容 | 最新の kernel-core | el10_3 の件数 | 10.2 向けの修正 |
|---|---|---|---:|---|
| `releasever=10`（メジャー版だけ） | 最新のマイナー版（10.3）まで全部 | 6.12.0-264.24.1.**el10_3** | 791 | 10.3 が出た後は届かない（10.3 向けに切り替わる） |
| `releasever=10.2` | 10.2 時点で止まった内容 | 6.12.0-211.74.1.**el10_2** | 0 | **一番新しいビルドが 2026-11-04 で止まっている**（10.3 が出た時点で終了） |
| EUS の `10.2` | 10.2 の z-stream が続く | ― | ― | EUS の期間中は続く。ただし Azure の RHEL 10 では現在提供されていない（4章） |

- `releasever=10.2` を指定すれば 10.3 が混ざらないので、**今回の回避策**として使える。ただし、10.3 が出た後の 10.2 向けの修正は届かない。
- 修正を受け続けたいなら、取れる道は次の2つ。
  - EUS を使う（4章）。
  - 定期的に次のマイナー版へ上げる（パッチ適用手順の「例外適用」）。

## 3. 10.2 のサーバに 10.3 のパッケージが混ざった件

### 何が起きたか

1. yum01 のミラーを `RELEASEVER='10'`（メジャー版だけ）で取得した。
   - Yum取得手順の 2-3 の変数と、`setup.sh` の簡易同期の両方がこの値だった。
2. rhel102（10.2）でパッチ適用手順の 2-9 `upgrade --security` を実行すると、候補の 128 件のほぼ全てが `el10_3` だった。
3. 適用後の状態：
   - `/etc/redhat-release` と `redhat-release` パッケージは **10.2 のまま**だった。redhat-release を更新するセキュリティアドバイザリはないため。
   - カーネル（6.12.0-264.24.1.el10_3）や glibc など、中身は 10.3 のものになっていた。
   - **見た目は 10.2、中身は 10.3 という混在状態**だった。

### 原因

- RHUI は、`$releasever` がメジャー版だけ（`10`）だと最新のマイナー版の内容を返す（2章）。Azure の RHEL 10.2 イメージは `/etc/dnf/vars/releasever` を設定しておらず、既定の `10` になる。
- メンバサーバ側の `--releasever=10.2` は効かない。ミラーを参照する repo の定義（`local-mirror.repo`）の baseurl に `$releasever` が入っていないため。**マイナー版はミラーを取得する側（yum サーバ）でしか固定できない。**

### 気付き方

`cat /etc/redhat-release` では気付けない。次のコマンドで確認する。

```bash
# 次のマイナー版のパッケージが入っていないか（10.2 固定なら 0 件であること）
rpm -qa --qf '%{NAME}-%{VERSION}-%{RELEASE}\n' | grep -c 'el10_3'
# 更新候補に次のマイナー版が含まれていないか（パッチ適用手順の 2-9 の出力で確認）
sudo dnf ... --assumeno upgrade --security | grep -c 'el10_3'
```

ミラーを取得する前の 2-4 でも確認できる。`Repo-baseurl` が `.../rhui/10.2/...`（マイナー版付き）になっていること。

### 対処（実施済み）

| 対象 | 対処 |
|---|---|
| Yum取得手順（`yum.md`）の 2-3 | `RELEASEVER` はマイナー版まで指定するよう、コメントで明記した（`fix.md` の Y-5） |
| 簡易同期（`scripts/yum-mirror.sh`、`setup.sh`） | `--releasever` を `MIRROR_RELEASEVER`（既定 `10.2`）で固定した |
| ミラー | `RELEASEVER='10.2'` で取り直して公開した。el10_3 は 0 件 |
| rhel102 | 混在した VM を作り直し、10.2 のまま適用できることを確認した（40 件、el10_3 は 0 件） |

混在した VM を元に戻す方法：`dnf downgrade` で 10.2 版へ戻すのは、依存関係やカーネルの都合で難しい。混在が起きた場合の戻し方は、次の2つが現実的。

- **作り直すかバックアップから戻す**（検証環境では作り直した）。
- **10.3 へ正式に上げる**（例外適用として `REL=10.3` と 10.3 の repo で `upgrade` する）。

## 4. EUS の repo と証明書

### 証明書が何を制限しているか

**制限しているのは「どの URL のパスにアクセスできるか」**。マイナー版そのものを制限しているわけではない。

RHUI はクライアント証明書で利用者を認証する。証明書には、アクセスを許可するコンテンツのパスが埋め込まれている（Red Hat の拡張 OID）。yum01 の証明書（PAYG イメージに標準で入っているもの）の確認結果：

| 項目 | 内容 |
|---|---|
| 証明書 | `/etc/pki/rhui/product/content-base.crt`（`rhui-azure-rhel10` パッケージに含まれる） |
| Subject | `CN=Redhat Update Infrastructure (rhel10-base-20261001)` |
| 有効期限 | 2028-09-30 |
| 許可されたパス | `/content/dist/rhel10/rhui/$releasever/x86_64/{baseos,appstream,codeready-builder,...}/...` |
| 許可されていないパス | `/content/eus/rhel10/...` |

- `$releasever` の部分には何を入れてもよい。そのため `10` でも `10.2` でも取得できる（どちらも 200）。
- EUS のパス（`/content/eus/rhel10/rhui/10.2/...`）は証明書の許可範囲外なので **403** になる。

### EUS を使うには（Azure の PAYG）

Azure の PAYG の RHEL では、**EUS 用の RHUI パッケージ（`rhui-azure-rhelN-eus`）に入れ替える**と EUS を使える。RHEL 9 の EUS パッケージ（`rhui-azure-rhel9-eus`）の中身は次のとおり（ダウンロードして確認、インストールはしていない）。

| ファイル | 役割 |
|---|---|
| `/etc/pki/rhui/product/content-eus.crt`、`/etc/pki/rhui/private/key-eus.pem` | EUS 用の証明書（`CN=... (rhel9-eus-20261001)`）。許可されたパスは `/content/eus/rhel9/rhui/$releasever/...` |
| `/etc/yum.repos.d/rh-cloud-eus.repo` | EUS の repo 定義。repo ID は `rhel-9-baseos-eus-rhui-rpms`、`rhel-9-appstream-eus-rhui-rpms` など |
| `/usr/bin/rhui-set-release` | releasever の固定値を設定するツール |

Azure が配布している、EUS へ切り替えるための設定ファイルの有無（2026-12-09 時点）：

| メジャー版 | `rhui-microsoft-azure-rhelN-eus.config` | EUS RHUI |
|---|---|---|
| RHEL 8 | あり（200） | 利用できる |
| RHEL 9 | あり（200） | 利用できる |
| RHEL 10 | **なし（404）** | **今は利用できない**。`rhui-microsoft-azure-rhel10` の repo にも `rhui-azure-rhel10` しかない |

### 手順：RHEL 8 / 9 の yum サーバを EUS に切り替える

yum サーバ（ミラーを取得する側）で実施する。メンバサーバは RHUI に接続しないので、切り替えは不要。RHEL 9.4 の例：

```bash
# 1. 現在の（EUS でない）RHUI パッケージを外す
sudo dnf --disablerepo='*' remove 'rhui-azure-rhel9'

# 2. EUS の RHUI パッケージを入れる（証明書と EUS の repo 定義が入る）
curl -fsSO https://rhelimage.blob.core.windows.net/repositories/rhui-microsoft-azure-rhel9-eus.config
sudo dnf --config=rhui-microsoft-azure-rhel9-eus.config install rhui-azure-rhel9-eus

# 3. releasever を固定する（yum サーバ自身の dnf がこの値を既定値として使う）
sudo sh -c 'echo 9.4 > /etc/dnf/vars/releasever'

# 4. 確認：EUS の repo が見え、baseurl が /content/eus/rhel9/rhui/9.4/ になっていること
sudo dnf repolist
sudo dnf --repoid=rhel-9-baseos-eus-rhui-rpms --refresh repoinfo | grep -E 'Repo-(id|baseurl|size)'
```

EUS をやめる場合：`rhui-azure-rhel9-eus` を外し、EUS でない設定ファイル（`rhui-microsoft-azure-rhel9.config`）で `rhui-azure-rhel9` を入れ直す。その後 `/etc/dnf/vars/releasever` を削除する。

RHEL 8 の場合は、`rhel9` を `rhel8` に置き換える。repo ID は `rh-cloud-eus.repo` の `[...]` で確認する。

その後の Yum取得手順（`yum.md`）2-3 の値：

```bash
REPO_ID='rhel-9-baseos-eus-rhui-rpms'      # 次に rhel-9-appstream-eus-rhui-rpms
RELEASEVER='9.4'                            # EUS は必ずマイナー版で指定する
LIVE='/var/www/html/mirror/rhel-9-baseos-eus-rhui-rpms'
```

注意：

- **yum サーバはメジャー版ごとに分ける**。EUS の証明書もメジャー版ごとに分かれるため。複数のマイナー版を持つ場合は、マイナー版ごとに RELEASEVER と公開ディレクトリ（LIVE）を分ける。例：`.../rhel-9-baseos-eus-rhui-rpms-9.4/`。
- **対象外のマイナー版や期限切れでは取得できない**。EUS の対象でないマイナー版や、EUS の期間が終わったマイナー版は、URL が **404** になる。rhel88 の 8.8 EUS で確認済み（README の検証結果）。
- **料金は要確認**。PAYG の RHEL で EUS を追加料金なしで使えるかどうかは、契約条件として Azure / Red Hat の最新情報を確認すること。本書では技術的な手順だけを確認した。

### RHEL 10 で 10.2 を固定したまま修正を受け続けたい場合

Azure の PAYG の RHUI には、今のところ RHEL 10 の EUS がない。選択肢は次のとおり。

| 選択肢 | 内容 | 注意 |
|---|---|---|
| A. `releasever=10.2` のまま運用（今の構成） | 10.3 は混ざらない | 10.3 が出た後（2026-11-04 以降）の 10.2 向けの修正は届かない |
| B. 定期的にマイナー版を上げる | パッチ適用手順の例外適用（`REL=10.3`、10.3 のミラー）でまとめて上げ、上げた後は `releasever=10.3` で固定して運用する | 上げる時期を計画する必要がある。上げるときは `RELEASEVER='10.3'` で取得した別のミラーを用意する |
| C. Red Hat のサブスクリプション（BYOS / Cloud Access）と EUS アドオン | yum サーバを `subscription-manager` で Red Hat CDN に登録し、`subscription-manager release --set=10.2` と EUS の repo を有効にする | 別途の契約が必要。repo ID は RHEL 9 の命名（`rhel-9-for-x86_64-baseos-eus-rpms`）から `rhel-10-for-x86_64-baseos-eus-rpms` などと推定されるが、未検証 |
| D. Azure が RHEL 10 の EUS を提供するのを待つ | `rhui-microsoft-azure-rhel10-eus.config` が公開されれば、4章の RHEL 8 / 9 と同じ手順で切り替えられる見込み | 提供時期は不明。次のコマンドで確認できる：`curl -s -o /dev/null -w '%{http_code}\n' https://rhelimage.blob.core.windows.net/repositories/rhui-microsoft-azure-rhel10-eus.config` |

参考：RHEL の Marketplace イメージには、マイナー版を指定した SKU（`10_2`、`10_2-gen2`、`100-gen2`、`101-gen2`、`94_gen2` など）がある。今回の `10_2-gen2` は EUS の RHUI パッケージを含んでいなかった（`rhui-azure-rhel10` だけ）。8.8 の `88-gen2` は EUS（`rhui-azure-rhel8-eus`）だった。SKU 名だけでは EUS かどうか判断せず、作成後に `rpm -qa 'rhui-azure-*'` で確認すること。

## 5. 本番（Google Cloud Compute Engine）での注意点

この検証は Azure で行った。本番は Google Cloud の Compute Engine（GCE）。RHUI の仕組み（証明書でアクセスできるパスを絞り、`$releasever` で返す内容を決める）は Red Hat 共通なので、考え方はそのまま使える。ただし、実際の値や挙動は GCE で確認が必要。

**「状態」の見方**

| 表記 | 意味 |
|---|---|
| Azure で確認 | Azure の実機で確認した |
| 要確認 | GCE の実機での確認が必要 |
| 推定 | 一般的な仕様からの推定 |

### 5-1. マイナー版と EUS

| 懸念 | 内容 | 状態 | 確認方法 |
|---|---|---|---|
| メジャー版だけの releasever で最新のマイナー版が混ざる | 3章の事象。GCE のイメージでも `/etc/dnf/vars/releasever` が未設定なら同じことが起きる | Azure で確認／GCE は要確認 | yum サーバで `cat /etc/dnf/vars/releasever` を実行する。Yum取得手順の 2-4 で `Repo-baseurl` にマイナー版（`/10.2/` など）が入っているかを見る |
| `releasever=10.2` で取得できるか | GCE の RHUI でマイナー版を指定したパスが提供されているか。提供されていても、次のマイナー版が出た時点で内容が止まっているか | 要確認 | `--releasever=10.2` で 2-4 の `repoinfo` を実行する。`repoquery --qf '%{buildtime} %{release}'` で、一番新しいビルドの日付と el10_3 が 0 件であることを確認する |
| EUS の提供状況 | Azure の PAYG では RHEL 10 の EUS がない。GCE で一般の RHEL イメージに EUS の RHUI が提供されているかは未確認。RHEL for SAP など EUS / E4S 付きのイメージもあるが、条件が違う | 要確認 | `gcloud compute images list --project=rhel-cloud`（と `rhel-sap-cloud`）でイメージの種類を見る。yum サーバで `rpm -qa '*rhui*'` を実行し、`/etc/yum.repos.d/` の EUS repo の有無と証明書の許可パスを確認する（4章と同じ方法） |
| repo ID とファイル名 | Azure では `rhel-10-baseos-rhui-rpms`（`rh-cloud-base.repo`）。GCE では名前が違う可能性が高い。元の手順書は `rh-cloud.repo`、`rh10-rh-cloud.repo` を参照している | 要確認 | `dnf repolist --all`。Yum取得手順の 2-3 の例は Azure の値なので、GCE の値に読み替える |

### 5-2. yum サーバのメジャー版（重要）

| 懸念 | 内容 | 状態 |
|---|---|---|
| **RHEL 8 の yum サーバから RHEL 10 を取得できない可能性** | RHUI の証明書は、その OS のメジャー版のパスしか許可していない（Azure の RHEL 10 の証明書は `/content/dist/rhel10/...` だけ）。元の手順書の前提である「RHEL 8.8 のホストで RHEL 8 と 10 を取得」は、GCE でも同じ制約なら、RHEL 10 の repo の取得で 403 になる可能性が高い。元の手順書の 1-4 でも【要確認】になっている | Azure で確認（証明書の許可パス）／GCE は要確認 |
| RHEL 8 の dnf / rpm で RHEL 10 のメタデータと署名を扱えるか | 証明書の問題を解決できたとしても、次の点を確認する。RHEL 10 の署名鍵（Red Hat release key 4）を RHEL 8 の `rpmkeys --checksig` で検証できるか。RHEL 10 のメタデータを RHEL 8 の dnf で読めるか（3-6 のローカル読取） | 推定（未検証） |

対処の候補：

- yum サーバをメジャー版ごとに分ける（RHEL 8 用と RHEL 10 用）。今回の Azure の検証でも、yum01 は RHEL 10 にした。
- 1台で済ませる必要がある場合は、GCE の RHEL 8 のイメージの証明書に RHEL 10 のパスが含まれていないかを先に確認する。

### 5-3. 容量と取得速度

| 懸念 | 内容 | 状態 |
|---|---|---|
| 全件取得の量 | RHEL 10.2 の BaseOS と AppStream で約 116GB（Azure の RHUI の値）。GCE の RHUI でも内容はほぼ同じ見込み。RHEL 8 の repo も持つなら、その分が加わる | Azure で確認 |
| ディスクの性能 | GCE の Persistent Disk の性能は、ディスク容量と VM の vCPU 数で上限が決まる。小さい VM や共有コアの VM では書き込みが詰まる。Azure では B1ms で約 22MB/s（I/O 待ち 82%）だったため、2 vCPU と Premium SSD にして約 71MB/s にした | Azure で確認／GCE は要確認 |
| dnf の並行取得 | dnf は1プロセスで1つのキャッシュのロックを取る。`max_parallel_downloads` の設定と、repo ごとにキャッシュを分ける方法は、GCE でも同じ | 推定（dnf 共通） |
| ディスクの拡張と縮小 | オンラインでの拡張は `gcloud compute disks resize` の後に `xfs_growfs`。縮小はできない（Azure と同じ） | 推定 |

取得速度は、本番相当のマシンタイプとディスクで一度測っておくとよい。Yum取得手順の 2-5 の「容量推移と作業期限の記録」で確認できる。

### 5-4. 再起動（パッチ適用手順の 2-16）

| 懸念 | 内容 | 状態 |
|---|---|---|
| コンソールからの停止 | GCE の VM の停止は、ACPI のシャットダウンを送り、猶予時間が過ぎると強制的に電源を切る。レビュー指摘の「90 秒で強制電源断」は GCE のこの動きと一致する | 推定（GCE の仕様） |
| 「リセット」操作 | GCE の「リセット」は電源ボタンを長押しするのと同じで、シャットダウン処理をしない。2-16 で使わない | 推定（GCE の仕様） |
| 再接続できないときの調査 | 手順書では、シリアルコンソールで起動の様子を確認する。GCE ではシリアルポートへの接続（`serial-port-enable` のメタデータ）を事前に有効にしておくか、出力の取得（`gcloud compute instances get-serial-port-output`）を使える状態にしておく | 要確認（事前準備） |

### 5-5. 出力や表示の違い

| 項目 | 内容 | 状態 |
|---|---|---|
| subscription-manager のメッセージ | 「Updating Subscription Management repositories.」などの5行は RHEL 共通。GCE でも出るなら、`-q` の修正（R-2、R-4）は同じように必要 | 要確認（出なくても `-q` は害がない） |
| `grub2-probe` のエラー | Azure のイメージ（LVM 構成）でカーネルを入れたときに出た。GCE のイメージはディスク構成が違うので、出ない可能性がある | 要確認（R-3 の確認方法は同じ） |
| 手順書内の例の値 | `Repo-baseurl` の例、パス、repo ID は Azure の検証の値。GCE では、yum サーバの実際の値で作業計画を作る | ― |

## 6. 運用上のまとめ

- マイナー版の固定は、**yum サーバでミラーを取得するとき**に `RELEASEVER` をマイナー版まで指定して行う。メンバ側では固定できない。
- パッチ適用後は `/etc/redhat-release` だけでなく、`rpm -qa | grep -c 'el10_3'` のように**次のマイナー版のパッケージが 0 件であること**も確認する。
- RHEL 8 / 9 で、マイナー版を固定したまま修正を受け続ける場合は、yum サーバを EUS の RHUI に切り替える（4章の手順）。
- RHEL 10 は今のところ Azure の PAYG に EUS がないので、A と B を組み合わせて運用するか、C の契約を検討する。
- 本番の GCE では、次の4点を最初に実機で確認する（5章）：
  - yum サーバのメジャー版と、証明書が許可するパス（RHEL 8 のホストで RHEL 10 を取得できるか）
  - `releasever` の既定値
  - マイナー版を指定したパスと EUS の提供状況
  - repo ID
