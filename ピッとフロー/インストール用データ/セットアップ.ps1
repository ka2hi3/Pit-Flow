$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Windows.Forms
try {
 $src=Split-Path -Parent $MyInvocation.MyCommand.Path
 $dst=Join-Path $env:LOCALAPPDATA 'ピッとフロー'
 if([IO.Path]::GetFullPath($src).TrimEnd('\') -eq [IO.Path]::GetFullPath($dst).TrimEnd('\')){throw '展開フォルダーとインストール先が同じです。別の場所へ展開して実行してください。'}
 New-Item -Path $dst -ItemType Directory -Force|Out-Null
 Get-ChildItem -LiteralPath $src -File|Unblock-File -ErrorAction SilentlyContinue
 Get-CimInstance Win32_Process -Filter "Name='powershell.exe'"|Where-Object {$_.CommandLine-like'*ピッとフロー監視.ps1*' -and $_.ProcessId-ne$PID}|ForEach-Object {Stop-Process $_.ProcessId -Force -ErrorAction SilentlyContinue}
 $copyNames=@('ピッとフロー共通.ps1','ピッとフロー監視.ps1','カード登録.ps1','フロー登録.csv','README.txt','ピッとフロー マニュアル.html')
 foreach($name in $copyNames){
  $from=Join-Path $src $name; $to=Join-Path $dst $name
  if($name-eq'フロー登録.csv' -and (Test-Path -LiteralPath $to)){continue}
  Copy-Item -LiteralPath $from -Destination $to -Force
 }
 Get-ChildItem -LiteralPath $dst -File|Unblock-File -ErrorAction SilentlyContinue
 $desktop=[Environment]::GetFolderPath('Desktop')
 Copy-Item -LiteralPath (Join-Path $src '動作確認用.bat') -Destination (Join-Path $desktop 'ピッとフロー 動作確認用.bat') -Force
 $ws=New-Object -ComObject WScript.Shell
 $ps="$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
 $startup=[Environment]::GetFolderPath('Startup')
 $s=$ws.CreateShortcut((Join-Path $startup 'ピッとフロー監視.lnk')); $s.TargetPath=$ps; $s.Arguments=('-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f (Join-Path $dst 'ピッとフロー監視.ps1')); $s.WorkingDirectory=$dst; $s.Save()
 $s=$ws.CreateShortcut((Join-Path $desktop 'ピッとフロー - カード登録.lnk')); $s.TargetPath=$ps; $s.Arguments=('-NoProfile -STA -ExecutionPolicy Bypass -File "{0}"' -f (Join-Path $dst 'カード登録.ps1')); $s.WorkingDirectory=$dst; $s.Save()
 $s=$ws.CreateShortcut((Join-Path $desktop 'ピッとフロー - マニュアル.lnk')); $s.TargetPath=(Join-Path $dst 'ピッとフロー マニュアル.html'); $s.WorkingDirectory=$dst; $s.Save()
 . (Join-Path $dst 'ピッとフロー共通.ps1'); Start-AppMonitor
 $setupOk=$true
} catch {
 [Windows.Forms.MessageBox]::Show($_.Exception.Message,'セットアップに失敗しました',[Windows.Forms.MessageBoxButtons]::OK,[Windows.Forms.MessageBoxIcon]::Error)|Out-Null
 exit 1
}
if($setupOk){
 [Windows.Forms.MessageBox]::Show("セットアップが完了しました。`r`n未登録カードをタッチすると登録画面が表示されます。`r`n「インストール用データ」フォルダーはこの後、自動的に削除されます。",'ピッとフロー')|Out-Null
 $cleanup=Join-Path $env:TEMP ('PitFlowCleanup_'+[guid]::NewGuid().ToString('N')+'.ps1')
 $escaped=$src.Replace("'","''")
 @("Start-Sleep -Seconds 4","Remove-Item -LiteralPath '$escaped' -Recurse -Force -ErrorAction SilentlyContinue","Remove-Item -LiteralPath `$MyInvocation.MyCommand.Path -Force -ErrorAction SilentlyContinue")|Set-Content -LiteralPath $cleanup -Encoding UTF8
 Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList ('-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f $cleanup) -WindowStyle Hidden
}
