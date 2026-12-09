# ============================================================================
# Windows (メンバ / DC / WSUS): GPO を反映し、WSUS に対して更新を検索する
#   検索で WSUS にクライアントとして登録される。結果は WSUS で承認済みの更新のみ
# ============================================================================
$ErrorActionPreference = 'Stop'
gpupdate.exe /target:computer /force | Out-Null

$wu = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate' -ErrorAction SilentlyContinue
$au = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\WindowsUpdate\AU' -ErrorAction SilentlyContinue
Write-Output "$env:COMPUTERNAME ($((Get-CimInstance Win32_OperatingSystem).Caption))"
Write-Output "  WUServer    : $($wu.WUServer)"
Write-Output "  UseWUServer : $($au.UseWUServer)  AUOptions: $($au.AUOptions)"

# 直接インターネットに出られないこと (NSG で拒否される想定)
$direct = Test-NetConnection -ComputerName 'www.microsoft.com' -Port 443 -WarningAction SilentlyContinue
Write-Output "  direct-internet: $(if ($direct.TcpTestSucceeded) { 'REACHABLE (想定外)' } else { 'blocked' })"

try {
  $session = New-Object -ComObject Microsoft.Update.Session
  $searcher = $session.CreateUpdateSearcher()   # ServerSelection 既定 = 管理サーバ (WSUS)
  $result = $searcher.Search("IsInstalled=0 and IsHidden=0")
  Write-Output "  search      : OK, $($result.Updates.Count) approved update(s) applicable"
  $result.Updates | ForEach-Object { Write-Output "    - $($_.Title)" }
} catch {
  Write-Output "  search      : FAILED $($_.Exception.Message)"
}
