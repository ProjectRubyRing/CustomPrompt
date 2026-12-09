@echo off
rem ECS Container Inventory Tool launcher (Windows PowerShell 5.1)
rem No arguments: shows a folder dialog. Arguments are passed to scripts\Invoke-ContainerInventory.ps1.
rem Example: Run-ContainerInventory.bat -Path C:\work\my-ecs-build -Csv
rem (This file is ASCII only so that cmd.exe reads it correctly with any code page.)
setlocal
powershell -NoProfile -STA -ExecutionPolicy Bypass -File "%~dp0scripts\Invoke-ContainerInventory.ps1" %*
set RC=%ERRORLEVEL%
if not "%RC%"=="0" echo Exit code: %RC%
if "%~1"=="" pause
exit /b %RC%
