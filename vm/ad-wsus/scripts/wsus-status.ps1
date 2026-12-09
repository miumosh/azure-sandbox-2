# wsus01: 同期状況 / 登録クライアント / 承認状況の確認
$ErrorActionPreference = 'Stop'
$wsus = Get-WsusServer
$sub = $wsus.GetSubscription()
$last = $sub.GetLastSynchronizationInfo()

Write-Output "Sync status : $($sub.GetSynchronizationStatus())"
if ($sub.GetSynchronizationStatus() -ne 'NotProcessing') {
  $p = $sub.GetSynchronizationProgress()
  Write-Output "  progress  : $($p.ProcessedItems) / $($p.TotalItems) ($($p.Phase))"
}
Write-Output "Last sync   : $($last.StartTime.ToLocalTime()) $($last.Result) $($last.Error)"

$scope = New-Object Microsoft.UpdateServices.Administration.UpdateScope
Write-Output "Updates     : total=$($wsus.GetUpdateCount($scope))"
$scope.ApprovedStates = [Microsoft.UpdateServices.Administration.ApprovedStates]::LatestRevisionApproved
Write-Output "  approved  : $($wsus.GetUpdateCount($scope))"

Write-Output "Computers:"
$wsus.GetComputerTargets() | ForEach-Object {
  $s = $_.GetUpdateInstallationSummary()
  "  {0,-32} {1,-15} lastReport={2} needed={3} installed={4} failed={5}" -f `
    $_.FullDomainName, $_.IPAddress, $_.LastReportedStatusTime.ToLocalTime(),
    ($s.NotInstalledCount + $s.DownloadedCount), $s.InstalledCount, $s.FailedCount
}
