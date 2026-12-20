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
$script:errorPromptPending=$false
$script:resultForm=$null
$script:promptForm=$null
$script:retryUid=$null
$script:retryEntry=$null
$script:retryBat=$null
$script:acceptedTimer=$null
$script:acceptedForm=$null
$script:tickBusy=$false
# Reader auto-recovery: retry every 5 seconds without blocking the tray UI.
$script:nextReaderRetry=[datetime]::MinValue
$script:readerErrorLogged=$false
$script:readerHealthCheck=[datetime]::MinValue
function Reset-PitFlowReader {
 if($script:ctx -ne [IntPtr]::Zero){
  try{[void][PitFlowPcsc.Native]::SCardReleaseContext($script:ctx)}catch{}
 }
 $script:ctx=[IntPtr]::Zero
 $script:reader=$null
 $script:last=$null
}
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
  $label.Text=$message+"`r`nリーダーに置いたカードを取ってください。"
  $notice.Controls.Add($label)
  $script:resultForm=$notice
  $notice.Show()
 }
 $script:showPrompt={ param([string]$message)
  if($script:promptForm -and -not $script:promptForm.IsDisposed){$script:promptForm.Close()}
  $f=New-Object Windows.Forms.Form
  $f.Text='ピッとフロー';$f.Width=440;$f.Height=135
  $f.StartPosition='CenterScreen';$f.FormBorderStyle='FixedDialog'
  $f.MaximizeBox=$false;$f.MinimizeBox=$false;$f.TopMost=$true;$f.ControlBox=$false
  $l=New-Object Windows.Forms.Label
  $l.Left=15;$l.Top=18;$l.Width=400;$l.Height=65
  $l.Text=$message
  $f.Controls.Add($l);$script:promptForm=$f;$f.Show()
  $f.Refresh()
 }
 $script:showRetryError={ param([string]$message)
  & $script:closePrompt
  $f=New-Object Windows.Forms.Form
  $f.Text='ピッとフロー';$f.Width=440;$f.Height=185
  $f.StartPosition='CenterScreen';$f.FormBorderStyle='FixedDialog'
  $f.MaximizeBox=$false;$f.MinimizeBox=$false;$f.TopMost=$true;$f.ControlBox=$false
  $l=New-Object Windows.Forms.Label
  $l.Left=15;$l.Top=16;$l.Width=400;$l.Height=85;$l.Text=$message
  $b=New-Object Windows.Forms.Button
  $b.Text='キャンセル';$b.Width=100;$b.Height=28;$b.Left=310;$b.Top=107
  $b.Add_Click({
    $script:errorPromptPending=$false
    & $script:closePrompt
    Write-AppLog '履歴再試行案内をキャンセル'
  })
  $f.Controls.Add($l);$f.Controls.Add($b)
  $script:promptForm=$f;$script:errorPromptPending=$true
  $f.Show()
 }
 $script:closePrompt={
  if($script:promptForm -and -not $script:promptForm.IsDisposed){$script:promptForm.Close()}
  $script:promptForm=$null
 }
 $script:showAccepted={
  if($script:acceptedTimer){$script:acceptedTimer.Stop();$script:acceptedTimer.Dispose();$script:acceptedTimer=$null}
  & $script:showPrompt 'カードを受け付けました。フローを実行します。'
  $script:acceptedForm=$script:promptForm
  [Windows.Forms.Application]::DoEvents()
  $script:acceptedTimer=New-Object Windows.Forms.Timer
  $script:acceptedTimer.Interval=3000
  $script:acceptedTimer.Add_Tick({
   $script:acceptedTimer.Stop()
   if($script:promptForm -and [object]::ReferenceEquals($script:promptForm,$script:acceptedForm)){
    & $script:closePrompt
   }
   $script:acceptedForm=$null
  })
  $script:acceptedTimer.Start()
 }
 $script:startBat={ param([string]$bat,[string]$uid)
  $pi=New-Object Diagnostics.ProcessStartInfo
  $pi.FileName=$bat;$pi.Arguments=('"{0}"' -f $uid)
  $pi.WorkingDirectory=Split-Path -Parent $bat
  $pi.UseShellExecute=$true;$pi.WindowStyle=[Diagnostics.ProcessWindowStyle]::Hidden
  $startedProcess=[Diagnostics.Process]::Start($pi)
  if($null -eq $startedProcess){throw 'BAT起動失敗'}
  Write-AppLog "フロー開始: $bat"
  Write-AppLog 'フロー開始成功'
 }
 $script:writeAndVerify={ param([string]$uid,[string]$entry)
  $present=Try-GetNfcUid $script:ctx $script:reader
  if($present -ne $uid){throw 'カードのUIDが一致しません。'}
  Add-CardHistory $script:ctx $script:reader $entry
  $actual=Get-CardHistory $script:ctx $script:reader
  $lines=@($actual -split '\r?\n')
  if($lines -cnotcontains $entry){throw '履歴の再読取り照合に失敗しました。'}
  Write-AppLog "カード履歴書込み・再読取り一致: $entry"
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
  $script:historyMode='Copy';$script:last=$null
  & $script:setState 'カード履歴コピー待機'
  & $script:showPrompt "履歴をコピーするカードをリーダーに置いてください。`r`n完了するまでカードを置いたままにしてください。"
 })
 $historyClear.add_Click({
  if($script:historyMode -ne 'Normal'){return}
  $script:historyMode='Clear';$script:last=$null
  & $script:setState 'カード履歴クリア待機'
  & $script:showPrompt "履歴をクリアするカードをリーダーに置いてください。`r`n完了するまでカードを置いたままにしてください。"
 })
 $quit.add_Click({[Windows.Forms.Application]::ExitThread()})
 $script:tray.add_DoubleClick({$script:tray.ContextMenuStrip.Show([Windows.Forms.Cursor]::Position)})
 Write-AppLog '監視開始 (タスクトレイ)'
 # Do not exit if the PC/SC reader is absent at startup.
 $script:ctx=[IntPtr]::Zero
 $script:reader=$null
 $script:nextReaderRetry=[datetime]::MinValue
 & $script:setState 'リーダー接続待機中'
 $script:timer=New-Object System.Windows.Forms.Timer
 $script:timer.Interval=400
 $script:timer.add_Tick({
  if($script:tickBusy){return}
  $script:tickBusy=$true
  try {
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
  if($script:historyMode -eq 'Register'){return}
  if($script:ctx -eq [IntPtr]::Zero -or [string]::IsNullOrWhiteSpace([string]$script:reader)){
   if([datetime]::UtcNow -lt $script:nextReaderRetry){return}
   $script:nextReaderRetry=[datetime]::UtcNow.AddSeconds(5)
   Reset-PitFlowReader
   try {
    $script:ctx=Open-Pcsc
    $script:reader=Select-NfcReader $script:ctx
    if([string]::IsNullOrWhiteSpace([string]$script:reader)){throw 'カードリーダーが見つかりません'}
    $script:readerErrorLogged=$false
    $script:readerHealthCheck=[datetime]::UtcNow.AddSeconds(5)
    Write-AppLog "リーダー再接続成功: $script:reader"
    & $script:setState '監視中'
   } catch {
    Reset-PitFlowReader
    if(-not $script:readerErrorLogged){
     Write-AppLog ('リーダー再接続待機: '+$_.Exception.Message) 'ERROR'
     $script:readerErrorLogged=$true
    }
    & $script:setState 'リーダー接続待機中'
   }
   return
  }
  # Check reader presence independently of UID reads, including when no card is present.
  if([datetime]::UtcNow -ge $script:readerHealthCheck){
   $script:readerHealthCheck=[datetime]::UtcNow.AddSeconds(5)
   try {[void](Test-CardPhysicallyAbsent $script:ctx $script:reader)}
   catch {
    Write-AppLog ('リーダー接続が切れました: '+$_.Exception.Message) 'ERROR'
    Reset-PitFlowReader
    $script:nextReaderRetry=[datetime]::UtcNow.AddSeconds(5)
    & $script:setState 'リーダー接続待機中'
    return
   }
  }
  try {
     if($script:historyMode -eq 'RetryWaitRemoval'){
      if(Test-CardPhysicallyAbsent $script:ctx $script:reader){
       $script:releaseMisses++
       if($script:releaseMisses -ge 3){
        $script:releaseMisses=0;$script:historyMode='Normal';$script:last=$null
        $script:retryUid=$null;$script:retryEntry=$null;$script:retryBat=$null
        # Keep the error message until cancel or next card detection.
        & $script:setState '監視中'
        Write-AppLog '読取り失敗後のカード取外しを確認し、通常受付へ復帰'
       }
      }else{$script:releaseMisses=0}
      return
     }
     if($script:historyMode -eq 'RetryWrongCard'){
      if(Test-CardPhysicallyAbsent $script:ctx $script:reader){
       $script:releaseMisses++
       if($script:releaseMisses -ge 3){
        $script:releaseMisses=0
        $script:historyMode='Normal';$script:last=$null
        $script:retryUid=$null;$script:retryEntry=$null;$script:retryBat=$null
        & $script:closePrompt
        & $script:setState '監視中'
       }
      }else{$script:releaseMisses=0}
      return
     }
     if($script:historyMode -eq 'RetryWaitCard'){
      $script:historyMode='RetryWaitRemoval';$script:releaseMisses=0
      return
     }
   if($script:historyMode -eq 'WaitRelease'){
    # A temporary failure to read the UID does not prove physical removal.
    try {
     if(Test-CardPhysicallyAbsent $script:ctx $script:reader){
      $script:releaseMisses++
      if($script:releaseMisses -ge 3){
       $script:historyMode='Normal';$script:last=$null;$script:releaseMisses=0
       & $script:closePrompt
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
   if($script:errorPromptPending){
    $script:errorPromptPending=$false
    & $script:closePrompt
   }
   $script:last=$uid; Write-AppLog "UID検出: $uid"
   if($script:historyMode -eq 'Copy'){
    & $script:closePrompt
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
    & $script:closePrompt
    try {
     $history=Get-CardHistory $script:ctx $script:reader
     if([string]::IsNullOrEmpty($history)){[Windows.Forms.Clipboard]::Clear()}else{[Windows.Forms.Clipboard]::SetText($history)}
     Clear-CardHistory $script:ctx $script:reader
     if((Get-CardHistory $script:ctx $script:reader) -ne ''){throw '消去後の再読取りで履歴が残っています。'}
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
       # BAT起動成功後にのみ履歴を記録する。BATは同じ受付で一度だけ起動する。
       & $script:showPrompt '処理中…カードを離さないで下さい'
       $batStarted=$false
       try {
        & $script:startBat $bat $uid
        $batStarted=$true
       } catch {
        # BAT起動失敗はログにもカード履歴にも記録しない。
        & $script:closePrompt
        & $script:showPrompt 'フローを起動できませんでした。カードを取ってください。'
       }
       if($batStarted){
        try {
         & $script:writeAndVerify $uid $entry
         & $script:closePrompt
         & $script:showAccepted
        } catch {
         Write-AppLog ('BAT起動後の履歴記録失敗: '+$_.Exception.Message) 'ERROR'
         & $script:closePrompt
         & $script:showPrompt "フローは起動しましたが、カード履歴を記録できませんでした。`r`nカードを取ってください。"
        }
       }
       $script:historyMode='WaitRelease';$script:releaseMisses=0
       & $script:setState 'カード取外し待機'
     }
    }
   } catch {Write-AppLog ("実行処理に失敗しました: "+$_.Exception.Message) 'ERROR'}
  } elseif(!$uid){$script:last=$null}
  } catch {
   Write-AppLog ('監視処理エラー: '+$_.Exception.Message) 'ERROR'
   & $script:setState 'エラー (ログ確認)'
  }
  } finally { $script:tickBusy=$false }
 })
 $script:timer.Start()
 [Windows.Forms.Application]::Run()
} catch {
 try { Write-AppLog ('監視起動失敗: '+$_.Exception.Message) 'ERROR' } catch {}
 [Windows.Forms.MessageBox]::Show($_.Exception.Message,'ピッとフロー監視エラー')|Out-Null
} finally {
 if($script:acceptedTimer){$script:acceptedTimer.Stop();$script:acceptedTimer.Dispose()}
 if($script:timer){$script:timer.Stop();$script:timer.Dispose()}
 if($script:resultForm -and -not $script:resultForm.IsDisposed){$script:resultForm.Close()}
 if($script:promptForm -and -not $script:promptForm.IsDisposed){$script:promptForm.Close()}
 if($script:tray){$script:tray.Visible=$false;$script:tray.Dispose()}
 if($script:icon){$script:icon.Dispose()}
 Reset-PitFlowReader
 if($owned){$mutex.ReleaseMutex()}
 $mutex.Dispose()
 try {Write-AppLog '監視終了'} catch {}
}
