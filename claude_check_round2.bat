@echo off
chcp 65001 >nul
cd /d "%~dp0"
set OUT=build\claude_check_round2.txt
echo START %date% %time% > %OUT%
echo ===== ANALYZE ===== >> %OUT%
call flutter analyze --no-pub lib test\sync_harness\supplier_flows_test.dart test\sync_harness\device.dart >> %OUT% 2>&1
echo ANALYZE_EXIT %errorlevel% %time% >> %OUT%
echo ===== TEST suppliers ===== >> %OUT%
call flutter test --no-pub test\sync_harness\supplier_flows_test.dart >> %OUT% 2>&1
echo TEST_SUPPLIERS_EXIT %errorlevel% %time% >> %OUT%
echo ===== TEST accounting ===== >> %OUT%
call flutter test --no-pub test\accounting >> %OUT% 2>&1
echo TEST_ACCOUNTING_EXIT %errorlevel% %time% >> %OUT%
echo DONE %date% %time% >> %OUT%
echo.
echo DONE - results in %OUT%
pause
