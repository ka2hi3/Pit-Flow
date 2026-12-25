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
function Connect-NfcCard([IntPtr]$Context,[string]$Reader) {
 $card=[IntPtr]::Zero; $protocol=[uint32]0
 $rc=[PitFlowPcsc.Native]::SCardConnect($Context,$Reader,2,3,[ref]$card,[ref]$protocol)
 if($rc -ne 0){throw ('カードへ接続できません: 0x{0:X8}' -f ([uint32]$rc))}
 [pscustomobject]@{Card=$card;Protocol=$protocol}
}
function Invoke-NfcApdu([IntPtr]$Card,[uint32]$Protocol,[byte[]]$Command) {
 $pci=New-Object PitFlowPcsc.Native+IORequest
 $pci.protocol=$Protocol; $pci.length=[Runtime.InteropServices.Marshal]::SizeOf($pci)
 $recv=New-Object byte[] 1024; $recvLen=$recv.Length
 $rc=[PitFlowPcsc.Native]::SCardTransmit($Card,[ref]$pci,$Command,$Command.Length,[IntPtr]::Zero,$recv,[ref]$recvLen)
 if($rc-ne 0){throw ('カード通信に失敗しました: 0x{0:X8}' -f ([uint32]$rc))}
 if($recvLen-lt 2 -or $recv[$recvLen-2]-ne 0x90 -or $recv[$recvLen-1]-ne 0x00){throw ('カード操作に失敗しました: {0}' -f (($recv[([Math]::Max(0,$recvLen-2))..($recvLen-1)]|ForEach-Object {$_.ToString('X2')})-join ''))}
 if($recvLen-eq 2){return [byte[]]@()}
 [byte[]]$recv[0..($recvLen-3)]
}
function Read-Type2Page([IntPtr]$Card,[uint32]$Protocol,[int]$Page) {
 if($Page-lt 0 -or $Page-gt 255){throw '対応範囲外のページです。'}
 Invoke-NfcApdu $Card $Protocol ([byte[]](0xFF,0xB0,0x00,[byte]$Page,0x10))
}
function Write-Type2Page([IntPtr]$Card,[uint32]$Protocol,[int]$Page,[byte[]]$Data) {
 if($Data.Length-ne 4){throw '書込みデータは4バイトである必要があります。'}
 $cmd=New-Object byte[] 9
 $cmd[0]=0xFF;$cmd[1]=0xD6;$cmd[2]=0x00;$cmd[3]=[byte]$Page;$cmd[4]=0x04
 [Array]::Copy($Data,0,$cmd,5,4)
 [void](Invoke-NfcApdu $Card $Protocol $cmd)
}
function Read-Type2UserArea([IntPtr]$Card,[uint32]$Protocol) {
 $head=Read-Type2Page $Card $Protocol 3
 if($head.Length-lt 4 -or $head[0]-ne 0xE1){throw 'NFC Forum Type 2のNDEFタグとして認識できません。'}
 $capacity=[int]$head[2]*8
 if($capacity-lt 16){throw 'NDEF領域の容量を取得できません。'}
 $data=New-Object byte[] $capacity
 for($offset=0;$offset-lt $capacity;$offset+=16){
  $chunk=Read-Type2Page $Card $Protocol (4+[int]($offset/4))
  $count=[Math]::Min(16,$capacity-$offset)
  [Array]::Copy($chunk,0,$data,$offset,$count)
 }
 [pscustomobject]@{Capacity=$capacity;Data=$data}
}
function Get-NdefMessageFromTlv([byte[]]$Data) {
 $i=0
 while($i-lt $Data.Length){
  $type=$Data[$i];$i++
  if($type-eq 0x00){continue}
  if($type-eq 0xFE){break}
  if($i-ge $Data.Length){break}
  if($Data[$i]-eq 0xFF){if($i+2-ge $Data.Length){break};$len=([int]$Data[$i+1]*256)+[int]$Data[$i+2];$i+=3}else{$len=$Data[$i];$i++}
  if($i+$len-gt $Data.Length){throw 'NDEF TLVが破損しています。'}
  if($type-eq 0x03){if($len-eq 0){return [byte[]]@()};return [byte[]]$Data[$i..($i+$len-1)]}
  $i+=$len
 }
 [byte[]]@()
}
function ConvertFrom-NdefText([byte[]]$Message) {
 if(!$Message -or $Message.Length-eq 0){return ''}
 $i=0
 while($i-lt $Message.Length){
  $header=$Message[$i];$i++
  $sr=($header-band 0x10)-ne 0;$il=($header-band 0x08)-ne 0;$tnf=$header-band 0x07
  if($i-ge $Message.Length){break};$typeLen=$Message[$i];$i++
  if($sr){$payloadLen=$Message[$i];$i++}else{$payloadLen=([long]$Message[$i]*16777216)+([long]$Message[$i+1]*65536)+([long]$Message[$i+2]*256)+[long]$Message[$i+3];$i+=4}
  $idLen=0;if($il){$idLen=$Message[$i];$i++}
  if($i+$typeLen+$idLen+$payloadLen-gt $Message.Length){throw 'NDEFレコードが破損しています。'}
  $type=[Text.Encoding]::ASCII.GetString($Message,$i,$typeLen);$i+=$typeLen+$idLen
  $payload=[byte[]]@();if($payloadLen-gt 0){$payload=[byte[]]$Message[$i..($i+$payloadLen-1)]};$i+=$payloadLen
  if($tnf-eq 1 -and $type-eq 'T'){
   if($payload.Length-eq 0){return ''}
   $status=$payload[0];$langLen=$status-band 0x3F;$utf16=($status-band 0x80)-ne 0
   $start=1+$langLen;if($start-gt $payload.Length){throw 'NDEF Text Recordが破損しています。'}
   $enc=if($utf16){[Text.Encoding]::BigEndianUnicode}else{New-Object Text.UTF8Encoding($false)}
   return $enc.GetString($payload,$start,$payload.Length-$start)
  }
 }
 throw 'NDEF Text Recordが見つかりません。'
}
function ConvertTo-NdefText([string]$Text) {
 $lang=[Text.Encoding]::ASCII.GetBytes('ja');$body=(New-Object Text.UTF8Encoding($false)).GetBytes($Text)
 $payload=New-Object byte[] (1+$lang.Length+$body.Length);$payload[0]=[byte]$lang.Length
 [Array]::Copy($lang,0,$payload,1,$lang.Length);[Array]::Copy($body,0,$payload,1+$lang.Length,$body.Length)
 $long=$payload.Length-gt 255;$header=if($long){0xC1}else{0xD1}
 $size=if($long){7+$payload.Length}else{4+$payload.Length};$msg=New-Object byte[] $size;$p=0
 $msg[$p++]=[byte]$header;$msg[$p++]=1
 if($long){$msg[$p++]=[byte](($payload.Length-shr 24)-band 255);$msg[$p++]=[byte](($payload.Length-shr 16)-band 255);$msg[$p++]=[byte](($payload.Length-shr 8)-band 255);$msg[$p++]=[byte]($payload.Length-band 255)}else{$msg[$p++]=[byte]$payload.Length}
 $msg[$p++]=0x54;[Array]::Copy($payload,0,$msg,$p,$payload.Length);$msg
}
function Get-NdefTlvBytes([byte[]]$Message,[int]$Capacity) {
 $prefix=if($Message.Length-lt 255){[byte[]](0x03,[byte]$Message.Length)}else{[byte[]](0x03,0xFF,[byte](($Message.Length-shr 8)-band 255),[byte]($Message.Length-band 255))}
 $required=$prefix.Length+$Message.Length+1
 if($required-gt $Capacity){throw 'NDEF領域の容量が不足しています。'}
 $out=New-Object byte[] $Capacity
 [Array]::Copy($prefix,0,$out,0,$prefix.Length);[Array]::Copy($Message,0,$out,$prefix.Length,$Message.Length);$out[$prefix.Length+$Message.Length]=0xFE
 $out
}
function Write-Type2UserArea([IntPtr]$Card,[uint32]$Protocol,[byte[]]$Data) {
 for($offset=0;$offset-lt $Data.Length;$offset+=4){$page=[byte[]]$Data[$offset..($offset+3)];Write-Type2Page $Card $Protocol (4+[int]($offset/4)) $page}
}
function Get-CardHistory([IntPtr]$Context,[string]$Reader) {
 $con=Connect-NfcCard $Context $Reader
 try {$area=Read-Type2UserArea $con.Card $con.Protocol;ConvertFrom-NdefText (Get-NdefMessageFromTlv $area.Data)}
 finally {[void][PitFlowPcsc.Native]::SCardDisconnect($con.Card,0)}
}
# Diagnostic logging is intentionally isolated from the normal application log.
function Write-CardDiagnostic([string]$Message) {
  return  # 診断ログ出力を無効化
 try {
  $dir=Get-AppPath
  if(!(Test-Path -LiteralPath $dir)){New-Item -Path $dir -ItemType Directory -Force|Out-Null}
  Add-Content -LiteralPath (Join-Path $dir 'ピッとフロー_カード診断.log') -Encoding UTF8 -Value ('{0:yyyy-MM-dd HH:mm:ss.fff} {1}' -f (Get-Date),$Message)
 } catch { try { Write-AppLog ('診断ログ出力失敗: '+$_.Exception.Message) 'ERROR' } catch {} }
}
function Get-CardDiagnosticHex([byte[]]$Bytes,[int]$Max=24) {
 if($null -eq $Bytes -or $Bytes.Length -eq 0){return '(empty)'}
 $n=[Math]::Min($Bytes.Length,$Max)
 return (($Bytes[0..($n-1)]|ForEach-Object {$_.ToString('X2')}) -join ' ')
}
function Add-CardHistory([IntPtr]$Context,[string]$Reader,[string]$Entry) {
 $con=Connect-NfcCard $Context $Reader
 try {
  $area=Read-Type2UserArea $con.Card $con.Protocol
  Write-CardDiagnostic ('BEGIN capacity={0} bytes, pages=4..{1}, ccSize={2}, entry={3}' -f $area.Capacity,(3+[int]($area.Capacity/4)),[int]($area.Capacity/8),$Entry)
  # Empty TLV is a legitimate blank tag; malformed NDEF must not be silently cleared.
  $oldMessage=[byte[]]@(Get-NdefMessageFromTlv $area.Data)
  $old=ConvertFrom-NdefText $oldMessage
  Write-CardDiagnostic ('READ oldTextChars={0}, oldNdefBytes={1}, head={2}' -f $old.Length,$oldMessage.Length,(Get-CardDiagnosticHex $area.Data))
  $lines=@();if($old){$lines=@($old -split "`r?`n"|Where-Object {$_})};$lines+=,$Entry
  $removed=0
  while($true){
   $text=$lines-join "`r`n";$msg=ConvertTo-NdefText $text
   # Do not catch unrelated errors as capacity failures.
   $prefixLength=if($msg.Length-lt 255){2}else{4}
   $required=$prefixLength+$msg.Length+1
   if($required -le $area.Capacity){$data=Get-NdefTlvBytes $msg $area.Capacity;break}
   if($lines.Count -le 1){throw ('NDEF領域の容量が不足しています: required={0}, capacity={1}' -f $required,$area.Capacity)}
   $lines=@($lines[1..($lines.Count-1)]);$removed++
  }
  Write-CardDiagnostic ('PREPARE kept={0}, removedOldest={1}, messageBytes={2}, requiredBytes={3}, payloadFormat={4}, head={5}' -f $lines.Count,$removed,$msg.Length,$required,$(if(($msg[0] -band 0x10) -ne 0){'short'}else{'long'}),(Get-CardDiagnosticHex $data))
  # Keep original full-area write behavior, but log the page on every failure.
  for($offset=0;$offset-lt $data.Length;$offset+=4){
   $page=4+[int]($offset/4)
   $pageBytes=[byte[]]$data[$offset..($offset+3)]
   try {Write-Type2Page $con.Card $con.Protocol $page $pageBytes}
   catch {
    Write-CardDiagnostic ('WRITE_FAIL page={0}, offset={1}, bytes={2}, error={3}' -f $page,$offset,(Get-CardDiagnosticHex $pageBytes),$_.Exception.Message)
    throw
   }
  }
  Write-CardDiagnostic ('WRITE_OK pages={0}' -f [int]($data.Length/4))
  $readBack=Read-Type2UserArea $con.Card $con.Protocol
  $firstMismatch=-1
  for($i=0;$i-lt $data.Length;$i++){
   if($data[$i] -ne $readBack.Data[$i]){$firstMismatch=$i;break}
  }
  if($firstMismatch -ge 0){
   Write-CardDiagnostic ('VERIFY_FAIL offset={0}, page={1}, byteInPage={2}, expected={3:X2}, actual={4:X2}, actualHead={5}' -f $firstMismatch,(4+[int][Math]::Floor($firstMismatch/4)),($firstMismatch%4),$data[$firstMismatch],$readBack.Data[$firstMismatch],(Get-CardDiagnosticHex $readBack.Data))
   throw ('カード履歴のバイト照合失敗: offset={0}, page={1}' -f $firstMismatch,(4+[int][Math]::Floor($firstMismatch/4)))
  }
  Write-CardDiagnostic ('VERIFY_BYTES_OK length={0}' -f $data.Length)
  $actualText=ConvertFrom-NdefText (Get-NdefMessageFromTlv $readBack.Data)
  if($actualText -cne $text){
   Write-CardDiagnostic ('VERIFY_TEXT_FAIL expectedChars={0}, actualChars={1}' -f $text.Length,$actualText.Length)
   throw 'カード履歴の全文照合に失敗しました。'
  }
  Write-CardDiagnostic ('END_OK historyLines={0}' -f $lines.Count)
 } catch {
  Write-CardDiagnostic ('ABORT error={0}' -f $_.Exception.Message)
  throw
 } finally {[void][PitFlowPcsc.Native]::SCardDisconnect($con.Card,0)}
}
# Clean malformed history only when the user explicitly copies history.
function Get-CleanCardHistory([IntPtr]$Context,[string]$Reader) {
 $raw=Get-CardHistory $Context $Reader
 if([string]::IsNullOrEmpty($raw)){return ''}
 $lines=@($raw -split "`r?`n")
 $valid=New-Object 'System.Collections.Generic.List[string]'
 $removed=0
 foreach($line in $lines){
  $m=[regex]::Match($line,'^(?<stamp>\d{4}-\d{2}-\d{2}_\d{2}:\d{2}:\d{2})_(?<pc>[^\r\n]{1,10})$')
  $date=[datetime]::MinValue
  if($m.Success -and [datetime]::TryParseExact($m.Groups['stamp'].Value,'yyyy-MM-dd_HH:mm:ss',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$date)){
   $valid.Add($line)
  }else{$removed++}
 }
 $clean=$valid.ToArray() -join "`r`n"
 if($removed -eq 0){return $raw}
 # Preserve the original read in memory until verification completes.
 $con=Connect-NfcCard $Context $Reader
 try {
  $area=Read-Type2UserArea $con.Card $con.Protocol
  $data=Get-NdefTlvBytes (ConvertTo-NdefText $clean) $area.Capacity
  Write-Type2UserArea $con.Card $con.Protocol $data
 } finally {[void][PitFlowPcsc.Native]::SCardDisconnect($con.Card,0)}
 $check=Get-CardHistory $Context $Reader
 if($check -cne $clean){throw '履歴クリーニング後の再読取り照合に失敗しました。'}
 Write-AppLog ("履歴クリーニング完了: 不完全な履歴 $removed 件を除外")
 return $clean
}
function Clear-CardHistory([IntPtr]$Context,[string]$Reader) {
 $con=Connect-NfcCard $Context $Reader
 try {$area=Read-Type2UserArea $con.Card $con.Protocol;$data=Get-NdefTlvBytes (ConvertTo-NdefText '') $area.Capacity;Write-Type2UserArea $con.Card $con.Protocol $data}
 finally {[void][PitFlowPcsc.Native]::SCardDisconnect($con.Card,0)}
}

function Stop-AppMonitor {
 Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" |
  Where-Object {$_.CommandLine -like '*ピッとフロー監視.ps1*' -and $_.ProcessId -ne $PID} |
  ForEach-Object {Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue}
}
function Start-AppMonitor {
 $dir=Get-AppPath; $script=Join-Path $dir 'ピッとフロー監視.ps1'
 if(Test-Path -LiteralPath $script){
  Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList ('-NoProfile -STA -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f $script) -WorkingDirectory $dir -WindowStyle Hidden
 }
}
