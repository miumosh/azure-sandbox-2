# ============================================================================
# wsus01: クライアントが「必要」と報告した更新だけを All Computers に承認する
#   (全件承認するとコンテンツを大量に落とすため、実際に必要なものに絞る)
#   承認後、WSUS が Squid 経由でコンテンツをダウンロードする
# ============================================================================
param([string]$Classification = 'Security')   # Security / Critical / All など (Get-WsusUpdate の値)
$ErrorActionPreference = 'Stop'

$targets = Get-WsusUpdate -Classification $Classification -Approval Unapproved -Status FailedOrNeeded
$targets | Approve-WsusUpdate -Action Install -TargetGroupName 'All Computers'
$targets | ForEach-Object { Write-Output "approved: $($_.Update.Title)" }
Write-Output "APPROVED $(@($targets).Count)"
