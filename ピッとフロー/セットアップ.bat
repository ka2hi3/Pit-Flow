@echo off
cd /d "%TEMP%"
powershell.exe -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0インストール用データ\セットアップ.ps1"
