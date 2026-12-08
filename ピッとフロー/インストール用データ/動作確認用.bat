@echo off
setlocal
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -Command "Add-Type -AssemblyName System.Windows.Forms; [void][System.Windows.Forms.MessageBox]::Show('カードを読み取りました。UID: %~1','ピッとフロー 動作確認')"
endlocal
