# dc01: 昇格後の再起動が終わり、AD / DNS が応答するか
$ErrorActionPreference = 'Stop'
try {
  $down = Get-Service NTDS, DNS, ADWS, Netlogon | Where-Object Status -ne 'Running'
  if ($down) { throw "not running: $($down.Name -join ',')" }
  $d = Get-ADDomain
  Write-Output "READY $($d.DNSRoot) ($($d.NetBIOSName))"
} catch {
  Write-Output "NOT_READY: $_"
}
