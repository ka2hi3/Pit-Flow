Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
if (-not ('PitFlowPcsc.Native' -as [type])) {
Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace PitFlowPcsc {
 public static class Native {
  [StructLayout(LayoutKind.Sequential)] public struct IORequest { public uint protocol; public uint length; }
  [DllImport("winscard.dll")] public static extern int SCardEstablishContext(uint scope, IntPtr r1, IntPtr r2, out IntPtr context);
  [DllImport("winscard.dll", CharSet=CharSet.Unicode)] public static extern int SCardListReaders(IntPtr context, string groups, char[] readers, ref int length);
  [DllImport("winscard.dll", CharSet=CharSet.Unicode)] public static extern int SCardConnect(IntPtr context, string reader, uint share, uint protocols, out IntPtr card, out uint activeProtocol);
  [DllImport("winscard.dll")] public static extern int SCardTransmit(IntPtr card, ref IORequest sendPci, byte[] send, int sendLength, IntPtr recvPci, byte[] recv, ref int recvLength);
  [DllImport("winscard.dll")] public static extern int SCardDisconnect(IntPtr card, uint disposition);
  [DllImport("winscard.dll")] public static extern int SCardReleaseContext(IntPtr context);
 }
}
'@
}
function Get-AppPath { Join-Path $env:LOCALAPPDATA 'ピッとフロー' }
function Write-AppLog([string]$Message,[string]$Level='INFO') {
 $dir=Get-AppPath
 if(!(Test-Path -LiteralPath $dir)){New-Item -Path $dir -ItemType Directory -Force|Out-Null}
 Add-Content -LiteralPath (Join-Path $dir 'ピッとフロー.log') -Encoding UTF8 -Value ('{0:yyyy-MM-dd HH:mm:ss} [{1}] {2}' -f (Get-Date),$Level,$Message)
}
function Open-Pcsc {
 $ctx=[IntPtr]::Zero
 $rc=[PitFlowPcsc.Native]::SCardEstablishContext(2,[IntPtr]::Zero,[IntPtr]::Zero,[ref]$ctx)
 if($rc -ne 0){throw ('PC/SCの開始に失敗しました: 0x{0:X8}' -f ([uint32]$rc))}
 $ctx
}
function Get-PcscReaders([IntPtr]$Context) {
 $len=0
 [void][PitFlowPcsc.Native]::SCardListReaders($Context,$null,$null,[ref]$len)
 if($len -le 1){return @()}
 $buf=New-Object char[] $len
 $rc=[PitFlowPcsc.Native]::SCardListReaders($Context,$null,$buf,[ref]$len)
 if($rc -ne 0){throw ('カードリーダーの確認に失敗しました: 0x{0:X8}' -f ([uint32]$rc))}
 (-join $buf).Trim([char]0).Split([char]0) | Where-Object {$_}
}
function Select-NfcReader([IntPtr]$Context) {
 $all=@(Get-PcscReaders $Context)
 if(!$all){throw 'カードリーダーが見つかりません。接続とドライバーを確認してください。'}
 $preferred=$all|Where-Object {$_ -like '*CIR315*'}|Select-Object -First 1
 if($preferred){$preferred}else{$all[0]}
}
function Try-GetNfcUid([IntPtr]$Context,[string]$Reader) {
 $card=[IntPtr]::Zero; $protocol=[uint32]0
 $rc=[PitFlowPcsc.Native]::SCardConnect($Context,$Reader,2,3,[ref]$card,[ref]$protocol)
 if($rc -ne 0){return $null}
 try {
  $pci=New-Object PitFlowPcsc.Native+IORequest
  $pci.protocol=$protocol
  $pci.length=[Runtime.InteropServices.Marshal]::SizeOf($pci)
  $send=[byte[]](0xFF,0xCA,0x00,0x00,0x00)
  $recv=New-Object byte[] 258; $recvLen=$recv.Length
  $rc=[PitFlowPcsc.Native]::SCardTransmit($card,[ref]$pci,$send,$send.Length,[IntPtr]::Zero,$recv,[ref]$recvLen)
  if($rc -ne 0 -or $recvLen -lt 3 -or $recv[$recvLen-2] -ne 0x90 -or $recv[$recvLen-1] -ne 0x00){return $null}
  (($recv[0..($recvLen-3)]|ForEach-Object {$_.ToString('X2')}) -join '')
 } finally {[void][PitFlowPcsc.Native]::SCardDisconnect($card,0)}
}
function Stop-AppMonitor {
 Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
  Where-Object {$_.CommandLine -like '*ピッとフロー監視.ps1*' -and $_.ProcessId -ne $PID} |
  ForEach-Object {Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue}
}
function Start-AppMonitor {
 $dir=Get-AppPath; $script=Join-Path $dir 'ピッとフロー監視.ps1'
 if(Test-Path -LiteralPath $script){
  Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList ('-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f $script) -WorkingDirectory $dir -WindowStyle Hidden
 }
}
