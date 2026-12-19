param(
 [string]$DetectedUid,
 [switch]$FromMonitor,
 [switch]$FromTray
)
Add-Type -AssemblyName System.Windows.Forms
$base=Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $base 'ピッとフロー共通.ps1')
$ctx=[IntPtr]::Zero
try {
 if(!$FromMonitor -and !$FromTray){Stop-AppMonitor; Write-AppLog '手動登録のため監視停止'}
 $uid=$DetectedUid
 if(!$uid){
  [Windows.Forms.MessageBox]::Show('登録するカードをカードリーダーへ置いたまま、OKを押してください。','ピッとフロー')|Out-Null
  $ctx=Open-Pcsc; $reader=Select-NfcReader $ctx
  for($i=0;$i-lt 50 -and !$uid;$i++){$uid=Try-GetNfcUid $ctx $reader; if(!$uid){Start-Sleep -Milliseconds 200}}
  if(!$uid){throw 'カードを読み取れませんでした。カードを置いたまま、もう一度実行してください。'}
 } else {
  $answer=[Windows.Forms.MessageBox]::Show("未登録のカードを検出しました。`r`nこのカードにフローを登録しますか？",'ピッとフロー',[Windows.Forms.MessageBoxButtons]::YesNo,[Windows.Forms.MessageBoxIcon]::Question)
  if($answer-ne[Windows.Forms.DialogResult]::Yes){return}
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
 [Windows.Forms.MessageBox]::Show("登録しました。`r`nカードを一度離してから、もう一度タッチしてください。",'ピッとフロー')|Out-Null
} catch {
 Write-AppLog ("カード登録失敗: "+$_.Exception.Message) 'ERROR'
 [Windows.Forms.MessageBox]::Show($_.Exception.Message,'ピッとフロー',[Windows.Forms.MessageBoxButtons]::OK,[Windows.Forms.MessageBoxIcon]::Error)|Out-Null
} finally {
 if($ctx-ne[IntPtr]::Zero){[void][PitFlowPcsc.Native]::SCardReleaseContext($ctx)}
 if(!$FromMonitor -and !$FromTray){Start-AppMonitor; Write-AppLog '手動登録後に監視再開'}
}
