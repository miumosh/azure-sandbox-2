# ============================================================================
# wsus01: OS 標準の WSUS 役割 (WID = Windows Internal Database) を入れて初期設定する
#   - データディスク (LUN0) を W: にしてコンテンツを W:\WSUS に置く
#   - 上流は Microsoft Update、Yum サーバの Squid をプロキシとして使う
#   - 言語は英語 + 日本語のみ
# ============================================================================
param(
  [string]$ProxyHost,
  [int]$ProxyPort = 3128,
  [string]$ContentDrive = 'W'
)
$ErrorActionPreference = 'Stop'

# --- データディスク ---------------------------------------------------------
if (-not (Get-Volume -DriveLetter $ContentDrive -ErrorAction SilentlyContinue)) {
  $disk = Get-Disk | Where-Object PartitionStyle -eq 'RAW' | Select-Object -First 1
  if (-not $disk) { throw "RAW data disk not found" }
  $disk | Initialize-Disk -PartitionStyle GPT -PassThru |
    New-Partition -DriveLetter $ContentDrive -UseMaximumSize |
    Format-Volume -FileSystem NTFS -NewFileSystemLabel 'WSUS' -Confirm:$false | Out-Null
}
$content = "${ContentDrive}:\WSUS"
New-Item -ItemType Directory -Path $content -Force | Out-Null

# --- 役割 + postinstall -----------------------------------------------------
Install-WindowsFeature UpdateServices-WidDB, UpdateServices-Services -IncludeManagementTools | Out-Null

$setupKey = 'HKLM:\SOFTWARE\Microsoft\Update Services\Server\Setup'
# 役割インストール直後から ContentDir には既定値が入っているので、postinstall 済みかは
# IIS の "WSUS Administration" サイト (postinstall が作る) の有無で判断する
Import-Module WebAdministration
if (-not (Get-Website -Name 'WSUS Administration' -ErrorAction SilentlyContinue)) {
  & "$env:ProgramFiles\Update Services\Tools\wsusutil.exe" postinstall "CONTENT_DIR=$content" | Out-Null
  if ($LASTEXITCODE -ne 0) { throw "wsusutil postinstall failed ($LASTEXITCODE)" }
}

# --- 上流 / プロキシ / 言語 -------------------------------------------------
$wsus = Get-WsusServer
Set-WsusServerSynchronization -SyncFromMU | Out-Null

$c = $wsus.GetConfiguration()
$c.UseProxy = $true
$c.ProxyName = $ProxyHost
$c.ProxyServerPort = $ProxyPort
$c.AnonymousProxyAccess = $true
$c.AllUpdateLanguagesEnabled = $false
$langs = New-Object System.Collections.Specialized.StringCollection
'en', 'ja' | ForEach-Object { [void]$langs.Add($_) }
$c.SetEnabledUpdateLanguages($langs)
$c.Save()

# --- IIS (WsusPool) のよくある詰まりどころを緩める ---------------------------
Import-Module WebAdministration
Set-ItemProperty IIS:\AppPools\WsusPool -Name queueLength -Value 2000
Set-ItemProperty IIS:\AppPools\WsusPool -Name recycling.periodicRestart.privateMemory -Value 0

# --- クライアントからの 8530 ------------------------------------------------
if (-not (Get-NetFirewallRule -Name 'WSUS-HTTP-8530' -ErrorAction SilentlyContinue)) {
  New-NetFirewallRule -Name 'WSUS-HTTP-8530' -DisplayName 'WSUS HTTP 8530' -Direction Inbound `
    -Protocol TCP -LocalPort 8530 -Action Allow -Profile Any | Out-Null
}

$c = $wsus.GetConfiguration()
Write-Output "ContentDir : $((Get-ItemProperty $setupKey).ContentDir)"
Write-Output "Proxy      : $($c.ProxyName):$($c.ProxyServerPort) (UseProxy=$($c.UseProxy))"
Write-Output "Languages  : $($c.GetEnabledUpdateLanguages() -join ',')"
Write-Output "DONE"
