# ============================================================================
# dc01: 昇格後の設定
#   - DNS フォワーダーを Azure DNS (168.63.129.16) に向ける
#   - WSUS クライアント設定の GPO を作成してドメインルートにリンク
# Run Command は SYSTEM で動くが、DC 上の SYSTEM は AD / SYSVOL に書き込める
# ============================================================================
param(
  [string]$WsusUrl   # 例: http://wsus01.corp.sandbox.test:8530
)
$ErrorActionPreference = 'Stop'

Set-DnsServerForwarder -IPAddress 168.63.129.16 -UseRootHint $false

Import-Module GroupPolicy
$name = 'WSUS Client Settings'
if (-not (Get-GPO -Name $name -ErrorAction SilentlyContinue)) {
  New-GPO -Name $name -Comment 'managed by ad-wsus/scripts/dc-post.ps1' | Out-Null
}

$wu = 'HKLM\Software\Policies\Microsoft\Windows\WindowsUpdate'
$au = "$wu\AU"
$values = @(
  @{ Key = $wu; Name = 'WUServer';                               Type = 'String'; Value = $WsusUrl }
  @{ Key = $wu; Name = 'WUStatusServer';                         Type = 'String'; Value = $WsusUrl }
  @{ Key = $wu; Name = 'DoNotConnectToWindowsUpdateInternetLocations'; Type = 'DWord'; Value = 1 }
  # 2022 / 2025: 更新の種類ごとのソースを WSUS (1) に固定
  @{ Key = $wu; Name = 'SetPolicyDrivenUpdateSourceForQualityUpdates';  Type = 'DWord'; Value = 1 }
  @{ Key = $wu; Name = 'SetPolicyDrivenUpdateSourceForFeatureUpdates';  Type = 'DWord'; Value = 1 }
  @{ Key = $wu; Name = 'SetPolicyDrivenUpdateSourceForDriverUpdates';   Type = 'DWord'; Value = 1 }
  @{ Key = $wu; Name = 'SetPolicyDrivenUpdateSourceForOtherUpdates';    Type = 'DWord'; Value = 1 }
  @{ Key = $au; Name = 'UseWUServer';                            Type = 'DWord'; Value = 1 }
  @{ Key = $au; Name = 'NoAutoUpdate';                           Type = 'DWord'; Value = 0 }
  # 3 = 自動ダウンロードしてインストールは通知 (検証環境なので勝手に再起動させない)
  @{ Key = $au; Name = 'AUOptions';                              Type = 'DWord'; Value = 3 }
  @{ Key = $au; Name = 'NoAutoRebootWithLoggedOnUsers';          Type = 'DWord'; Value = 1 }
  @{ Key = $au; Name = 'DetectionFrequencyEnabled';              Type = 'DWord'; Value = 1 }
  @{ Key = $au; Name = 'DetectionFrequency';                     Type = 'DWord'; Value = 1 }
)
foreach ($v in $values) {
  Set-GPRegistryValue -Name $name -Key $v.Key -ValueName $v.Name -Type $v.Type -Value $v.Value | Out-Null
}

$domainDn = (Get-ADDomain).DistinguishedName
$linked = (Get-GPInheritance -Target $domainDn).GpoLinks | Where-Object DisplayName -eq $name
if (-not $linked) { New-GPLink -Name $name -Target $domainDn | Out-Null }

Write-Output "DNS forwarder: $((Get-DnsServerForwarder).IPAddress -join ',')"
Write-Output "GPO '$name' linked to $domainDn (WUServer=$WsusUrl)"
Write-Output "DONE"
