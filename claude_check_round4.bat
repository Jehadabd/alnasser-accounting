@echo off
chcp 65001 >nul
cd /d "%~dp0"
set OUT=build\claude_check_round4.txt
set FULL=build\claude_check_round4_full.txt
echo START %date% %time% > %OUT%
echo ===== ANALYZE (errors) ===== >> %OUT%
call flutter analyze --no-pub lib test\reports > %FULL% 2>&1
echo ANALYZE_EXIT %errorlevel% %time% >> %OUT%
findstr /C:"error -" %FULL% >> %OUT%
echo ===== WARNINGS in files changed this round ===== >> %OUT%
findstr /C:"warning -" %FULL% | findstr /I "report_kit reports_service sales_facts currency_impact report_parts reports_screen daily_report weekly_report monthly_report yearly_report yearly_insights returns_report invoice_details_screen product_report people_reports person_details person_month dashboard_screen main_screen purchase_service transactions_list_dialog doc_lines inventory_screen" >> %OUT%
echo ===== TEST reports ===== >> %OUT%
call flutter test --no-pub test\reports >> %OUT% 2>&1
echo TEST_REPORTS_EXIT %errorlevel% %time% >> %OUT%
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
