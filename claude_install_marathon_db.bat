@echo off
chcp 65001 >nul
setlocal EnableDelayedExpansion
cd /d "%~dp0"
rem ==========================================================================
rem  claude_install_marathon_db.bat
rem  يضع ناتج الماراثون مكان قاعدة البرنامج:
rem    بعد «single»: test_results\marathon\debt_book.db
rem    بعد المسارات المتوازية: مسار واحد فقط (كل مسار قاعدة مستقلة لا تُدمج) —
rem    claude_install_marathon_db.bat     = المسار 1
rem    claude_install_marathon_db.bat 3   = المسار 3
rem  قاعدة البرنامج الحالية لا تُحذف: تُنقل أولاً إلى test_results\app_db_before_install\
rem  لا يغيّر أي إعداد ولا الترخيص
rem ==========================================================================
set MODE=lanes
if exist "%~dp0test_results\marathon_mode.txt" (
  set /p SAVED=<"%~dp0test_results\marathon_mode.txt"
  for /f "tokens=1" %%a in ("!SAVED!") do set MODE=%%a
)
set LANE=1
if not "%~1"=="" set LANE=%~1
if "!MODE!"=="single" (
  set "SRC=%~dp0test_results\marathon\debt_book.db"
) else (
  set "SRC=%~dp0test_results\marathon_lane!LANE!\debt_book.db"
)
echo الناتج الذي سيُثبَّت: !SRC!
set "DST=%APPDATA%\Alnaser\AlnaserAccounting"
if not exist "!SRC!" (
  echo هنا وقع خطأ: لا توجد قاعدة ماراثون. شغّل claude_test_marathon.bat حتى ينتهي أولاً.
  pause
  exit /b 1
)
if not exist "%DST%\" (
  echo هنا وقع خطأ: مجلد البرنامج غير موجود: %DST%
  pause
  exit /b 1
)
tasklist /FI "IMAGENAME eq debt_book.exe" 2>nul | find /I "debt_book.exe" >nul
if not errorlevel 1 (
  echo البرنامج مفتوح. أغلقه تماماً ثم شغّل هذا الملف من جديد.
  pause
  exit /b 1
)
set SYNC=?
for /f "usebackq delims=" %%v in (`powershell -NoProfile -Command "try { $j = Get-Content -Raw -Encoding UTF8 '%DST%\shared_preferences.json' | ConvertFrom-Json; [string]$j.'flutter.firebase_sync_enabled' } catch { 'ERR' }"`) do set "SYNC=%%v"
if /i "!SYNC!"=="True" (
  echo توقف: مزامنة Firebase مفعّلة على هذا الجهاز.
  echo لو ثُبّتت القاعدة سيرفع البرنامج عشرات آلاف تعديلات الاختبار إلى السحابة والأجهزة الأخرى.
  echo افتح البرنامج، أوقف المزامنة من إعداداتها، أغلقه، ثم شغّل هذا الملف من جديد.
  pause
  exit /b 1
)
if exist "%DST%\demo_mode.flag" (
  echo تنبيه: الوضع التجريبي مفعّل — البرنامج سيفتح القاعدة التجريبية لا هذه. أوقفه من البرنامج بعد التثبيت.
)
if exist "!SRC!-wal" (
  echo هنا وقع خطأ: بجانب قاعدة الماراثون ملف wal — الاختبار لم يُغلق القاعدة. لم يتغير شيء.
  pause
  exit /b 1
)
for /f "tokens=1-3 delims=/:. " %%a in ("%time: =0%") do set T=%%a%%b%%c
set "BAK=%~dp0test_results\app_db_before_install\%date:~-4%%date:~-7,2%%date:~-10,2%_!T!"
echo.
echo قاعدة البرنامج الحالية تُنقل (لا تُحذف) إلى:
echo    !BAK!
for %%f in ("%DST%\debt_book.db" "%DST%\debt_book.db-wal" "%DST%\debt_book.db-shm") do if exist %%f echo    %%~nxf   %%~zf بايت   آخر تعديل %%~tf
echo وتوضع مكانها قاعدة الماراثون:
for %%f in ("!SRC!") do echo    %%~f   %%~zf بايت   آخر تعديل %%~tf
echo تنبيه: أي عمل أدخلته في البرنامج بعد بدء الماراثون لن يكون في القاعدة الجديدة (يبقى في النسخة المنقولة).
echo.
set ANS=
set /p ANS=للمتابعة اكتب INSTALL ثم Enter: 
if not "!ANS!"=="INSTALL" (
  echo أُلغي. لم يتغير شيء.
  pause
  exit /b 0
)
mkdir "!BAK!" 2>nul
for %%x in (db db-wal db-shm) do (
  if exist "%DST%\debt_book.%%x" (
    move /y "%DST%\debt_book.%%x" "!BAK!\debt_book.%%x" >nul
    if exist "%DST%\debt_book.%%x" (
      echo هنا وقع خطأ: تعذّر نقل debt_book.%%x — هل البرنامج ما زال مفتوحاً؟
      echo ما نُقل حتى الآن موجود في !BAK! — أعده يدوياً قبل فتح البرنامج.
      pause
      exit /b 1
    )
  )
)
copy /y "!SRC!" "%DST%\debt_book.db" >nul
if errorlevel 1 (
  echo هنا وقع خطأ: فشل نسخ قاعدة الماراثون. القاعدة القديمة في !BAK! — أعدها إلى %DST% قبل فتح البرنامج.
  pause
  exit /b 1
)
for %%f in ("%DST%\debt_book.db") do echo تم: %%~f   %%~zf بايت
echo القاعدة القديمة محفوظة في: !BAK!
echo.
echo افتح البرنامج: ستجد 100 عميل (أحمد الجبوري، محمد الجبوري، ...)، مواد «مادة الماراثون»، موردي الماراثون، السندات والقيود.
pause
