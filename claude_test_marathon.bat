@echo off
chcp 65001 >nul
setlocal EnableDelayedExpansion
cd /d "%~dp0"
rem ==========================================================================
rem  claude_test_marathon.bat          = التشغيل الكامل: 100 عميل × 10 فواتير × تعديلان،
rem                                      ثم فاتورة واحدة بين الأسماء 100,000 سيناريو، وباقي البرنامج بينها
rem  claude_test_marathon.bat quick    = تجربة قصيرة (20 عميل، 1000 سيناريو) للتأكد قبل الطويل
rem  claude_test_marathon.bat resume   = إكمال تشغيل انقطع من آخر نقطة حفظ (كل 2000 سيناريو)
rem  claude_test_marathon.bat 123456   = بقرعة محددة لإعادة خطأ ظهر بالضبط
rem  لا يلمس قاعدة البرنامج: كل شيء في test_results\marathon\
rem  امنع الحاسوب من النوم أثناء التشغيل الطويل
rem ==========================================================================
set ARGS=--dart-define=FAST_DISK=true
set MODE=كامل
if /i "%~1"=="quick" (
  set ARGS=!ARGS! --dart-define=CUSTOMERS=20 --dart-define=INV_PER_CUST=3 --dart-define=SCENARIOS=1000 --dart-define=CHECK_EVERY=250 --dart-define=CHECKPOINT_EVERY=500
  set MODE=قصير
) else if /i "%~1"=="resume" (
  set ARGS=!ARGS! --dart-define=RESUME=true
  set MODE=استئناف
) else if not "%~1"=="" (
  set ARGS=!ARGS! --dart-define=SEED=%~1
)
if not exist test_results mkdir test_results
if not exist test_results\marathon mkdir test_results\marathon
for /f "tokens=1-3 delims=/:. " %%a in ("%time: =0%") do set T=%%a%%b%%c
set OUT=test_results\marathon\run_%date:~-4%%date:~-7,2%%date:~-10,2%_!T!.txt
set PROG=test_results\marathon\progress.txt
set DONE=test_results\marathon\done.txt
set SUMMARY=test_results\marathon\summary.txt
del /q %DONE% 2>nul
echo الماراثون (!MODE!) — السجل الكامل في %OUT%
echo لا تغلق النافذة. البناء يأخذ دقيقة أو اثنتين قبل أن يظهر العداد.
echo سرعة الحفظ مع الوقت: test_results\marathon\perf.csv
echo.
start "" /b cmd /c "flutter test test\sync_harness\marathon_test.dart !ARGS! --reporter expanded > %OUT% 2>&1 && (echo ok> %DONE%) || (echo fail> %DONE%)"
set LAST=
set /a TICK=0
:wait
timeout /t 5 /nobreak >nul
set /a TICK+=1
if exist %PROG% (
  set P=
  set /p P=<%PROG%
  title !P!
  set /a M=TICK %% 12
  if "!M!"=="1" if not "!P!"=="!LAST!" (
    echo   !P!
    set LAST=!P!
  )
)
if not exist %DONE% goto wait
set RES=
set /p RES=<%DONE%
echo.
if exist %SUMMARY% type %SUMMARY%
echo.
if /i "!RES!"=="ok" (
  title نجح
  echo ===== نجح الماراثون =====
) else (
  title هنا وقع خطأ
  echo ===== هنا وقع خطأ — أرسل لـClaude الملفات %SUMMARY% و %OUT% و perf.csv =====
  echo إن توقف في المنتصف: claude_test_marathon.bat resume يكمل من آخر نقطة حفظ
)
pause
