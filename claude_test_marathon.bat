@echo off
chcp 65001 >nul
setlocal EnableDelayedExpansion
cd /d "%~dp0"
rem ==========================================================================
rem  claude_test_marathon.bat          = الأسرع: 4 مسارات متوازية على 4 أنوية، كل مسار بقاعدته:
rem                                      100 عميل × 10 فواتير × تعديلان + فاتورة واحدة 25,000 سيناريو
rem                                      (المجموع 100,000 سيناريو على 4 فواتير)
rem  claude_test_marathon.bat single   = كما طُلب حرفياً: فاتورة واحدة 100,000 سيناريو (أبطأ بكثير)
rem  claude_test_marathon.bat quick    = تجربة قصيرة بمسارين للتأكد قبل الطويل
rem  claude_test_marathon.bat resume   = إكمال تشغيل انقطع من آخر نقطة حفظ (بنفس طريقته)
rem  claude_test_marathon.bat 123456   = بقرعة محددة (مع الطريقة الافتراضية)
rem  يبدأ من نسخة من قاعدة البرنامج الحالية (والبرنامج مغلق) ويضيف كل شيء فوقها.
rem  قاعدة البرنامج لا تُفتح أثناء الاختبار. بعده: claude_install_marathon_db.bat يضع الناتج مكانها.
rem  امنع الحاسوب من النوم، ولا تعمل على البرنامج حتى التثبيت.
rem ==========================================================================
set "MODEFILE=test_results\marathon_mode.txt"
set MODE=lanes
set LANES=4
set RESUMING=0
set EXTRA=
if /i "%~1"=="single" (
  set MODE=single
) else if /i "%~1"=="quick" (
  set LANES=2
  set EXTRA=--dart-define=CUSTOMERS=20 --dart-define=INV_PER_CUST=3 --dart-define=SCENARIOS=1000 --dart-define=CHECK_EVERY=250 --dart-define=CHECKPOINT_EVERY=250
) else if /i "%~1"=="resume" (
  set RESUMING=1
  if not exist "%MODEFILE%" (
    echo هنا وقع خطأ: لا يوجد تشغيل سابق لإكماله.
    pause
    exit /b 1
  )
  set /p SAVED=<"%MODEFILE%"
  for /f "tokens=1,2,*" %%a in ("!SAVED!") do (
    set MODE=%%a
    set LANES=%%b
    set "EXTRA=%%c"
  )
  set "EXTRA=!EXTRA! --dart-define=RESUME=true"
) else if not "%~1"=="" (
  set EXTRA=--dart-define=SEED=%~1
)
if not exist test_results mkdir test_results

rem ── الملفات والذاكرة حسب الطريقة (16 جيجا: 4 مسارات × 2 جيجا ذاكرة SQLite + البرنامج نفسه) ──
if "!MODE!"=="single" (
  set "FILES=test\sync_harness\marathon_test.dart"
  set "MEM=--dart-define=CACHE_MB=4096 --dart-define=MMAP_MB=4096"
  set "DIRS=test_results\marathon"
) else (
  set FILES=
  set DIRS=
  for /l %%i in (1,1,!LANES!) do (
    set "FILES=!FILES! test\sync_harness\marathon_lane%%i_test.dart"
    set "DIRS=!DIRS! test_results\marathon_lane%%i"
  )
  set "MEM=--dart-define=LANES=!LANES! --dart-define=CACHE_MB=1024 --dart-define=MMAP_MB=1024"
)
if "!RESUMING!"=="0" (
  >"%MODEFILE%" echo !MODE! !LANES! !EXTRA!
)

set "SRCDIR=test_results\marathon_source"
if exist "!SRCDIR!" rmdir /s /q "!SRCDIR!"
if "!RESUMING!"=="0" (
  tasklist /FI "IMAGENAME eq debt_book.exe" 2>nul | find /I "debt_book.exe" >nul
  if not errorlevel 1 (
    echo البرنامج مفتوح. أغلقه تماماً ثم شغّل هذا الملف من جديد — نسخ قاعدته وهو يعمل قد يأخذ نسخة ناقصة.
    pause
    exit /b 1
  )
  set "APPDB=%APPDATA%\Alnaser\AlnaserAccounting"
  if exist "!APPDB!\debt_book.db" (
    mkdir "!SRCDIR!"
    copy /y "!APPDB!\debt_book.db" "!SRCDIR!\debt_book.db" >nul
    if errorlevel 1 (
      echo هنا وقع خطأ: تعذّر نسخ قاعدة البرنامج. لم يبدأ شيء.
      pause
      exit /b 1
    )
    if exist "!APPDB!\debt_book.db-wal" copy /y "!APPDB!\debt_book.db-wal" "!SRCDIR!\debt_book.db-wal" >nul
    if exist "!APPDB!\debt_book.db-shm" copy /y "!APPDB!\debt_book.db-shm" "!SRCDIR!\debt_book.db-shm" >nul
    set "EXTRA=!EXTRA! --dart-define=SOURCE_DB=!SRCDIR!\debt_book.db"
    echo يبدأ من نسخة من قاعدة البرنامج: !APPDB!\debt_book.db
  ) else (
    echo لا توجد قاعدة للبرنامج في !APPDB! — يبدأ من قاعدة فارغة.
  )
  if exist "!APPDB!\demo_mode.flag" echo تنبيه: الوضع التجريبي مفعّل في البرنامج — بعد التثبيت أوقفه ليفتح القاعدة الحقيقية.
)

for /f "tokens=1-3 delims=/:. " %%a in ("%time: =0%") do set T=%%a%%b%%c
set OUT=test_results\marathon_run_%date:~-4%%date:~-7,2%%date:~-10,2%_!T!.txt
set DONE=test_results\marathon_done.txt
del /q %DONE% 2>nul
for %%d in (!DIRS!) do del /q "%%d\progress.txt" 2>nul
if "!MODE!"=="single" (
  echo الماراثون: فاتورة واحدة — السجل الكامل في %OUT%
) else (
  echo الماراثون: !LANES! مسارات متوازية — السجل الكامل في %OUT%
)
echo لا تغلق النافذة. البناء يأخذ دقيقة أو اثنتين قبل أن يظهر العداد.
echo.
start "" /b cmd /c "flutter test !FILES! --concurrency=!LANES! !MEM! --dart-define=FAST_DISK=true !EXTRA! --reporter expanded > %OUT% 2>&1 && (echo ok> %DONE%) || (echo fail> %DONE%)"
set /a TICK=0
:wait
timeout /t 5 /nobreak >nul
set /a TICK+=1
set /a M=TICK %% 24
if "!M!"=="1" (
  set TL=
  for %%d in (!DIRS!) do (
    if exist "%%d\progress.txt" (
      set P=
      set /p P=<"%%d\progress.txt"
      echo   %%~nxd: !P!
      if not defined TL set "TL=!P!"
    )
  )
  if defined TL title !TL!
)
if not exist %DONE% goto wait
if exist "!SRCDIR!" rmdir /s /q "!SRCDIR!"
set RES=
set /p RES=<%DONE%
echo.
for %%d in (!DIRS!) do if exist "%%d\summary.txt" (
  echo ===== %%~nxd =====
  type "%%d\summary.txt"
)
echo.
if /i "!RES!"=="ok" (
  title نجح
  echo ===== نجح الماراثون =====
) else (
  title هنا وقع خطأ
  echo ===== هنا وقع خطأ — أرسل لـClaude ملفات summary.txt و perf.csv من مجلدات test_results\marathon* والسجل %OUT% =====
  echo إن توقف في المنتصف: claude_test_marathon.bat resume يكمل من آخر نقطة حفظ
)
echo لوضع الناتج في البرنامج: claude_install_marathon_db.bat
pause
