$ErrorActionPreference='Stop'
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$base=Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $base 'ピッとフロー共通.ps1')
if (-not ('PitFlowWindow.Native' -as [type])) {
 Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace PitFlowWindow {
 public static class Native {
  [DllImport("kernel32.dll")] public static extern IntPtr GetConsoleWindow();
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr hwnd, int command);
 }
}
'@
}
$consoleHandle=[PitFlowWindow.Native]::GetConsoleWindow()
if($consoleHandle -ne [IntPtr]::Zero){[void][PitFlowWindow.Native]::ShowWindow($consoleHandle,0)}
# PC/SC reader presence is independent of UID/APDU read success.
if (-not ('PitFlowPresence.Native' -as [type])) {
 Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace PitFlowPresence {
 public static class Native {
  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
  public struct ReaderState {
   [MarshalAs(UnmanagedType.LPWStr)] public string szReader;
   public IntPtr pvUserData;
   public uint dwCurrentState;
   public uint dwEventState;
   public uint cbAtr;
   [MarshalAs(UnmanagedType.ByValArray, SizeConst=36)] public byte[] rgbAtr;
  }
  [DllImport("winscard.dll", EntryPoint="SCardGetStatusChangeW", CharSet=CharSet.Unicode, ExactSpelling=true)]
  public static extern int SCardGetStatusChange(IntPtr context, uint timeout, [In, Out] ReaderState[] states, uint count);
 }
}
'@
}
function Test-CardPhysicallyAbsent([IntPtr]$Context,[string]$Reader) {
 $state=New-Object PitFlowPresence.Native+ReaderState
 $state.szReader=$Reader
 $state.pvUserData=[IntPtr]::Zero
 $state.dwCurrentState=0 # SCARD_STATE_UNAWARE: request current state
 $state.rgbAtr=New-Object byte[] 36
 $states=[PitFlowPresence.Native+ReaderState[]]@($state)
 $rc=[PitFlowPresence.Native]::SCardGetStatusChange($Context,0,$states,1)
 if($rc -ne 0){throw ('カード状態取得失敗: 0x{0:X8}' -f ([uint32]$rc))}
 $flags=$states[0].dwEventState
 # 0x10=SCARD_STATE_EMPTY; 0x20=SCARD_STATE_PRESENT
 # Unsupported/unknown/unavailable states must never be treated as removed.
 return ((($flags -band 0x10) -ne 0) -and (($flags -band 0x20) -eq 0) -and (($flags -band 0x000C) -eq 0))
}
$mutex=New-Object Threading.Mutex($false,'Local\PitFlow_Monitor')
$owned=$false
$script:ctx=[IntPtr]::Zero
$script:last=$null
$script:registrationProcess=$null
$script:tray=$null
$script:timer=$null
$script:icon=$null
$script:historyMode='Normal'
$script:releaseMisses=0
$script:resultForm=$null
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
 $historyCopy=$menu.Items.Add('カード履歴のコピー')
 $historyClear=$menu.Items.Add('カード履歴のクリア')
 [void]$menu.Items.Add((New-Object System.Windows.Forms.ToolStripSeparator))
 $quit=$menu.Items.Add('終了')
 $script:tray.ContextMenuStrip=$menu
 $script:tray.Visible=$true
 $script:setState={ param([string]$value)
  $script:state.Text='稼働状態: '+$value
  $script:tray.Text='ピッとフロー - '+$value
 }
 $script:showHistoryResult={ param([string]$message)
  if($script:resultForm -and -not $script:resultForm.IsDisposed){$script:resultForm.Close()}
  $notice=New-Object Windows.Forms.Form
  $notice.Text='ピッとフロー';$notice.Width=410;$notice.Height=135
  $notice.StartPosition='CenterScreen';$notice.FormBorderStyle='FixedDialog'
  $notice.MaximizeBox=$false;$notice.MinimizeBox=$false;$notice.TopMost=$true
  $notice.ControlBox=$false
  $label=New-Object Windows.Forms.Label
  $label.AutoSize=$false;$label.Left=15;$label.Top=17;$label.Width=370;$label.Height=65
  $label.Text=$message+"`r`nカードを離すと、この画面は閉じます。"
  $notice.Controls.Add($label)
  $script:resultForm=$notice
  $notice.Show()
 }
 $script:launchRegistration={
  try {
   if($script:registrationProcess -and -not $script:registrationProcess.HasExited){return}
   if($script:historyMode -ne 'Normal'){return}
   $script:historyMode='Register'
   & $script:setState 'カード登録中'
   $reg=Join-Path $base 'カード登録.ps1'
   $args='-NoProfile -STA -ExecutionPolicy Bypass -File "{0}" -FromTray' -f $reg
   $script:registrationProcess=Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $args -WorkingDirectory $base -WindowStyle Hidden -PassThru
  } catch {
   Write-AppLog ('カード登録起動失敗: '+$_.Exception.Message) 'ERROR'
   $script:historyMode='WaitRelease';$script:releaseMisses=0
   & $script:setState 'カード取外し待機'
  }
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
 $historyCopy.add_Click({
  if($script:historyMode -ne 'Normal'){return}
  $script:historyMode='CopyPrompt'
  & $script:setState 'カード履歴コピー案内中'
  try {
   [Windows.Forms.MessageBox]::Show('履歴を読み取るカードをカードリーダーへ置いたまま、OKを押してください。','ピッとフロー')|Out-Null
   $script:last=$null;$script:historyMode='Copy'
   & $script:setState 'カード履歴コピー待機'
  } catch {
   Write-AppLog ('カード履歴コピー案内失敗: '+$_.Exception.Message) 'ERROR'
   $script:historyMode='WaitRelease';$script:releaseMisses=0
   & $script:setState 'カード取外し待機'
  }
 })
 $historyClear.add_Click({
  if($script:historyMode -ne 'Normal'){return}
  $script:historyMode='ClearPrompt'
  & $script:setState 'カード履歴クリア案内中'
  try {
   [Windows.Forms.MessageBox]::Show('履歴を消去するカードをカードリーダーへ置いたまま、OKを押してください。','ピッとフロー')|Out-Null
   $script:last=$null;$script:historyMode='Clear'
   & $script:setState 'カード履歴クリア待機'
  } catch {
   Write-AppLog ('カード履歴クリア案内失敗: '+$_.Exception.Message) 'ERROR'
   $script:historyMode='WaitRelease';$script:releaseMisses=0
   & $script:setState 'カード取外し待機'
  }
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
   if($script:historyMode -eq 'Register'){
    $script:historyMode='WaitRelease';$script:releaseMisses=0
    & $script:setState 'カード取外し待機'
    return
   }
  }
  if($script:historyMode -eq 'CopyPrompt' -or $script:historyMode -eq 'ClearPrompt' -or $script:historyMode -eq 'Register'){return}
  if($script:ctx -eq [IntPtr]::Zero){return}
  try {
   if($script:historyMode -eq 'WaitRelease'){
    # A temporary failure to read the UID does not prove physical removal.
    try {
     if(Test-CardPhysicallyAbsent $script:ctx $script:reader){
      $script:releaseMisses++
      if($script:releaseMisses -ge 3){
       $script:historyMode='Normal';$script:last=$null;$script:releaseMisses=0
       if($script:resultForm -and -not $script:resultForm.IsDisposed){$script:resultForm.Close();$script:resultForm=$null}
       Write-AppLog 'カード取外しを確認して監視再開'
       & $script:setState '監視中'
      }
     } else {$script:releaseMisses=0}
    } catch {
     $script:releaseMisses=0
     Write-AppLog ('カード取外し確認失敗: '+$_.Exception.Message) 'ERROR'
    }
    return
   }
   $uid=Try-GetNfcUid $script:ctx $script:reader
  if($uid -and $uid -ne $script:last){
   $script:last=$uid; Write-AppLog "UID検出: $uid"
   if($script:historyMode -eq 'Copy'){
    try {
     $history=Get-CardHistory $script:ctx $script:reader
     if([string]::IsNullOrEmpty($history)){[Windows.Forms.Clipboard]::Clear()}else{[Windows.Forms.Clipboard]::SetText($history)}
     Write-AppLog 'カード履歴をコピー'
     & $script:showHistoryResult 'カード履歴をクリップボードへコピーしました。'
    } catch {
     Write-AppLog ('カード履歴のコピー失敗: '+$_.Exception.Message) 'ERROR'
     & $script:showHistoryResult ('カード履歴の操作に失敗しました。'+$_.Exception.Message)
    } finally {$script:historyMode='WaitRelease';$script:releaseMisses=0;& $script:setState 'カード取外し待機'}
    return
   }
   if($script:historyMode -eq 'Clear'){
    try {
     $history=Get-CardHistory $script:ctx $script:reader
     if([string]::IsNullOrEmpty($history)){[Windows.Forms.Clipboard]::Clear()}else{[Windows.Forms.Clipboard]::SetText($history)}
     Clear-CardHistory $script:ctx $script:reader
     Write-AppLog 'カード履歴をクリア'
     & $script:showHistoryResult 'カード履歴を消去しました。'
    } catch {
     Write-AppLog ('カード履歴のクリア失敗: '+$_.Exception.Message) 'ERROR'
     & $script:showHistoryResult ('カード履歴の操作に失敗しました。'+$_.Exception.Message)
    } finally {$script:historyMode='WaitRelease';$script:releaseMisses=0;& $script:setState 'カード取外し待機'}
    return
   }
   $csv=Join-Path $base 'フロー登録.csv'
   try {
    $rows = @(if (Test-Path $csv) { Import-Csv -LiteralPath $csv -Encoding UTF8 })
    $matches=@($rows|Where-Object {(($_.UID-replace '\s','').ToUpperInvariant()) -eq $uid})
    if($matches.Count -eq 0){
     Write-AppLog "未登録カード: $uid"
     $reg=Join-Path $base 'カード登録.ps1'
     $args='-NoProfile -STA -ExecutionPolicy Bypass -File "{0}" -DetectedUid "{1}" -FromMonitor' -f $reg,$uid
     $script:historyMode='Register'
     & $script:setState 'カード登録中'
     try {
      $p=Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList $args -WorkingDirectory $base -WindowStyle Hidden -PassThru
      $p.WaitForExit()
     } finally {
      if($p){$p.Dispose()}
      $script:historyMode='WaitRelease';$script:releaseMisses=0
      & $script:setState 'カード取外し待機'
     }
    } elseif($matches.Count -gt 1){Write-AppLog "カード登録が重複しています: $uid" 'ERROR'
    } elseif([string]$matches[0].Enabled -ne '1'){Write-AppLog "無効カード: $uid"
    } else {
     $bat=[Environment]::ExpandEnvironmentVariables([string]$matches[0].BatPath)
     if(!(Test-Path -LiteralPath $bat -PathType Leaf)){Write-AppLog "BATが見つかりません: $bat" 'ERROR'
     } elseif([IO.Path]::GetExtension($bat) -ine '.bat'){Write-AppLog "BAT以外は実行できません: $bat" 'ERROR'
     } else {
      $pcName=[string]$env:COMPUTERNAME
      if($pcName.Length-gt 10){$pcName=$pcName.Substring(0,10)}
      $entry=('{0:yyyy-MM-dd_HH:mm:ss}_{1}' -f (Get-Date),$pcName)
      $historyWriteOk=$false
      try {Add-CardHistory $script:ctx $script:reader $entry;$historyWriteOk=$true;Write-AppLog "カード履歴書込み: $entry"}
      catch {Write-AppLog ('カード履歴の書込み失敗（フローは継続）: '+$_.Exception.Message) 'ERROR'}
      $cardRemovedEarly=$false
      if(-not $historyWriteOk){
       try {$cardRemovedEarly=Test-CardPhysicallyAbsent $script:ctx $script:reader} catch {Write-AppLog ('カード状態確認失敗: '+$_.Exception.Message) 'ERROR'}
      }

      Write-AppLog "フロー開始: $bat"
      $pi=New-Object Diagnostics.ProcessStartInfo
      $pi.FileName=$bat; $pi.Arguments=('"{0}"' -f $uid)
      $pi.WorkingDirectory=Split-Path -Parent $bat
      $pi.UseShellExecute=$true; $pi.WindowStyle=[Diagnostics.ProcessWindowStyle]::Hidden
      [void][Diagnostics.Process]::Start($pi)
      Write-AppLog 'フロー開始成功'
      if($cardRemovedEarly){
       Write-AppLog '履歴書込み前にカードが離された可能性があります。再タッチを案内' 'ERROR'
       [Windows.Forms.MessageBox]::Show('カードが離れたため履歴を書き込めませんでした。カードを再度タッチしてください。`r`nフロー起動要求は送信済みです。','ピッとフロー')|Out-Null
      }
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
 if($script:resultForm -and -not $script:resultForm.IsDisposed){$script:resultForm.Close()}
 if($script:tray){$script:tray.Visible=$false;$script:tray.Dispose()}
 if($script:icon){$script:icon.Dispose()}
 if($script:ctx -ne [IntPtr]::Zero){[void][PitFlowPcsc.Native]::SCardReleaseContext($script:ctx)}
 if($owned){$mutex.ReleaseMutex()}
 $mutex.Dispose()
 try {Write-AppLog '監視終了'} catch {}
}
