@echo off
setlocal
chcp 65001 >nul
set "TEMP=D:\Huawei\Temp"
set "TMP=D:\Huawei\Temp"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Showcase.ps1"
if errorlevel 1 pause
