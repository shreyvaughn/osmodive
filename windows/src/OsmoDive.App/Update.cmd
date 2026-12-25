@echo off
rem OsmoDive update helper. Started by OsmoDive with: Update.cmd <pid> "<staging folder>" "<app folder>".
rem It waits up to 60 s for that OsmoDive to close, backs up the old copy, mirrors new files over it
rem (excluding user data folders), verifies OsmoDive.exe, and restores the backup if copying fails.
setlocal
set /a n=0
set "BACKUP=%~3.bak"
:wait
tasklist /FI "PID eq %1" /NH 2>nul | find /I "OsmoDive" >nul
if errorlevel 1 goto backup
set /a n+=1
if %n% GEQ 60 goto fail
ping -n 2 127.0.0.1 >nul
goto wait
:backup
if exist "%BACKUP%" rmdir /S /Q "%BACKUP%" >nul 2>&1
robocopy "%~3" "%BACKUP%" /E /XD update logs analytics models /R:3 /W:1 /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 goto fail
:copy
robocopy "%~2" "%~3" /MIR /XD update logs analytics models /R:10 /W:1 /NFL /NDL /NJH /NJS /NP >nul
if errorlevel 8 goto rollback
if not exist "%~3\OsmoDive.exe" goto rollback
if exist "%BACKUP%" rmdir /S /Q "%BACKUP%" >nul 2>&1
start "" "%~3\OsmoDive.exe"
exit /b 0
:rollback
if exist "%BACKUP%" (
    robocopy "%BACKUP%" "%~3" /MIR /XD update logs analytics models /R:5 /W:1 /NFL /NDL /NJH /NJS /NP >nul
    rmdir /S /Q "%BACKUP%" >nul 2>&1
)
:fail
start "" "https://github.com/shreyvaughn/osmodive/releases"
start "" "%~3\OsmoDive.exe"
exit /b 1
