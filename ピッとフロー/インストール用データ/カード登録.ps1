param(
 [string]$DetectedUid,
 [switch]$FromMonitor,
 [switch]$FromTray
)
Add-Type -AssemblyName System.Windows.Forms
$base=Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $base 'ピッとフロー共通.ps1')
# PC/SC state check independent of UID/APDU read success.
if (-not ('PitFlowRegistrationPresence.Native' -as [type])) {
 Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace PitFlowRegistrationPresence {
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
function Test-RegistrationCardAbsent([IntPtr]$Context,[string]$Reader) {
 $state=New-Object PitFlowRegistrationPresence.Native+ReaderState
 $state.szReader=$Reader
 $state.pvUserData=[IntPtr]::Zero
 $state.dwCurrentState=0
 $state.rgbAtr=New-Object byte[] 36
 $states=[PitFlowRegistrationPresence.Native+ReaderState[]]@($state)
 $rc=[PitFlowRegistrationPresence.Native]::SCardGetStatusChange($Context,0,$states,1)
 if($rc -ne 0){
  $code=[BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$rc),0)
  throw ('カード状態取得失敗: 0x{0:X8}' -f $code)
 }
 $flags=$states[0].dwEventState
 # EMPTY=0x10, PRESENT=0x20, UNKNOWN=0x04, UNAVAILABLE=0x08.
 return ((($flags -band 0x10) -ne 0) -and (($flags -band 0x20) -eq 0) -and (($flags -band 0x000C) -eq 0))
}
$ctx=[IntPtr]::Zero
try {
 if(!$FromMonitor -and !$FromTray){Stop-AppMonitor; Write-AppLog '手動登録のため監視停止'}
 $uid=$DetectedUid
 if(!$uid){
  $ctx=Open-Pcsc; $reader=Select-NfcReader $ctx
  $waiting=New-Object Windows.Forms.Form
  $waiting.Text='ピッとフロー';$waiting.Width=450;$waiting.Height=135
  $waiting.StartPosition='CenterScreen';$waiting.TopMost=$true
  $waiting.FormBorderStyle='FixedDialog';$waiting.ControlBox=$false
  $waitingLabel=New-Object Windows.Forms.Label
  $waitingLabel.Text="登録するカードをリーダーに置いてください。`r`n読み取りが終わるまで置いたままにしてください。"
  $waitingLabel.Left=15;$waitingLabel.Top=18;$waitingLabel.Width=410;$waitingLabel.Height=60
  $waiting.Controls.Add($waitingLabel)
  $script:registrationDetectedUid=$null
  $poll=New-Object Windows.Forms.Timer;$poll.Interval=200
  $poll.Add_Tick({
   try {
    $candidate=Try-GetNfcUid $ctx $reader
    if($candidate){$script:registrationDetectedUid=$candidate;$poll.Stop();$waiting.Close()}
   } catch { $poll.Stop();$waiting.Close();throw }
  })
  try {$poll.Start();[void]$waiting.ShowDialog()} finally {$poll.Stop();$poll.Dispose();$waiting.Dispose()}
  $uid=$script:registrationDetectedUid
  if(!$uid){throw 'カードを読み取れませんでした。'}
 } else {
  $answer=[Windows.Forms.MessageBox]::Show("未登録のカードを検出しました。`r`nこのカードにフローを登録しますか？",'ピッとフロー',[Windows.Forms.MessageBoxButtons]::YesNo,[Windows.Forms.MessageBoxIcon]::Question)
  if($answer-ne[Windows.Forms.DialogResult]::Yes){return}
 }
 $csv=Join-Path $base 'フロー登録.csv'
 $existingRows=@(if(Test-Path -LiteralPath $csv){Import-Csv -LiteralPath $csv -Encoding UTF8})
 $already=@($existingRows|Where-Object {(($_.UID -replace '\s','').ToUpperInvariant()) -eq $uid})
 if($already.Count -gt 0){
  $answer=[Windows.Forms.MessageBox]::Show('このカードは登録済みです。登録内容を変更しますか？`r`n「はい」=変更、「いいえ」=キャンセル','ピッとフロー',[Windows.Forms.MessageBoxButtons]::YesNo,[Windows.Forms.MessageBoxIcon]::Question)
  if($answer -ne [Windows.Forms.DialogResult]::Yes){Write-AppLog "登録済みカードの変更をキャンセル: $uid";return}
 }
 $dlg=New-Object Windows.Forms.OpenFileDialog
 $dlg.Filter='バッチファイル (*.bat)|*.bat'; $dlg.Title='カードで開始するフロー（BAT）を選択してください'
 if($dlg.ShowDialog()-ne[Windows.Forms.DialogResult]::OK){return}
 $bat=$dlg.FileName; Unblock-File -LiteralPath $bat -ErrorAction SilentlyContinue
 $form=New-Object Windows.Forms.Form
 $form.Text='フロー名'; $form.Width=460; $form.Height=155; $form.StartPosition='CenterScreen'
 $label=New-Object Windows.Forms.Label; $label.Text='用途が分かるフロー名を入力してください。'; $label.Left=15; $label.Top=15; $label.Width=410; $form.Controls.Add($label)
 $box=New-Object Windows.Forms.TextBox; $box.Left=15; $box.Top=40; $box.Width=410; $form.Controls.Add($box)
 $ok=New-Object Windows.Forms.Button; $ok.Text='登録'; $ok.Left=335; $ok.Top=74; $ok.DialogResult='OK'; $form.Controls.Add($ok); $form.AcceptButton=$ok
 $form.TopMost=$true
 $form.ActiveControl=$box
 $form.add_Shown({$form.Activate();[void]$box.Focus()})
 if($form.ShowDialog()-ne'OK'){return}
 $csv=Join-Path $base 'フロー登録.csv'
 $rows = @(if (Test-Path $csv) { Import-Csv -LiteralPath $csv -Encoding UTF8 })
 $found=$false
 foreach($r in $rows){if((($r.UID-replace'\s','').ToUpperInvariant())-eq$uid){$r.BatPath=$bat;$r.Enabled='1';$r.Description=$box.Text;$found=$true}}
 if(!$found){$rows+=New-Object psobject -Property ([ordered]@{UID=$uid;BatPath=$bat;Enabled='1';Description=$box.Text})}
 $tmp="$csv.tmp"
 $rows|Select-Object UID,BatPath,Enabled,Description|Export-Csv -LiteralPath $tmp -NoTypeInformation -Encoding UTF8
 Move-Item -LiteralPath $tmp -Destination $csv -Force
 Write-AppLog "カード登録: $uid / $bat"
 $done=New-Object Windows.Forms.Form
 $done.Text='ピッとフロー';$done.Width=450;$done.Height=135
 $done.StartPosition='CenterScreen';$done.TopMost=$true
 $done.FormBorderStyle='FixedDialog';$done.ControlBox=$false
 $doneLabel=New-Object Windows.Forms.Label
 $doneLabel.Text='登録しました。リーダーに置いたカードを取ってください。'
 $doneLabel.Left=15;$doneLabel.Top=24;$doneLabel.Width=410;$doneLabel.Height=55
 $done.Controls.Add($doneLabel)
 if($ctx -eq [IntPtr]::Zero){$ctx=Open-Pcsc;$reader=Select-NfcReader $ctx}
$script:missing=0
$donePoll=New-Object Windows.Forms.Timer
$donePoll.Interval=400
$donePoll.Add_Tick({
 try {
  if(Test-RegistrationCardAbsent $ctx $reader){
   $script:missing++
  }else{
   $script:missing=0
  }
  if($script:missing -ge 3){
   $donePoll.Stop()
   $done.Close()
  }
 } catch {
  # Do not count an API error as a card removal, or reset the count.
  Write-AppLog ('カード取外し確認失敗: '+$_.Exception.Message) 'ERROR'
 }
})

 try {$donePoll.Start();[void]$done.ShowDialog()}finally{$donePoll.Stop();$donePoll.Dispose();$done.Dispose()}
} catch {
 Write-AppLog ("カード登録失敗: "+$_.Exception.Message) 'ERROR'
 [Windows.Forms.MessageBox]::Show($_.Exception.Message,'ピッとフロー',[Windows.Forms.MessageBoxButtons]::OK,[Windows.Forms.MessageBoxIcon]::Error)|Out-Null
} finally {
 if($ctx-ne[IntPtr]::Zero){[void][PitFlowPcsc.Native]::SCardReleaseContext($ctx)}
 if(!$FromMonitor -and !$FromTray){Start-AppMonitor; Write-AppLog '手動登録後に監視再開'}
}
