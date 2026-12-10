# パッチ適用可否の正常性確認

## 確認範囲（構築中のため、ダウンロード／インストールは行わない）

本書の確認は **設定・状態の参照と HTTP 応答の確認のみ**。取得するのは確認用の小ファイル（`wuident.cab`／`client.asmx`、確認後に削除）だけで、更新本体の取得・適用はしない。

| 区分 | 確認できること（本書） | 確認できないこと（構築完了後に実施） |
| --- | --- | --- |
| 共通 | NW 疎通、名前解決、サーバのサービス稼働、配信 URL の応答（入口と本体の置き場所） | 大きなファイルの転送（FW／プロキシのサイズ制限・タイムアウト） |
| Windows | GPO で WSUS を参照、クライアントの所属グループ、再起動待ちなし、コンポーネントストア破損なし | 更新の検索（スキャン）、承認済み更新のダウンロード／インストール |
| RHEL | 参照先 repo、署名鍵、releasever 固定、RPM 本体の存在（HEAD） | メタデータ読込・依存解決（`dnf makecache`／`check-update`）、ダウンロード／インストール |

→ 本書の結果が全て OK なら「配信経路と前提条件は整っている」とまでは言える。**「当てられる」の断言には、完了後に `dnf upgrade --downloadonly`／Windows の更新検索、最終的には検証機への実適用が必要**。

## Windows

### WSUS サーバ

サービス稼働・配信・同期・容量の 4 点で確認

- 確認観点
  - サービス稼働：WSUS 本体／IIS／DB（WID）が Running で、IIS の `WsusPool` が Started であること（`WsusPool` はメモリ上限で停止しやすい）
  - 配信：8530／8531 で待ち受けており、ローカルから `wuident.cab` もしくは `client.asmx` を取得できること（クライアント確認と同じ観点をサーバ側で切り分け）
  - 同期：上位（Microsoft Update or 上位 WSUS）との最終同期が `Succeeded` であること
  - 容量：承認済み更新のダウンロードが完了しており、コンテンツ格納先に空きがあること

```powershell
# サービス稼働確認（すべて Running であること）※DB が SQL Server の場合は MSSQLSERVER 等に読み替え
Get-Service WsusService, W3SVC, 'MSSQL$MICROSOFT##WID' | Select-Object Name, Status, StartType

# IIS アプリケーションプール（Started であること）
Import-Module WebAdministration
Get-WebAppPoolState -Name WsusPool

# 待受ポート確認（8530：HTTP／8531：HTTPS 構成時のみ）
Get-NetTCPConnection -State Listen -LocalPort 8530, 8531 -ErrorAction SilentlyContinue | Select-Object LocalAddress, LocalPort, OwningProcess

# ローカルからの配信確認（StatusCode 200 であること）
(Invoke-WebRequest -Uri 'http://localhost:8530/selfupdate/wuident.cab' -Method Head -UseBasicParsing).StatusCode
# ↑ WSUS サーバが 2025 の場合は SelfUpdate 削除により 404 になるため、以下で確認
(Invoke-WebRequest -Uri 'http://localhost:8530/ClientWebService/client.asmx' -UseBasicParsing).StatusCode

# 最終同期結果（Result が Succeeded、EndTime が想定どおり新しいこと）
$w = Get-WsusServer
$w.GetSubscription().GetLastSynchronizationInfo() | Select-Object StartTime, EndTime, Result, Error

# 承認済み更新のダウンロード進捗（DownloadedBytes = TotalBytesToDownload であること）
$w.GetContentDownloadProgress() | Select-Object DownloadedBytes, TotalBytesToDownload

# コンテンツ格納先の空き容量
$content = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Update Services\Server\Setup').ContentDir
$content
Get-PSDrive $content.Substring(0, 1) | Select-Object Name, @{n='FreeGB'; e={[math]::Round($_.Free / 1GB, 1)}}

# 全クライアントの登録・最終報告日時（対象サーバが全台あり、LastReportedStatusTime が新しいこと）
# ※ RequestedTargetGroupName はクライアントが GPO で指定したグループ名（実際の所属は下の GetComputerTargetGroups か GUI で確認）
Get-WsusComputer -All | Select-Object FullDomainName, IPAddress, LastReportedStatusTime, RequestedTargetGroupName | Sort-Object FullDomainName

# 対象クライアントの所属グループ（承認を出すグループに入っていること）と、前回報告時点の更新状況
$t = $w.GetComputerTargetByName('<対象ホストの FQDN>')
$t.GetComputerTargetGroups() | Select-Object Name
$t.GetUpdateInstallationSummary() | Select-Object NotInstalledCount, DownloadedCount, InstalledPendingRebootCount, FailedCount
```

#### 補足：GUI（WSUS 管理コンソール）での確認

全台の登録・最終報告日時・所属グループ・更新状況は、管理コンソールでもまとめて確認できる（見るだけで設定は変わらない）。

1. WSUS サーバで「Windows Server Update Services」（管理コンソール）を開く
2. 左ツリーで［コンピューター］→［すべてのコンピューター］を選ぶ
3. 中央上の［状態］を「任意」にして［最新の情報に更新］（既定のままだと一部しか表示されない）
4. 一覧で確認する
   - 前回の状態レポート：新しい日時であること（PowerShell の LastReportedStatusTime に相当）
   - インストール済み／該当なしの割合、IP アドレス、OS：対象サーバが全台そろっていること
5. 所属グループ：［すべてのコンピューター］配下のグループを 1 つずつ選び、対象サーバが承認を出すグループに入っていること
6. 更新状況：1 台を選ぶと、下の欄に更新の内訳（必要・失敗など）が表示される

- 注意：コンピューターのドラッグ、右クリックの［メンバーシップの変更］［削除］は構成が変わるため行わない
- 証跡は画面キャプチャで残す

### WSUS クライアントの疎通確認

cab ファイルの取得で確認

- ダウンロードできた場合
  - WSUS の自己更新用ディレクトリ（selfupdate）が正しく構成されている。
- このファイルを使う理由
  - どの WSUS にも必ずある：構築が正常に終わっていれば、固定の URL（`/selfupdate/wuident.cab`）に必ず配置される
  - ファイルサイズが極小：数十 KB 程度のため、取得してもネットワークやメンバサーバに負荷がかからない。更新プログラム本体ではない。
  - 3つの正常性を一度に確認できる：取得できれば、①ネットワーク疎通（8530／8531）、②WSUS 上の IIS の稼働、③WSUS の仮想ディレクトリ構成、の3点が正常に動いている証拠になる。

```powershell
# 設定として読み込まれている WSUS 宛先を確認（http://<WSUSサーバ>:8530 等が表示されること）
$wsus = ((Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate').WUServer).TrimEnd('/')
$wsus

# 名前解決（WSUS サーバの IP アドレスが返ること）
Resolve-DnsName ([uri]$wsus).Host

# ※ 以降の URL は必ずダブルクォートで囲む（シングルクォートだと $wsus が展開されず Invalid URI になる）
# -------------------------------------------------------------------------------
# 【パターンA】WSUS サーバが 2022 以前：wuident.cab（Microsoft 署名付きの cab）
# -------------------------------------------------------------------------------
$checkFile = "$env:TEMP\wsus_check_wuident.cab"
Invoke-WebRequest -Uri "$wsus/selfupdate/wuident.cab" -OutFile $checkFile -UseBasicParsing
Get-Item $checkFile | Select-Object FullName, Length, LastWriteTime

# エラーページではなく正常な cab を取得できたことを確認（Status が Valid、Signer に Microsoft を含むこと）
Get-AuthenticodeSignature $checkFile | Select-Object Status, @{n='Signer'; e={$_.SignerCertificate.Subject}}

# -------------------------------------------------------------------------------
# 【パターンB】WSUS サーバが 2025：client.asmx（WSUS のクライアント用 Web サービス）
# -------------------------------------------------------------------------------
$checkFile = "$env:TEMP\wsus_check_client.html"
Invoke-WebRequest -Uri "$wsus/ClientWebService/client.asmx" -OutFile $checkFile -UseBasicParsing
Get-Item $checkFile | Select-Object FullName, Length, LastWriteTime   # Length が 0 でないこと

# 中身は Web サービスの案内ページ（HTML）。エラーページ（Server Error 等）でないことを目視確認
# ※ 署名はないため Get-AuthenticodeSignature は UnknownError になる（正常。パターンB では実施不要）
Get-Content $checkFile -TotalCount 15

# テストファイル削除（パターンA・B 共通）
Remove-Item "$env:TEMP\wsus_check_*" -Force -ErrorAction SilentlyContinue

# False で存在しないこと
Test-Path "$env:TEMP\wsus_check_*"

# --- 追加確認（読み取りのみ）-----------------------------------------------------
# 更新本体の置き場所（/Content）の応答（200 であること）。上の cab／client.asmx は入口のみで、本体の配信経路は別
# anonymousCheckFile.txt は WSUS が Content 直下に置く 0 バイトのファイル。HEAD なので本体は取得しない
(Invoke-WebRequest -Uri "$wsus/Content/anonymousCheckFile.txt" -Method Head -UseBasicParsing).StatusCode

# GPO（UseWUServer=1、WUServer／WUStatusServer が WSUS、更新ソースが WSUS に固定されていること）
# ※ SetPolicyDrivenUpdateSource* が無いと Microsoft Update に直接行こうとする場合がある（2022 以降）
Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' | Select-Object WUServer, WUStatusServer, TargetGroup, DoNotConnectToWindowsUpdateInternetLocations, SetPolicyDrivenUpdateSourceForQualityUpdates
Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' | Select-Object UseWUServer, NoAutoUpdate, AUOptions

# Windows Update サービスが無効化されていないこと（StartType が Disabled でないこと。Stopped／Manual は正常）
Get-Service wuauserv | Select-Object Status, StartType

# 再起動待ちがないこと（どちらも False）。残っているとインストールが止まる
Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'

# コンポーネントストアの破損なし（"No component store corruption detected." 等）。修復（/RestoreHealth）はしない
DISM /Online /Cleanup-Image /CheckHealth
```



## Linux

### Yum サーバ

- Yum8.8 で構成するリポジトリサーバ
- 確認観点
  - サービス稼働：httpd が active で、80／443 で待ち受け、firewalld で許可されていること
  - リポジトリ構成：各リポジトリに `repodata/repomd.xml` が存在し、更新日時が想定どおり新しいこと（reposync／createrepo が回っている）
  - 公開可否：SELinux コンテキストが `httpd_sys_content_t` であり、ローカルから HTTP 200 で取得できること（コンテキスト不正だと 403）
  - 容量：公開ディレクトリに空きがあること
  - RHEL 8.8 と 10.2 の両クライアント向けリポジトリがそれぞれ存在すること

#### 公開ディレクトリ（REPO_ROOT）の特定方法

設定を読み解くより、**DocumentRoot 配下を `repodata/repomd.xml` で検索して実体から決める** のが早く確実。

- 理屈：リポジトリには必ず `repodata/repomd.xml` がある。その **1 つ上がリポジトリ 1 本**、全リポジトリに共通する親が REPO_ROOT
- 起点は DocumentRoot（`httpd -S` で確認）。`Alias` でリポジトリを DocumentRoot の外に置いている場合は Alias 先も検索する
- `<Directory "...">` はアクセス設定で、公開場所を決めるものではない（候補の手掛かり止まり）
- 裏付け：クライアントの baseurl の `http://<ホスト>` を DocumentRoot に置き換えたパスが、検索結果と一致すること

```bash
# 1) 起点 = DocumentRoot。いったんここを REPO_ROOT にして実体を探す
sudo httpd -S 2>/dev/null | grep -i documentroot          # 例）Main DocumentRoot: "/var/www/html"
sudo grep -RinE '^\s*Alias' /etc/httpd/conf/httpd.conf /etc/httpd/conf.d/   # リポジトリ用の Alias が無いこと（あれば Alias 先も検索）
REPO_ROOT=/var/www/html
find $REPO_ROOT -path '*/repodata/repomd.xml' -exec ls -l --time-style=long-iso {} \;
# 例）検証環境 yum02
#   /var/www/html/mirror/rhel-8-for-x86_64-baseos-rhui-rpms/repodata/repomd.xml
#   /var/www/html/mirror/rhel-8-for-x86_64-appstream-rhui-rpms/repodata/repomd.xml
#   → 共通の親は /var/www/html/mirror

# 2) 実体の共通の親を本当の REPO_ROOT にする
REPO_ROOT=/var/www/html/mirror
```

※ 検証環境では 8.8 用は yum02（`/var/www/html/mirror/rhel-8-*`）、10.2 用は yum01（`/var/www/html/mirror/rhel-10-*`）と別サーバに分かれる。本番は 1 台に両方ある想定

```bash
# 公開ディレクトリ（上記「特定方法」で確定した値）
# ※ 本番の値は未確認。災対yum手順では DocumentRoot が /repo のため、/repo の可能性あり
REPO_ROOT=/var/www/html/mirror

# httpd 稼働確認（active であること）
systemctl is-active httpd

# 待受ポート確認
ss -lnt | grep -E ':(80|443)\s'

# firewalld 許可確認（http / https が含まれること）
sudo firewall-cmd --list-services

# リポジトリ一覧と最終更新日時（8.8 用／10.2 用がそれぞれあること）
# ※ reposync を --remote-time 付きで実行していると、日時は同期した時刻ではなく上流（RHUI）のメタデータの時刻になる
#    （検証環境 yum02：同期は 2026-12-10、repomd.xml は 2026-12-01）
find $REPO_ROOT -path '*/repodata/repomd.xml' -exec ls -l --time-style=long-iso {} \;

# SELinux コンテキスト（httpd_sys_content_t であること）
ls -Zd $REPO_ROOT

# ローカルからの配信確認（全リポジトリで "200 OK" であること）
# ※ URL = find 結果の先頭の DocumentRoot（/var/www/html）を http://localhost に置き換えたもの。手書きしない
#    例）/var/www/html/mirror/rhel-8-for-x86_64-baseos-rhui-rpms/repodata/repomd.xml
#        → http://localhost/mirror/rhel-8-for-x86_64-baseos-rhui-rpms/repodata/repomd.xml
#    （本番想定の /repos/... のまま叩くと 404。DocumentRoot と REPO_ROOT の差分が URL のパスになる）
# ※ 403 の場合は理由を error_log で見る：sudo tail /var/log/httpd/error_log
#    - "client denied by server configuration" → Require ip 等のアクセス制限。localhost は IPv6（::1）で来るため、
#      許可リストが 127.0.0.1 だけだと 403 になる（curl -4 だと 200）。検証環境 yum01/yum02 は ::1 を追加して解消済み
#    - "Permission denied" / SELinux の AVC → ファイル権限・SELinux コンテキスト（上の ls -Zd）
DOCROOT=/var/www/html
find $REPO_ROOT -path '*/repodata/repomd.xml' | while read -r f; do
  echo "$(curl -sI "http://localhost${f#$DOCROOT}" | head -1 | tr -d '\r')  http://localhost${f#$DOCROOT}"
done

# find 結果の例（検証環境 yum02）
# -rw-r--r--. 1 root root 4162 2026-12-01 03:03 /var/www/html/mirror/rhel-8-for-x86_64-baseos-rhui-rpms/repodata/repomd.xml
# -rw-r--r--. 1 root root 4626 2026-12-01 02:58 /var/www/html/mirror/rhel-8-for-x86_64-appstream-rhui-rpms/repodata/repomd.xml

# curl 結果コマンドの例（検証環境 yum02）
# sudo curl -sI http://localhost/mirror/rhel-8-for-x86_64-baseos-rhui-rpms/repodata/repomd.xml | head -1
# sudo curl -sI http://localhost/mirror/rhel-8-for-x86_64-appstream-rhui-rpms/repodata/repomd.xml | head -1


# 空き容量
df -h $REPO_ROOT

# --- 追加確認（読み取りのみ）-----------------------------------------------------
# リポジトリごとの RPM 数（0 や極端に少ないものがないこと）
find $REPO_ROOT -path '*/repodata/repomd.xml' -printf '%h\n' | while read -r d; do
  echo "$(find "${d%/repodata}" -name '*.rpm' | wc -l)  ${d%/repodata}"
done

# クライアントの RPM 本体確認用に 1 つ選ぶ（例：bash）。結果の先頭の DocumentRoot を http://<Yum サーバ> に置き換えたものが URL
# ※ RPM の置き場所（Packages/<先頭 1 文字>/ か、Packages/ 直下か等）は repo の作り方で違うため、パスは推測せずこの結果を使う
#   例）検証環境 yum02
#   /var/www/html/mirror/rhel-8-for-x86_64-baseos-rhui-rpms/Packages/b/bash-4.4.20-4.el8_6.x86_64.rpm
#   → http://10.40.2.5/mirror/rhel-8-for-x86_64-baseos-rhui-rpms/Packages/b/bash-4.4.20-4.el8_6.x86_64.rpm
find $REPO_ROOT -name 'bash-[0-9]*.rpm' | head -1
```


### Yum クライアント

- Yum8.8 と 10.2 の RHEL サーバ
- Yum サーバからパッケージをダウンロードしてパッチをあてる構成

repomd.xml の取得で確認（WSUS の cab ファイルと同じ考え方）

- 取得できた場合
  - Yum サーバ上のリポジトリが正しく構成されている。
- このファイルを使う理由
  - どのリポジトリにも必ずある：createrepo 済みであれば固定パス（`<baseurl>/repodata/repomd.xml`）に必ず配置される
  - ファイルサイズが極小：数 KB 程度のため負荷がかからない。パッケージ本体ではない。
  - 3つの正常性を一度に確認できる：①ネットワーク疎通（80／443）、②Yum サーバ上の httpd の稼働、③リポジトリのメタデータ構成

```bash
# OS バージョン（8.8 / 10.2 で参照すべきリポジトリが異なる）
cat /etc/redhat-release

# 設定として読み込まれているリポジトリ / baseurl / proxy を確認（社内 Yum サーバのリポジトリのみが enabled=1 であること）
grep -E 'baseurl|enabled|proxy' /etc/yum.repos.d/*.repo /etc/dnf/dnf.conf

# 名前解決（baseurl のホスト名）
getent hosts <Yum サーバのホスト名>

# repomd.xml の取得確認（"200 OK" であること）
# ※ 上記 grep 結果の enabled=1 の baseurl ごとに実施（通常は BaseOS / AppStream の 2 本）
# ※ baseurl に $releasever / $basearch がある場合は手で置き換える（例：8.8 / x86_64）
# ※ -I はヘッダのみ取得（ファイル本体はダウンロードしない）
#    例）grep 結果：/etc/yum.repos.d/local.repo:baseurl=http://yum01.example.local/repos/rhel8/BaseOS
#        → curl -sI http://yum01.example.local/repos/rhel8/BaseOS/repodata/repomd.xml | head -1
curl -sI <baseurl>/repodata/repomd.xml | head -1

# 空き容量（/boot はカーネル更新時に不足しやすい）
df -h / /var /boot

# --- 追加確認（読み取りのみ）-----------------------------------------------------
# RPM 本体が取れる経路か（200 であること）。repomd.xml は目次だけなので、本体の存在は別に確認する
# URL は Yum サーバ側の「クライアントの RPM 本体確認用」で作った URL をそのまま使う。-I（HEAD）なので本体は取得しない
#   例）検証環境 rhel88 → yum02
#   curl -sI http://10.40.2.5/mirror/rhel-8-for-x86_64-baseos-rhui-rpms/Packages/b/bash-4.4.20-4.el8_6.x86_64.rpm | head -1
curl -sI <Yum サーバ側で作った RPM の URL> | head -1

# 署名鍵が入っていること（Red Hat の release key があること）と gpgcheck=1
rpm -q gpg-pubkey --qf '%{version} %{summary}\n'
grep -h gpgcheck /etc/dnf/dnf.conf /etc/yum.repos.d/*.repo | sort | uniq -c

# マイナー版の固定（8.8／10.2 等の想定値であること。無い・メジャー版だけだと最新マイナー版が混ざる）
cat /etc/dnf/vars/releasever 2>/dev/null || echo '(releasever 固定なし)'

# 更新対象から外しているパッケージ（意図しない exclude がないこと）
grep -hE '^\s*(exclude|excludepkgs)' /etc/dnf/dnf.conf /etc/yum.repos.d/*.repo
```
