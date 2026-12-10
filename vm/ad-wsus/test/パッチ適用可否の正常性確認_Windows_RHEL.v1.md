# パッチ適用可否の正常性確認

## Windows

### WSUS サーバ

サービス稼働・配信・同期・容量の 4 点で確認

- 確認観点
  - サービス稼働：WSUS 本体／IIS／DB（WID）が Running で、IIS の `WsusPool` が Started であること（`WsusPool` はメモリ上限で停止しやすい）
  - 配信：8530／8531 で待ち受けており、ローカルから `wuident.cab` を取得できること（クライアント確認と同じ観点をサーバ側で切り分け）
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

# 対象クライアントの登録・最終報告日時（LastReportedStatusTime が新しいこと）
Get-WsusComputer -NameIncludes '<対象ホスト名>' | Select-Object FullDomainName, IPAddress, LastSyncTime, LastReportedStatusTime
```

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

```bash
# 公開ディレクトリ（環境に合わせて変更）
# ※ 現状の値は未確認。災対yum手順では DocumentRoot が /repo のため、/repo の可能性あり
# ※ httpd の DocumentRoot／Alias を見れば特定できる
#    sudo httpd -S 2>/dev/null | grep -i documentroot
#    sudo grep -RinE '^\s*(DocumentRoot|Alias)' /etc/httpd/conf/httpd.conf /etc/httpd/conf.d/
REPO_ROOT=/var/www/html/repos
REPO_ROOT=/var/www/html/mirror

# httpd 稼働確認（active であること）
systemctl is-active httpd

# 待受ポート確認
ss -lnt | grep -E ':(80|443)\s'

# firewalld 許可確認（http / https が含まれること）
sudo firewall-cmd --list-services

# リポジトリ一覧と最終更新日時（8.8 用／10.2 用がそれぞれあること）
find $REPO_ROOT -path '*/repodata/repomd.xml' -exec ls -l --time-style=long-iso {} \;

# SELinux コンテキスト（httpd_sys_content_t であること）
ls -Zd $REPO_ROOT

# ローカルからの配信確認（"200 OK" であること）
# ※ 上記 find 結果の先頭 /var/www/html を http://localhost に置き換えた URL を指定
#    例）find 結果：/var/www/html/repos/rhel8/BaseOS/repodata/repomd.xml
#        → curl -sI http://localhost/repos/rhel8/BaseOS/repodata/repomd.xml | head -1
curl -sI http://localhost/repos/<リポジトリパス>/repodata/repomd.xml | head -1

# 空き容量
df -h $REPO_ROOT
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
```
