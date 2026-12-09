# ============================================================================
# Windows メンバ / WSUS: DC が応答するのを待ってドメイン参加し、30 秒後に再起動
# ============================================================================
param(
  [string]$DomainName,
  [string]$DcIp,
  [string]$JoinUser,
  [string]$JoinPassword
)
$ErrorActionPreference = 'Stop'

$cs = Get-CimInstance Win32_ComputerSystem
if ($cs.PartOfDomain -and $cs.Domain -ieq $DomainName) {
  Write-Output "ALREADY_JOINED $($cs.Domain)"
  return
}

$deadline = (Get-Date).AddMinutes(20)
while ($true) {
  try {
    Resolve-DnsName -Name $DomainName -Type A -DnsOnly -ErrorAction Stop | Out-Null
    if ((Test-NetConnection $DcIp -Port 389 -WarningAction SilentlyContinue).TcpTestSucceeded) { break }
  } catch { }
  if ((Get-Date) -gt $deadline) { throw "DC ($DcIp / $DomainName) not reachable" }
  Start-Sleep -Seconds 15
}

$cred = New-Object System.Management.Automation.PSCredential(
  "$JoinUser@$DomainName", (ConvertTo-SecureString $JoinPassword -AsPlainText -Force))
Add-Computer -DomainName $DomainName -Credential $cred -Force

shutdown.exe /r /t 30 /c "domain join" | Out-Null
Write-Output "JOINED_REBOOTING"
