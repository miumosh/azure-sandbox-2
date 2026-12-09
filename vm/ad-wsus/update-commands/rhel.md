# RHEL_パッチ適用 手順書（yumリポジトリ利用側メンバサーバ）

- 対象：対象RHEL（ローカルyumリポジトリを参照するメンバサーバ）

> 項番1-x（事前確認）と2-1（共通事前作業・OS接続）は本書の対象外。

## 全体フロー

| 項番 | 内容 |
|---|---|
| 2-2〜2-4 | 事前情報取得（ホスト・OS版・RPM一覧・ディスク容量） |
| 2-5〜2-8 | 変数設定（REL／REPOS／TXN）と参照repo・exclude確認 |
| 2-9〜2-11 | 更新候補確認 → 事前ダウンロード → 適用 |
| 2-12〜2-13 | 作業区分による分岐（例外適用時は releasever 固定値更新） |
| 2-14〜2-15 | 適用結果確認・再起動要否判定 |
| 2-16〜2-17 | 再起動ありの場合：OS再起動（systemctl reboot）、再起動後確認 |
| 2-18 | 再起動なしの場合：サービス確認 |
| 2-19 | 共通事後作業・OS接続終了 |
| 3-1〜3-4 | 事後作業（正常性確認・VM状態・報告・構成情報連携） |

## 変数一覧（項番2-5で設定）

| 変数 | 内容 | 例 |
|---|---|---|
| `REL` | 適用後の目標OS版 | 標準：`8.8` / `10.2`、例外：`8.10` / `10.3` 等 |
| `REPOS` | 承認済みのローカルrepo ID（複数はカンマ区切り） | `local-rhel8-baseos,local-rhel8-appstream` |
| `TXN` | 更新方式（bash配列） | `(upgrade --security)` |

### TXNの設定例（作業計画書に従い1方式のみ選択）

| 区分 | 方式 | 設定値 |
|---|---|---|
| 【標準】 | セキュリティ更新 | `TXN=(upgrade --security)` |
| 【標準】 | セキュリティ最小更新 | `TXN=(upgrade-minimal --security)` |
| 【標準／例外マイナー更新】 | 承認済み全更新 | `TXN=(upgrade)` |
| 【標準】 | 指定RHSA／RPMのみ | `TXN=(upgrade-minimal --advisory='RHSA-XXXX:XXXX')` |

※例外マイナー更新時はOS全体の版整合を保つため、原則計画書で検証済みの全体更新 `TXN=(upgrade)` を指定する（`--security` のみでマイナー更新を代用しないこと）。

---

## 2. OSパッチ適用

### 2-2 事前情報取得（ホスト・OS版）

**作業内容**

以下コマンドを1行で投入する。

```bash
echo "=== HOST/ID/DATE ==="; uname -n; id; date; echo "=== OS/KERNEL ==="; cat /etc/redhat-release; uname -r; rpm -q redhat-release kernel-core; echo "=== DNF ==="; dnf --version | head -n 1
```

**確認内容**

下記出力例の様にエラーなくホスト名・現在時刻・OSのバージョンの情報が表示されたこと。

```text
=== HOST/ID/DATE ===
<対象ホスト名>
uid=1001(<作業ID>) gid=1001(<作業G>) groups=1001(<作業G>),10(wheel)
Mon Dec  7 20:00:00 JST 2026
=== OS/KERNEL ===
Red Hat Enterprise Linux release 8.8 (Ootpa)
4.18.0-477.10.1.el8_8.x86_64
redhat-release-8.8-0.8.el8.x86_64
kernel-core-4.18.0-477.10.1.el8_8.x86_64
=== DNF ===
4.7.0
```

### 2-3 事前RPM一覧取得

**作業内容**

以下コマンドを1行で投入する。

```bash
rpm -qa --qf '%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n' | sort
```

**確認内容**

- エラーが発生せず、パッケージの一覧が表示されたこと。
- ※証跡取得用のため内容は確認しない。

```text
acl-0:2.2.53-1.el8.x86_64
audit-0:3.0.7-4.el8.x86_64
audit-libs-0:3.0.7-4.el8.x86_64
basesystem-0:11-5.el8.noarch
bash-0:4.4.20-4.el8_6.x86_64
...（中略：導入済み全パッケージがアルファベット順に出力）...
zlib-0:1.2.11-21.el8_7.x86_64
```

### 2-4 ディスク容量確認

**作業内容**

以下コマンドを投入する。

```bash
df -hT / /boot /var /tmp
```

**確認内容**

出力結果より、ディスク「/」「/boot」「/var」「/tmp」の空き容量(Avail)が今回のパッチ適用に十分であること。

```text
Filesystem     Type   Size  Used Avail Use% Mounted on
/dev/sda2      xfs     50G   12G   38G  24% /
/dev/sda1      xfs   1014M  310M  705M  31% /boot
/dev/sda2      xfs     50G   12G   38G  24% /var
/dev/sda2      xfs     50G   12G   38G  24% /tmp
（※構成により /dev/nvme0n1p* や /tmp が tmpfs の場合あり）
```

### 2-5 変数設定

**作業内容**

同一Bashセッション上で、作業計画で確定した適用後目標OS版（REL）、参照ローカルrepo ID（REPOS）、更新方式（TXN）を変数に設定する。以下コマンドを上から投入する。

```bash
# ①
REL='<目標OS版（標準：8.8 または 10.2 ／ 例外：承認済み変更先 8.10、10.3 等）>'
# ②（複数存在する場合はカンマ区切りで指定する）
REPOS='<承認済みのローカルrepo_ID>'
# ③
TXN=(<作業計画書で指定された更新方式>)
```

TXNの設定例は冒頭の「TXNの設定例」を参照。

**確認内容**

①〜③まで投入し、エラーメッセージが発生せずにプロンプトが返ってくること。

### 2-6 変数確認

**作業内容**

以下コマンドを順に投入する。

```bash
# ①
printf 'REL=%s\nREPOS=%s\n' "${REL:?未入力}" "${REPOS:?未入力}"
# ②
declare -p TXN
```

**確認内容**

出力結果を作業区分ごとに確認する。

- 標準適用時：RELが現行版（8.8 または 10.2）、REPOSが現行版ローカルrepoであること。
- 例外適用時：RELが承認済み変更先マイナー版（例：8.10、10.3）、REPOSが変更先マイナー専用ローカルrepoであり、外部RHUIが含まれないこと。
- TXNが作業計画書の指定方式と一致すること。

```text
【（標準適用：RHEL 8.8／セキュリティ更新の例）】
REL=8.8
REPOS=local-rhel8-baseos,local-rhel8-appstream
declare -a TXN=([0]="upgrade" [1]="--security")

【（例外適用：RHEL 8.8→8.10 EOLマイナー更新の例）】
REL=8.10
REPOS=local-rhel810-baseos,local-rhel810-appstream
declare -a TXN=([0]="upgrade")
```

### 2-7 参照repo確認

**作業内容**

以下コマンドを1行で投入する。

```bash
sudo dnf --releasever="${REL:?}" --disablerepo='*' --enablerepo="${REPOS:?}" --refresh repoinfo
```

**確認内容**

出力結果より、以下内容が確認できたこと。

- 「Repo-id」に指定したローカルrepoのみが表示され、「Repo-status」が「enabled」であること。
- 「Repo-baseurl」が目標OS版（標準：8.8／10.2、例外：変更先マイナー版）のローカルrepoパスを指していること。
- 「Repo-revision」が、yumリポジトリサーバで今回公開した世代（Yum取得手順の項番3-3で記録した `<revision>`）と一致すること。一致しない場合は、旧世代のメタデータのキャッシュを参照しているため、依頼元担当者へ確認する。

```text
Updating Subscription Management repositories.
Unable to read consumer identity

Repo-id            : local-rhel8-baseos（※例外時はlocal-rhel810-baseos等）
Repo-name          : Local RHEL BaseOS
Repo-status        : enabled
Repo-pkgs          : 1,680
Repo-baseurl       : http://<ローカルyumサーバ>/repo/rhel/8.8/BaseOS/x86_64/os/
                     （※例外更新時は .../rhel/8.10/... や .../rhel/10.3/... 等）
Repo-filename      : /etc/yum.repos.d/local.repo
...（AppStream等のrepo情報が続く）...
```

### 2-8 exclude設定確認

**作業内容**

以下コマンドを1行で投入する。

```bash
grep -E "^(exclude|excludepkgs)=" /etc/dnf/dnf.conf /etc/yum.repos.d/*.repo 2>/dev/null || echo "exclude: none"
```

**確認内容**

例外適用時に redhat-release や kernel を妨げる未承認の exclude 設定がないこと（存在する場合は勝手に変更せず依頼元担当者へ確認）。

```text
①除外設定がない場合
exclude: none

②除外設定がある場合
/etc/dnf/dnf.conf:exclude=kernel* redhat-release*
```

### 2-9 更新候補確認（RPM変更なし）

**作業内容**

RPMを変更せず、選択した更新と依存関係を表示する。

```bash
sudo dnf --releasever="${REL:?}" --disablerepo='*' --enablerepo="${REPOS:?}" --setopt=assumeyes=False --setopt=defaultyes=False --refresh --assumeno "${TXN[0]:?}" "${TXN[@]:1}"
```

- 終了表示とログを保存する。`--assumeno`による予定どおりの中止と、取得失敗・署名・依存関係エラーを区別する。
- セキュリティ／RHSA方式ではupdateinfoメタデータの存在・対象修正の収録も承認記録と照合する。
- 候補なしは依頼修正の適用済みをRPM／修正記録で照合し、判断者了承時だけ項番2-19へ「対象更新なし」として進む。必要修正の不在・判断不能は保留する。

**確認内容**

- 適用候補を取得でき、RPM変更をしていないこと。
- 候補なしを未修正なしと断定しないこと。
- 必要修正の不在、repo不達、内容変更、依存関係エラーがある場合は停止・連絡すること。

### 2-10 事前ダウンロード

**作業内容**

下記のコマンドを1行で実行し、以下操作を行う。

```bash
sudo dnf --releasever="${REL:?}" --disablerepo='*' --enablerepo="${REPOS:?}" --setopt=assumeyes=False --setopt=defaultyes=False --refresh --downloadonly "${TXN[0]:?}" "${TXN[@]:1}"
```

**＜コマンド投入後操作＞**

1. 「Is this ok [y/N]:」で停止したら、以下を作業計画書の承認済みRPM一覧と再鑑する。
   - 【標準適用】redhat-release のマイナー版更新が含まれず、現行マイナー維持範囲のRPMのみであること
   - 【例外適用】redhat-release および関連RPMが承認済み変更先マイナー版（例：8.10/10.3）であり、想定外のパッケージ削除がないこと
2. 一致時のみ「y」を入力し、全RPMをシステムキャッシュへ事前取得する（不一致・依存エラー時は「n」で中止し依頼元担当者へ連絡。`--allowerasing` や `--skip-broken` は使用禁止）。

※「Nothing to do.」と表示された場合は依頼元担当者へ報告し、了承を得て項番2-19へ進む。

**確認内容**

以下が確認できたこと。

- 再鑑者が候補一覧と作業計画書の一致（標準時のマイナー維持／例外時の変更先マイナー整合、未承認削除なし）で「y」を入力していること。
- 全RPMの事前取得が完了（Complete!）し、まだRPM適用自体は実行されていないこと。

```text
Dependencies resolved.
================================================================================
 Package          Arch     Version                Repository             Size
================================================================================
Installing:
 kernel-core      x86_64   <承認済み新カーネル>   local-rhel*-baseos     42 M
Upgrading:
 openssl-libs     x86_64   <承認済み更新版>       local-rhel*-baseos    1.5 M
（※例外マイナー更新時は redhat-release x86_64 8.10-* / 10.3-* 等が含まれる）
...
Transaction Summary
================================================================================
Install  X Packages
Upgrade  Y Packages

Total download size: XX M
DNF will only download packages for the transaction.
Is this ok [y/N]: y
Downloading Packages:
...
Complete!
The downloaded packages were saved in cache until the next successful transaction.
```

### 2-11 パッチ適用

**作業内容**

下記のコマンドを1行で実行し以下操作を行う。

```bash
sudo dnf --releasever="${REL:?}" --disablerepo='*' --enablerepo="${REPOS:?}" --setopt=assumeyes=False --setopt=defaultyes=False --cacheonly "${TXN[0]:?}" "${TXN[@]:1}"; printf 'EXIT_CODE=%s\n' "$?"
```

**＜コマンド投入後操作＞**

「Is this ok [y/N]:」で項番2-10の再鑑内容と同一であることを確認し「y」を入力する（`-y`オプション使用禁止。完了まで端末切断・強制終了・再起動禁止）。

**確認内容**

- トランザクションが正常完了（Complete!）し、「EXIT_CODE=0」が出力されること。
- ※失敗・中断時は再実行や dnf history undo/rollback、downgrade を自己判断で行わず、ログを保全して依頼元担当者へ連絡すること。

```text
Dependencies resolved.
...（項番2-10と同一のTransaction Summary）...
Is this ok [y/N]: y
Running transaction check
Transaction check succeeded.
Running transaction test
Transaction test succeeded.
Running transaction
  Preparing        :                                    1/1
  Upgrading        : ...
  Verifying        : ...
Complete!
EXIT_CODE=0
```


### 2-12 後続作業の分岐

**作業内容**

作業区分によって後続作業を決定する。

- ①標準適用の場合：項番2-14へ進む。
- ②例外適用の場合：項番2-13を実施した後、項番2-14へ進む。

**確認内容**

後続の作業が特定できたこと。

### 2-13 releasever固定値の更新【例外適用時のみ実施】

**作業内容**

以下コマンドを順番に投入する。

```bash
# ①
test -f /etc/dnf/vars/releasever && echo "${REL:?}" | sudo tee /etc/dnf/vars/releasever
# ②
sudo cat /etc/dnf/vars/releasever 2>/dev/null || echo "releasever_file: not_set"
```

**確認内容**

- releasever固定ファイル使用環境において、固定値が承認済み変更先マイナー版（例：8.10 または 10.3）へ更新されていること（未使用環境では `releasever_file: not_set` であること）。
- ※ブートローダー更新等の追加作業が作業計画書で個別指定されている場合は、計画書の承認手順に従い本タイミングで実施すること。

```text
【想定出力結果（releasever固定ファイル使用環境で 8.10 へ例外更新した例）】
8.10
8.10
```

### 2-14 適用結果確認

**作業内容**

下記のコマンドを順に実行し、今回適用のDNF履歴ID・結果、適用後のOS版、導入済みRPM一覧、およびパッケージ整合性を確認する（※`<ID>`は history list 先頭の今回IDを指定）。

```bash
# ①
sudo dnf -q history list | head -n 5
# ②
sudo dnf history info <ID>
# ③
cat /etc/redhat-release; rpm -q redhat-release kernel-core
# ④
rpm -qa --qf '%{NAME}-%{EPOCHNUM}:%{VERSION}-%{RELEASE}.%{ARCH}\n' | sort
# ⑤
sudo dnf check
```

**確認内容**

①〜⑤までのコマンドが正常に実行され、出力結果より以下内容が確認できたこと。

- dnf history info `<ID>` の Return-Code が Success であり、変更RPMが計画どおりであること。
- history list の Altered 欄に `EE`（スクリプトレットのエラー/警告出力あり）が付いた場合は、項番2-11の出力から該当メッセージを確認して記録すること（例：Azure の LVM 構成では kernel 導入時に `grub2-probe: error: ... disk 'lvmid/...' not found.` が出るが、`grubby --default-kernel` が新カーネルを指していれば起動に影響しない）。
- 【標準適用時】OS版が現行マイナー版（8.8 または 10.2）のまま維持されていること。
- 【例外適用時】OS版が承認済み変更先マイナー版（例：8.10 または 10.3）へ更新されていること。
- `sudo dnf check` がエラー出力なし（無出力）で正常終了すること（.rpmnew/.rpmsave 発生時は無断上書きせず記録・報告すること）。

```text
【想定出力結果（標準適用：RHEL 8.8 維持 ／ RHEL 10.2 維持）】
ID     | Command line                          | Date and time    | Action(s) | Altered
----------------------------------------------------------------------------------------
    15 | --releasever=8.8 --disablerepo=* ...  | 2026-12-07 20:10 | I, U      |      12
Transaction ID : 15  /  Return-Code : Success
Red Hat Enterprise Linux release 8.8 (Ootpa)        （※10.2は release 10.2 (Coughlan)）
redhat-release-8.8-0.8.el8.x86_64                   （※10.2は 10.2-0.1.el10.x86_64）
kernel-core-4.18.0-477.10.1.el8_8.x86_64
kernel-core-4.18.0-477.27.1.el8_8.x86_64            （※10.2は 6.12.0-124.8.1.el10_2 等）

【想定出力結果（例外適用：RHEL 8.8→8.10 ／ RHEL 10.2→10.3 更新例）】
Red Hat Enterprise Linux release 8.10 (Ootpa)       （※10.3は release 10.3 (Coughlan)）
redhat-release-8.10-0.1.el8.x86_64                  （※10.3は 10.3-0.1.el10.x86_64）
kernel-core-4.18.0-477.10.1.el8_8.x86_64
kernel-core-4.18.0-553.el8_10.x86_64                （※10.3は 6.12.0-xxx.el10_3 等）
```

### 2-15 再起動要否確認

**作業内容**

下記のコマンドを投入する。

```bash
sudo dnf needs-restarting -r; printf 'EXIT_CODE=%s\n' "$?"
```

**確認内容**

出力結果より再起動要否（EXIT_CODE=1：要再起動、EXIT_CODE=0：再起動不要）が確認でき、作業計画と整合していること（例外マイナー更新時は原則として計画再起動を実施）。

- 再起動を実施する場合（EXIT_CODE=1、例外マイナー更新時、または計画再起動指定あり）：項番2-16へ進む。
- 再起動を実施しない場合（EXIT_CODE=0 かつ計画再起動なし）：項番2-18へ進む。
- ※計画外の再起動が必要と判定された場合は、実施前に依頼元担当者へ連絡し了承を得ること。

```text
【想定出力結果（再起動が必要な場合）】
Core libraries or services have been updated since boot-up:
  * glibc
  * kernel-core
  * systemd

Reboot is required to fully utilize these updates.
More information: https://access.redhat.com/solutions/27943
EXIT_CODE=1

【想定出力結果（再起動が不要な場合）】
No core libraries or services have been updated since boot-up.
Reboot should not be necessary.
EXIT_CODE=0
```

### 2-16 OS再起動【サーバの再起動を実施する場合】

**作業内容**

コンソールからのVM停止・起動ではなく、OSの`systemctl reboot`で再起動する。クラウドコンソールからの停止は、OSのシャットダウン処理が規定時間（例：90秒）を超えると強制的に電源を切る。カーネル更新直後などでシャットダウン処理が長引くと、ファイルシステムが壊れるおそれがあるため。

1. 再起動前の状態を記録する（1行で投入する）。

   ```bash
   echo "=== BEFORE REBOOT ==="; uname -n; date; who -b; uname -r; sudo grubby --default-kernel
   ```

2. OSを再起動する。

   ```bash
   sudo systemctl reboot
   ```

   SSH接続が切断される。端末ログを保存し、共通の事前・事後作業手順（Linux項番10-1〜14-1）に従って接続を終了する。
3. 数分待ってから、共通の事前・事後作業手順（Linux項番1-1〜8-1）を再実施する。新規ログ取得を開始し、対象RHELへSSHで再接続する。

**確認内容**

- 手順1で、`grubby --default-kernel`が項番2-11で導入した新カーネルを指していること。
- 再起動後、新規の端末ログ取得状態で対象RHELへ再接続できていること。起動時刻は項番2-17の`who -b`で確認する。
- ※一定時間（例：10分）経っても再接続できない場合は、コンソールからの停止・強制再起動をしないこと。シリアルコンソールや起動診断の画面で、シャットダウン・起動処理が進んでいるかを確認し、依頼元担当者へエスカレーションすること。
- ※コンソールからの停止・起動は、OSが応答しない場合に限り、依頼元担当者の了承を得て最後の手段として実施する。

### 2-17 再起動後確認【サーバの再起動を実施した場合】

**作業内容**

下記のワンライナー（1行コマンド）を実行し、再起動後のホスト名・現在日時・OS起動時刻・OS版・実行中カーネル版を一括確認する。

```bash
echo "=== HOST/BOOT ==="; uname -n; date; who -b; echo "=== OS/KERNEL ==="; cat /etc/redhat-release; uname -r; rpm -q redhat-release kernel-core; echo "=== FAILED SERVICES ==="; systemctl --failed --no-pager
```

**確認内容**

出力結果より以下を確認できたこと。確認完了後、項番2-18をスキップして項番2-19へ進むこと。
※意図しないマイナー版への変更、旧カーネルでの起動、または failed サービスを検知した場合は、後続の利用再開へ進まずに作業依頼者へエスカレーションすること。

- ①「=== HOST/BOOT ===」配下にパッチ適用したホスト名と、再起動を実施した時刻が表示されていること。
- ②「=== OS/KERNEL ===」配下に今回適用したバージョンが表示されていること。また、カーネル更新を含む場合、`uname -r`（現在実行中のカーネル）が今回導入した新カーネル版へ切り替わっていること。
  - ※作業区分ごとにさらに以下も確認する
  - 標準適用時：現行マイナー版のまま変わっていないこと。
  - 例外適用時：承認済みの変更先マイナー版へ更新されていること。
- ③「=== FAILED SERVICES ===」配下に「0 loaded units listed.」と表示されていること。

```text
=== HOST/BOOT ===
<対象ホスト名>
Tue Dec  8 20:25:00 JST 2026
         system boot  2026-12-08 20:22
=== OS/KERNEL ===
Red Hat Enterprise Linux release 8.8 (Ootpa)
4.18.0-477.27.1.el8_8.x86_64
redhat-release-8.8-0.8.el8.x86_64
kernel-core-4.18.0-477.10.1.el8_8.x86_64
kernel-core-4.18.0-477.27.1.el8_8.x86_64
=== FAILED SERVICES ===
  UNIT LOAD ACTIVE SUB DESCRIPTION
0 loaded units listed.
```

### 2-18 サービス確認【サーバの再起動を実施しなかった場合】

**作業内容**

以下コマンドを1行で投入する。

```bash
echo "=== HOST/DATE ==="; uname -n; date; echo "=== NEEDS RESTARTING (SERVICE) ==="; sudo dnf -q needs-restarting -s; echo "=== FAILED SERVICES ==="; systemctl --failed --no-pager
```

**確認内容**

出力結果より以下確認できたこと。

- ①「=== NEEDS RESTARTING (SERVICE) ===」配下に何も表示されないこと。
- ②「=== FAILED SERVICES ===」配下に「0 loaded units listed.」が表示されたこと。

```text
=== HOST/DATE ===
<対象ホスト名>
Tue Dec  8 20:15:00 JST 2026
=== NEEDS RESTARTING (SERVICE) ===
=== FAILED SERVICES ===
  UNIT LOAD ACTIVE SUB DESCRIPTION
0 loaded units listed.
```

### 2-19 共通事後作業・OS接続終了

**作業内容**

共通の事前・事後作業手順（Linux）（項番10-1〜14-1）を実施し、端末ログを所定の証跡格納先へ保存してOS接続を終了する。

**確認内容**

対象RHELからのログアウトが完了し、一連の操作ログが証跡として保存されていること。

---

## 3. 事後作業

### 3-1 正常性確認

**作業内容**

- 「事前確認項目」の準備物品に記載された対象サーバ用の正常性確認手順の全項番を実施し、パッチ適用後のVM基盤および製品機能の正常性を確認する。
- ※OS版（例外更新時は変更先マイナー版）・新カーネル・更新対象RPMは今回の適用した値を期待値として照合する。

**確認内容**

変更後の正常性確認がすべて正常完了し、製品担当確認が必要な項目も正常結果を受領していること。

### 3-2 終了時VM状態の対応

**作業内容**

作業計画書の終了時VM状態に従い、以下のとおり対応する。

- 終了時状態が「稼働中」の場合：操作を行わず項番3-3へ進む。
- 必要時起動VM（Ansible等）を「停止」へ戻す場合：他作業で利用中でないことを確認のうえ、「VM停止・起動」項番1-1へ「停止」モード・戻り先＝本項番（3-2）を指定してVMを停止する。停止完了後、項番3-3へ進む。

**確認内容**

対象VMの稼働状態が、作業計画書で定められた終了時状態（稼働中 または 停止）になっていること。

### 3-3 作業結果報告

**作業内容**

依頼元担当者へ適用結果（適用区分［標準／例外］、変更前後OS／カーネル版、参照repo ID、DNF履歴ID、再起動有無、事後正常性結果、証跡保存先）を報告し、ジョブ・業務の利用再開判断を連携する。

**確認内容**

依頼元担当者への作業完了報告および利用再開連携が完了していること。

### 3-4 構成情報連携

**作業内容**

- パラメータシート等の構成情報更新を運用窓口へ引き継ぐ。
- ※例外適用（マイナー版更新）を実施した場合は、次回以降の標準保守で維持する「新マイナー版・参照repo・固定設定値」を必ず構成管理台帳および正常性確認の期待値へ反映依頼し、旧マイナー版の設計値を残さないこと。

**確認内容**

運用窓口への構成情報更新引継ぎ（例外マイナー更新時は次回維持マイナー版・参照repoの更新を含む）が完了していること。

---

終了：＿＿＿＿＿
