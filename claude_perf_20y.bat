@echo off
chcp 65001 >nul
cd /d "%~dp0"
echo ============================================================
echo  حارس السرعة: محل 20 سنة (438 الف فاتورة)
echo ============================================================
if not exist "test_results\perf\big20.db" (
  echo القاعدة غير موجودة: توليدها من مخطط قاعدة الاختبار...
  if not exist "test_results\seats\debt_book.db" (
    echo STOP: لا توجد test_results\seats\debt_book.db لنسخ المخطط منها.
    exit /b 1
  )
  if not exist "test_results\perf" mkdir "test_results\perf"
  py -3 tool\perf\gen_big_shop.py test_results\seats\debt_book.db test_results\perf\big20.db 2>nul || python tool\perf\gen_big_shop.py test_results\seats\debt_book.db test_results\perf\big20.db
  if errorlevel 1 (
    echo STOP: تعذر التوليد - يلزم Python 3.
    exit /b 1
  )
)
call flutter test test\perf\twenty_years_perf_test.dart --reporter expanded
echo.
echo التقرير الكامل: test_results\perf\last_report.txt
