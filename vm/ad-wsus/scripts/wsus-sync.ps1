# ============================================================================
# wsus01: 製品 / 分類を設定して同期を開始する
#   1. 製品一覧がまだ無ければカテゴリだけの同期を実行して完了を待つ (5〜20 分程度)
#   2. 製品 (既定: Windows Server 2022 = 21H2 / 2025 = 24H2) と分類を設定
#   3. 本同期を開始 (完了は待たない。wsus-status.ps1 で確認)
# 自動同期スケジュールは設定しない (同期は手動 / setup.sh sync で行う)
# ============================================================================
param(
  [string]$ProductPattern = '^Microsoft Server Operating System-(21H2|24H2)$',
  [string]$Classifications = 'Critical Updates,Security Updates,Update Rollups,Updates',
  [int]$TimeoutMinutes = 75
)
$ErrorActionPreference = 'Stop'

$wsus = Get-WsusServer
$sub = $wsus.GetSubscription()

function Wait-Sync {
  $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
  while ($sub.GetSynchronizationStatus() -ne 'NotProcessing') {
    if ((Get-Date) -gt $deadline) { throw "synchronization timed out" }
    Start-Sleep -Seconds 30
  }
  $last = $sub.GetLastSynchronizationInfo()
  if ($last.Result -ne 'Succeeded') {
    throw "synchronization $($last.Result): $($last.Error) $($last.ErrorText)"
  }
}

function Get-Products {
  @($wsus.GetUpdateCategories() | Where-Object { $_.Type -eq 'Product' -and $_.Title -match $ProductPattern })
}

if ($sub.GetSynchronizationStatus() -ne 'NotProcessing') { Wait-Sync }

$products = Get-Products
if ($products.Count -eq 0) {
  Write-Output "category-only sync ..."
  $sub.StartSynchronizationForCategoryOnly()
  Start-Sleep -Seconds 10
  Wait-Sync
  $products = Get-Products
  if ($products.Count -eq 0) { throw "no product matched '$ProductPattern'" }
}

$cats = New-Object Microsoft.UpdateServices.Administration.UpdateCategoryCollection
$products | ForEach-Object { [void]$cats.Add($_) }
$sub.SetUpdateCategories($cats)

$wanted = $Classifications -split ',' | ForEach-Object { $_.Trim() }
$cls = New-Object Microsoft.UpdateServices.Administration.UpdateClassificationCollection
$wsus.GetUpdateClassifications() | Where-Object { $wanted -contains $_.Title } | ForEach-Object { [void]$cls.Add($_) }
$sub.SetUpdateClassifications($cls)

$sub.SynchronizeAutomatically = $false
$sub.Save()

$sub.StartSynchronization()
Write-Output "Products        : $(($products | ForEach-Object Title) -join ' / ')"
Write-Output "Classifications : $(($cls | ForEach-Object Title) -join ' / ')"
Write-Output "SYNC_STARTED"
