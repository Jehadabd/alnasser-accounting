@echo off
chcp 65001 >nul
cd /d "%~dp0"
set OUT=build\claude_check_round3.txt
set FULL=build\claude_check_round3_full.txt
echo START %date% %time% > %OUT%
echo ===== ANALYZE (errors in lib) ===== >> %OUT%
call flutter analyze --no-pub lib test\sync_harness\supplier_flows_test.dart test\sync_harness\device.dart > %FULL% 2>&1
echo ANALYZE_EXIT %errorlevel% %time% >> %OUT%
findstr /C:"error -" %FULL% >> %OUT%
echo ===== WARNINGS in files changed this session ===== >> %OUT%
findstr /C:"warning -" %FULL% | findstr /I "settings_kit acc_ui alert_settings discord_settings telegram_settings license_devices invoice_entry_layout user_management dropbox_backup firebase_sync_settings firebase_custom_setup general_settings smart_pricing_service main_screen supplier purchase vouchers_screen accounting_home accounting_settings numeric_date home_destinations app_side_nav" >> %OUT%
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
