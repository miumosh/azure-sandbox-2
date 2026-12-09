# ドメイン参加後の再起動が終わり、DC とのセキュアチャネルが張れているか
param([string]$DomainName)
try {
  $cs = Get-CimInstance Win32_ComputerSystem
  if (-not ($cs.PartOfDomain -and $cs.Domain -ieq $DomainName)) { throw "not joined (domain=$($cs.Domain))" }
  if (-not (Test-ComputerSecureChannel)) { throw "secure channel broken" }
  Write-Output "READY $env:COMPUTERNAME.$($cs.Domain)"
} catch {
  Write-Output "NOT_READY: $_"
}
