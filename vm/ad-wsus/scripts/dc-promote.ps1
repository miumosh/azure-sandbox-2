# ============================================================================
# dc01: AD DS をインストールして新しいフォレストのルート DC に昇格する
#   Install-ADDSForest の自動再起動は Run Command を中断させるため、
#   -NoRebootOnCompletion で昇格し、30 秒後に自前で再起動する
# ============================================================================
param(
  [string]$DomainName,
  [string]$NetbiosName,
  [string]$SafeModePassword
)
$ErrorActionPreference = 'Stop'

if ((Get-CimInstance Win32_ComputerSystem).DomainRole -ge 4) {
  Write-Output "ALREADY_DC"
  return
}

function Restart-AndExit([string]$why) {
  shutdown.exe /r /t 15 /c "$why" | Out-Null
  Write-Output "NEEDS_REBOOT: $why"
  exit 0
}

$r = Install-WindowsFeature AD-Domain-Services, DNS, GPMC -IncludeManagementTools
if ($r.RestartNeeded -eq 'Yes') { Restart-AndExit 'feature install requires restart' }

# 初回起動直後は OS 側の保留中の再起動 (プロビジョニング / 更新) が残っていることがあり、
# その場合 Install-ADDSForest の前提チェックが "needs to be restarted" で失敗する
$pending = (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
           (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') -or
           ((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue).PendingFileRenameOperations)
if ($pending) { Restart-AndExit 'pending reboot before promotion' }

$pw = ConvertTo-SecureString $SafeModePassword -AsPlainText -Force
# 機能レベルは 2016 (WinThreshold): 後から 2022 の DC を追加しても良いように
try {
Install-ADDSForest `
  -DomainName $DomainName `
  -DomainNetbiosName $NetbiosName `
  -SafeModeAdministratorPassword $pw `
  -InstallDns `
  -ForestMode WinThreshold `
  -DomainMode WinThreshold `
  -NoRebootOnCompletion `
  -Force `
  -WarningAction SilentlyContinue | Out-Null
} catch {
  if ("$_" -match 'restart') { Restart-AndExit 'promotion prerequisite: restart' }
  throw
}

shutdown.exe /r /t 30 /c "AD DS promotion" | Out-Null
Write-Output "PROMOTED_REBOOTING"
