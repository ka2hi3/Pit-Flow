$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Windows.Forms
try {
 $src=Split-Path -Parent $MyInvocation.MyCommand.Path
 $dst=Join-Path $env:LOCALAPPDATA 'ピッとフロー'
 if([IO.Path]::GetFullPath($src).TrimEnd('\') -eq [IO.Path]::GetFullPath($dst).TrimEnd('\')){throw '展開フォルダーとインストール先が同じです。別の場所へ展開して実行してください。'}
 New-Item -Path $dst -ItemType Directory -Force|Out-Null
 Get-ChildItem -LiteralPath $src -File|Unblock-File -ErrorAction SilentlyContinue
 Get-CimInstance Win32_Process -Filter "Name='powershell.exe'"|Where-Object {$_.CommandLine-like'*ピッとフロー監視.ps1*' -and $_.ProcessId-ne$PID}|ForEach-Object {Stop-Process $_.ProcessId -Force -ErrorAction SilentlyContinue}
 $copyNames=@('ピッとフロー共通.ps1','ピッとフロー監視.ps1','カード登録.ps1','フロー登録.csv','ピッとフロー マニュアル.html','ピッとフロー.ico')
 foreach($name in $copyNames){
  $from=Join-Path $src $name; $to=Join-Path $dst $name
  if($name-eq'フロー登録.csv' -and (Test-Path -LiteralPath $to)){continue}
  Copy-Item -LiteralPath $from -Destination $to -Force
 }
 Get-ChildItem -LiteralPath $dst -File|Unblock-File -ErrorAction SilentlyContinue
 $desktop=[Environment]::GetFolderPath('Desktop')
 @('ピッとフロー 動作確認用.bat','ピッとフロー - カード登録.lnk','ピッとフロー - マニュアル.lnk')|ForEach-Object {Remove-Item -LiteralPath (Join-Path $desktop $_) -Force -ErrorAction SilentlyContinue}
 $ws=New-Object -ComObject WScript.Shell
 $ps="$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
 $startup=[Environment]::GetFolderPath('Startup')
 $s=$ws.CreateShortcut((Join-Path $startup 'ピッとフロー監視.lnk')); $s.TargetPath=$ps; $s.Arguments=('-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f (Join-Path $dst 'ピッとフロー監視.ps1')); $s.WorkingDirectory=$dst; $s.Save()
 . (Join-Path $dst 'ピッとフロー共通.ps1'); Start-AppMonitor
 $setupOk=$true
} catch {
 [Windows.Forms.MessageBox]::Show($_.Exception.Message,'セットアップに失敗しました',[Windows.Forms.MessageBoxButtons]::OK,[Windows.Forms.MessageBoxIcon]::Error)|Out-Null
 exit 1
}
if($setupOk){
 [Windows.Forms.MessageBox]::Show("セットアップが完了しました。`r`n未登録カードをタッチすると登録画面が表示されます。`r`n展開フォルダー全体はこの後、自動的に削除されます。",'ピッとフロー')|Out-Null
 $installRoot=Split-Path -Parent $src
 $expected=Join-Path $installRoot 'インストール用データ'
 if((Split-Path -Leaf $installRoot) -ne 'ピッとフロー' -or ([IO.Path]::GetFullPath($src).TrimEnd('\') -ine [IO.Path]::GetFullPath($expected).TrimEnd('\'))) {
  [Windows.Forms.MessageBox]::Show('想定外のフォルダー構成のため自動削除を省略しました。','ピッとフロー')|Out-Null
 } else {
  $cleanup=Join-Path $env:TEMP ('PitFlowCleanup_'+[guid]::NewGuid().ToString('N')+'.ps1')
  $escaped=$installRoot.Replace("'","''")
  $cleanupLines=@(
   'param([int]$SetupPid)'
   '$log = Join-Path $env:TEMP ''PitFlowCleanup.log'''
   "`$target = '$escaped'"
   'Add-Content -LiteralPath $log -Encoding UTF8 -Value ("削除開始: " + $target)'
   'try { Wait-Process -Id $SetupPid -Timeout 90 -ErrorAction SilentlyContinue } catch {}'
   'Start-Sleep -Seconds 2'
   '$deleted = $false'
   'for ($i=1; $i -le 30; $i++) {'
   '  try {'
   '    if (Test-Path -LiteralPath $target) { Remove-Item -LiteralPath $target -Recurse -Force -ErrorAction Stop }'
   '    if (-not (Test-Path -LiteralPath $target)) { $deleted = $true; break }'
   '  } catch { Add-Content -LiteralPath $log -Encoding UTF8 -Value ("試行{0}: {1}" -f $i,$_.Exception.Message) }'
   '  Start-Sleep -Seconds 2'
   '}'
   'if ($deleted) { Add-Content -LiteralPath $log -Encoding UTF8 -Value "自動削除成功" } else { Add-Content -LiteralPath $log -Encoding UTF8 -Value "自動削除失敗" }'
   'Remove-Item -LiteralPath $MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue'
  )
  $cleanupLines|Set-Content -LiteralPath $cleanup -Encoding UTF8
  Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList ('-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}" -SetupPid {1}' -f $cleanup,$PID) -WorkingDirectory $env:TEMP -WindowStyle Hidden
 }
}
