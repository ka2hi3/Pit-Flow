$base=Split-Path -Parent $MyInvocation.MyCommand.Path
. (Join-Path $base 'ピッとフロー共通.ps1')
$mutex=New-Object Threading.Mutex($false,'Local\PitFlow_Monitor')
$owned=$false; $ctx=[IntPtr]::Zero
try {
 $owned=$mutex.WaitOne(0,$false); if(!$owned){exit}
 Write-AppLog '監視開始'
 $ctx=Open-Pcsc; $reader=Select-NfcReader $ctx
 Write-AppLog "使用リーダー: $reader"
 $last=$null
 while($true){
  $uid=Try-GetNfcUid $ctx $reader
  if($uid -and $uid -ne $last){
   $last=$uid; Write-AppLog "UID検出: $uid"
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
  } elseif(!$uid){$last=$null}
  Start-Sleep -Milliseconds 400
 }
} catch {Write-AppLog ("監視を継続できません: "+$_.Exception.Message) 'ERROR'} finally {
 if($ctx-ne[IntPtr]::Zero){[void][PitFlowPcsc.Native]::SCardReleaseContext($ctx)}
 if($owned){$mutex.ReleaseMutex()}; $mutex.Dispose()
}
