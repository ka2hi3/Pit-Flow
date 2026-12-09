$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$base=Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $base 'ピッとフロー共通.ps1')
$mutex=New-Object Threading.Mutex($false,'Local\PitFlow_Monitor')
$owned=$false
$script:ctx=[IntPtr]::Zero
$script:last=$null
$script:registrationProcess=$null
$script:tray=$null
$script:timer=$null
$script:icon=$null
try {
 $owned=$mutex.WaitOne(0,$false)
 if(!$owned){exit}
 $script:tray=New-Object System.Windows.Forms.NotifyIcon
 $iconPath=Join-Path $base 'ピッとフロー.ico'
 $script:icon=New-Object System.Drawing.Icon -ArgumentList $iconPath
 $script:tray.Icon=$script:icon
 $script:tray.Text='ピッとフロー - 起動中'
 $menu=New-Object System.Windows.Forms.ContextMenuStrip
 $script:state=$menu.Items.Add('稼働状態: 起動中')
 $script:state.Enabled=$false
 [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
 $register=$menu.Items.Add('カード登録')
 $edit=$menu.Items.Add('登録リスト編集 (CSV)')
 $manual=$menu.Items.Add('マニュアル起動')
 [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
 $quit=$menu.Items.Add('終了')
 $script:tray.ContextMenuStrip=$menu
 $script:tray.Visible=$true
 $script:setState={ param([string]$value)
  $script:state.Text='稼働状態: '+$value
  $script:tray.Text='ピッとフロー - '+$value
 }
 $script:launchRegistration={
  try {
   if($script:registrationProcess -and -not $script:registrationProcess.HasExited){return}
   $reg=Join-Path $base 'カード登録.ps1'
   $args='-NoProfile -STA -ExecutionPolicy Bypass -File "{0}" -FromTray' -f $reg
   $script:registrationProcess=Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $args -WorkingDirectory $base -PassThru
  } catch { Write-AppLog ('カード登録起動失敗: '+$_.Exception.Message) 'ERROR' }
 }
 $register.add_Click($script:launchRegistration)
 $edit.add_Click({
  try { Start-Process -FilePath (Join-Path $base 'フロー登録.csv') }
  catch { [Windows.Forms.MessageBox]::Show($_.Exception.Message,'登録リスト編集')|Out-Null }
 })
 $manual.add_Click({
  try { Start-Process -FilePath (Join-Path $base 'ピッとフロー マニュアル.html') }
  catch { [Windows.Forms.MessageBox]::Show($_.Exception.Message,'マニュアル起動')|Out-Null }
 })
 $quit.add_Click({[Windows.Forms.Application]::ExitThread()})
 $script:tray.add_DoubleClick({$script:tray.ContextMenuStrip.Show([Windows.Forms.Cursor]::Position)})
 Write-AppLog '監視開始 (タスクトレイ)'
 try {
  $script:ctx=Open-Pcsc
  $script:reader=Select-NfcReader $script:ctx
  Write-AppLog "使用リーダー: $script:reader"
  & $script:setState '監視中'
 } catch {
  Write-AppLog ('リーダー初期化失敗: '+$_.Exception.Message) 'ERROR'
  & $script:setState 'エラー (リーダー未接続)'
 }
 $script:timer=New-Object System.Windows.Forms.Timer
 $script:timer.Interval=400
 $script:timer.add_Tick({
  if($script:registrationProcess){
   if(-not $script:registrationProcess.HasExited){return}
   $script:registrationProcess.Dispose()
   $script:registrationProcess=$null
  }
  if($script:ctx -eq [IntPtr]::Zero){return}
  try {
  $uid=Try-GetNfcUid $script:ctx $script:reader
  if($uid -and $uid -ne $script:last){
   $script:last=$uid; Write-AppLog "UID検出: $uid"
   $csv=Join-Path $base 'フロー登録.csv'
   try {
    $rows = @(if (Test-Path $csv) { Import-Csv -LiteralPath $csv -Encoding UTF8 })
    $matches=@($rows|Where-Object {(($_.UID-replace '\s','').ToUpperInvariant()) -eq $uid})
    if($matches.Count -eq 0){
     Write-AppLog "未登録カード: $uid"
     $reg=Join-Path $base 'カード登録.ps1'
     $args='-NoProfile -STA -ExecutionPolicy Bypass -File "{0}" -DetectedUid "{1}" -FromMonitor' -f $reg,$uid
     $p=Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $args -WorkingDirectory $base -PassThru
     $p.WaitForExit()
    } elseif($matches.Count -gt 1){Write-AppLog "カード登録が重複しています: $uid" 'ERROR'
    } elseif([string]$matches[0].Enabled -ne '1'){Write-AppLog "無効カード: $uid"
    } else {
     $bat=[Environment]::ExpandEnvironmentVariables([string]$matches[0].BatPath)
     if(!(Test-Path -LiteralPath $bat -PathType Leaf)){Write-AppLog "BATが見つかりません: $bat" 'ERROR'
     } elseif([IO.Path]::GetExtension($bat) -ine '.bat'){Write-AppLog "BAT以外は実行できません: $bat" 'ERROR'
     } else {
      Write-AppLog "フロー開始: $bat"
      $pi=New-Object Diagnostics.ProcessStartInfo
      $pi.FileName=$bat; $pi.Arguments=('"{0}"' -f $uid)
      $pi.WorkingDirectory=Split-Path -Parent $bat
      $pi.UseShellExecute=$true; $pi.WindowStyle=[Diagnostics.ProcessWindowStyle]::Hidden
      [void][Diagnostics.Process]::Start($pi)
      Write-AppLog 'フロー開始成功'
     }
    }
   } catch {Write-AppLog ("実行処理に失敗しました: "+$_.Exception.Message) 'ERROR'}
  } elseif(!$uid){$script:last=$null}
  } catch {
   Write-AppLog ('監視処理エラー: '+$_.Exception.Message) 'ERROR'
   & $script:setState 'エラー (ログ確認)'
  }
 })
 $script:timer.Start()
 [Windows.Forms.Application]::Run()
} catch {
 try { Write-AppLog ('監視起動失敗: '+$_.Exception.Message) 'ERROR' } catch {}
 [Windows.Forms.MessageBox]::Show($_.Exception.Message,'ピッとフロー監視エラー')|Out-Null
} finally {
 if($script:timer){$script:timer.Stop();$script:timer.Dispose()}
 if($script:tray){$script:tray.Visible=$false;$script:tray.Dispose()}
 if($script:icon){$script:icon.Dispose()}
 if($script:ctx -ne [IntPtr]::Zero){[void][PitFlowPcsc.Native]::SCardReleaseContext($script:ctx)}
 if($owned){$mutex.ReleaseMutex()}
 $mutex.Dispose()
 try {Write-AppLog '監視終了'} catch {}
}
