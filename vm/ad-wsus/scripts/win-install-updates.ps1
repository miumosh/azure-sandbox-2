# ============================================================================
# Windows: WSUS で承認済みの更新をダウンロード + インストールする (再起動はしない)
#   GUI の「更新プログラムのチェック」と同じ処理を Run Command から行うためのもの
# ============================================================================
$ErrorActionPreference = 'Stop'
$session = New-Object -ComObject Microsoft.Update.Session
$result = $session.CreateUpdateSearcher().Search("IsInstalled=0 and IsHidden=0")
if ($result.Updates.Count -eq 0) { Write-Output "$env:COMPUTERNAME : nothing to install"; return }

$coll = New-Object -ComObject Microsoft.Update.UpdateColl
$result.Updates | ForEach-Object { $_.AcceptEula(); [void]$coll.Add($_) }

$dl = $session.CreateUpdateDownloader(); $dl.Updates = $coll
$d = $dl.Download()
Write-Output "download: ResultCode=$($d.ResultCode)"   # 2 = Succeeded

$inst = $session.CreateUpdateInstaller(); $inst.Updates = $coll
$r = $inst.Install()
Write-Output "install : ResultCode=$($r.ResultCode) RebootRequired=$($r.RebootRequired)"
for ($i = 0; $i -lt $coll.Count; $i++) {
  Write-Output ("  [{0}] {1}" -f $r.GetUpdateResult($i).ResultCode, $coll.Item($i).Title)
}
