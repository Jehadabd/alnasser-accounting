@echo off
chcp 65001 >nul
cd /d "%~dp0"
rem ==========================================================================
rem  .\claude_test_marathon.bat          full: 11 screens on ONE database at the same time
rem                                      (4 invoice screens x 25,000 scenarios = 100,000,
rem                                       4 customer screens, inventory, accounting, suppliers)
rem  .\claude_test_marathon.bat quick    short trial before the long run
rem  .\claude_test_marathon.bat resume   continue an interrupted run from the last checkpoint
rem  .\claude_test_marathon.bat 123456   full run with a fixed seed (to replay a problem)
rem  Starts from a COPY of the program database (close the program first).
rem  The program database itself is never opened. Result: test_results\seats\debt_book.db
rem  Then .\claude_install_marathon_db.bat puts the result into the program.
rem  This file is plain ASCII on purpose: Arabic inside .bat blocks breaks cmd.
rem ==========================================================================
set ARGS=--dart-define=FAST_DISK=true --dart-define=FROM_APP=true
if /i "%~1"=="quick" set ARGS=%ARGS% --dart-define=SCENARIOS=2000 --dart-define=CUSTOMERS=20 --dart-define=INV_PER_CUST=3 --dart-define=CHECK_EVERY=500 --dart-define=CHECKPOINT_EVERY=1000 --dart-define=PACE=5 --dart-define=INV_ROTATE=100
if /i "%~1"=="resume" set ARGS=--dart-define=FAST_DISK=true --dart-define=RESUME=true
if /i not "%~1"=="quick" if /i not "%~1"=="resume" if not "%~1"=="" set ARGS=%ARGS% --dart-define=SEED=%~1
if not exist test_results mkdir test_results
echo.
echo  11 screens on one database. Do not close this window.
echo  The build takes 1-2 minutes before anything moves.
echo  Progress: test_results\seats\progress.txt    Save speed: test_results\seats\perf.csv
echo.
rem the coordinator + 11 screens, each screen a separate process on the same database file
set FILES=test\sync_harness\seats_test.dart test\sync_harness\seat_host_1_test.dart test\sync_harness\seat_host_2_test.dart test\sync_harness\seat_host_3_test.dart test\sync_harness\seat_host_4_test.dart test\sync_harness\seat_host_5_test.dart test\sync_harness\seat_host_6_test.dart test\sync_harness\seat_host_7_test.dart test\sync_harness\seat_host_8_test.dart test\sync_harness\seat_host_9_test.dart test\sync_harness\seat_host_10_test.dart test\sync_harness\seat_host_11_test.dart
rem keep Windows awake while the test runs (on 2026-12-05 it slept 87 minutes and broke the run)
start "keep-awake" /min powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%~dp0test\sync_harness\keep_awake.ps1"
echo  Sleep is blocked while the test runs. Closing a laptop lid still sleeps: keep it open.
echo.
call flutter test %FILES% --concurrency=12 %ARGS% --reporter expanded
set RES=%ERRORLEVEL%
echo.
if exist test_results\seats\summary.txt type test_results\seats\summary.txt
echo.
if "%RES%"=="0" goto pass
echo ===== FAIL - send Claude: test_results\seats\summary.txt and test_results\seats\perf.csv =====
echo If it stopped in the middle:  .\claude_test_marathon.bat resume
goto end
:pass
echo ===== PASS =====
echo To put the result into the program:  .\claude_install_marathon_db.bat
:end
pause
