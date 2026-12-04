@echo off
chcp 65001 >nul
setlocal EnableDelayedExpansion
cd /d "%~dp0"
rem ==========================================================================
rem  .\claude_install_marathon_db.bat
rem  Puts test_results\seats\debt_book.db (result of claude_test_marathon.bat)
rem  in place of the program database.
rem  The current program database is NOT deleted: it is moved first to
rem  test_results\app_db_before_install\<date_time>\
rem  Requires: program closed, Firebase sync off. Asks you to type INSTALL.
rem  This file is plain ASCII on purpose: Arabic inside .bat blocks breaks cmd.
rem ==========================================================================
set "SRC=%~dp0test_results\seats\debt_book.db"
set "DST=%APPDATA%\Alnaser\AlnaserAccounting"
if not exist "%SRC%" goto nosrc
if not exist "%DST%\" goto nodst
tasklist /FI "IMAGENAME eq debt_book.exe" 2>nul | find /I "debt_book.exe" >nul
if not errorlevel 1 goto running
set SYNC=?
for /f "usebackq delims=" %%v in (`powershell -NoProfile -Command "try { $j = Get-Content -Raw -Encoding UTF8 '%DST%\shared_preferences.json' | ConvertFrom-Json; [string]$j.'flutter.firebase_sync_enabled' } catch { 'ERR' }"`) do set "SYNC=%%v"
if /i "!SYNC!"=="True" goto syncon
if exist "%SRC%-wal" goto walleft
for /f "tokens=1-3 delims=/:. " %%a in ("%time: =0%") do set T=%%a%%b%%c
set "BAK=%~dp0test_results\app_db_before_install\%date:~-4%%date:~-7,2%%date:~-10,2%_!T!"
echo.
echo Current program database (will be MOVED, not deleted) to:
echo    !BAK!
for %%f in ("%DST%\debt_book.db" "%DST%\debt_book.db-wal" "%DST%\debt_book.db-shm") do if exist %%f echo    %%~nxf   %%~zf bytes   %%~tf
echo Will be replaced by the test result:
for %%f in ("%SRC%") do echo    %%~f   %%~zf bytes   %%~tf
echo Anything you entered in the program after the test started is only in the moved copy.
if exist "%DST%\demo_mode.flag" echo NOTE: demo mode is on - the program will open the demo database, not this one.
echo.
set ANS=
set /p ANS=Type INSTALL and press Enter to continue: 
if not "!ANS!"=="INSTALL" goto cancelled
mkdir "!BAK!" 2>nul
for %%x in (db db-wal db-shm) do if exist "%DST%\debt_book.%%x" move /y "%DST%\debt_book.%%x" "!BAK!\debt_book.%%x" >nul
if exist "%DST%\debt_book.db" goto movefail
copy /y "%SRC%" "%DST%\debt_book.db" >nul
if errorlevel 1 goto copyfail
for %%f in ("%DST%\debt_book.db") do echo DONE: %%~f   %%~zf bytes
echo Old database kept in: !BAK!
goto end
:nosrc
echo ERROR: no test result at %SRC% - run .\claude_test_marathon.bat until it finishes.
goto end
:nodst
echo ERROR: program folder not found: %DST%
goto end
:running
echo The program is open. Close it completely and run this file again.
goto end
:syncon
echo STOP: Firebase sync is ON on this computer. Installing would upload tens of thousands
echo of test edits to the cloud and the other devices. Turn sync off in the program, close it,
echo then run this file again.
goto end
:walleft
echo ERROR: a -wal file sits next to the test result (the test did not close its database). Nothing changed.
goto end
:cancelled
echo Cancelled. Nothing changed.
goto end
:movefail
echo ERROR: could not move the current database - is the program still open?
echo Whatever was moved is in !BAK! - put it back before opening the program.
goto end
:copyfail
echo ERROR: copying the test result failed. The old database is in !BAK! - put it back into %DST% before opening the program.
:end
pause
