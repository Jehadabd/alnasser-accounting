@echo off
chcp 65001 >nul
cd /d "%~dp0"
set OUT=build\claude_check_round5.txt
set FULL=build\claude_check_round5_full.txt
echo START %date% %time% > %OUT%
echo ===== ANALYZE (errors) ===== >> %OUT%
call flutter analyze --no-pub lib test\reports test\invoice_entry_layout_test.dart > %FULL% 2>&1
echo ANALYZE_EXIT %errorlevel% %time% >> %OUT%
findstr /C:"error -" %FULL% >> %OUT%
echo ===== WARNINGS in files changed (rounds 4-5) ===== >> %OUT%
findstr /C:"warning -" %FULL% | findstr /I "create_invoice invoice_entry_layout overdue_debts customer_details invoice_sync report_kit reports_service sales_facts currency_impact report_parts reports_screen daily_report weekly_report monthly_report yearly_report yearly_insights returns_report invoice_details_screen product_report people_reports person_details person_month dashboard_screen main_screen purchase_service transactions_list_dialog doc_lines inventory_screen home_screen edit_invoices sales_return usd_cost usd_reprice item_card_editor customer_dao invoice_dao currency_voucher erp_schema" >> %OUT%
echo ===== TEST reports ===== >> %OUT%
call flutter test --no-pub test\reports >> %OUT% 2>&1
echo TEST_REPORTS_EXIT %errorlevel% %time% >> %OUT%
echo ===== TEST invoice entry layout (Enter order) ===== >> %OUT%
call flutter test --no-pub test\invoice_entry_layout_test.dart >> %OUT% 2>&1
echo TEST_LAYOUT_EXIT %errorlevel% %time% >> %OUT%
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
