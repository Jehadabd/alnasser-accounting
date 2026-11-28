@echo off
chcp 65001 >nul
cd /d "%~dp0"
rem 🌐 نسخة المتصفح (الآيفون) التي تخدمها حاسبة السيرفر — تُبنى ثم تُنسخ إلى مجلد web_terminal بجانب البرنامج
echo START %date% %time% > build\claude_build_web.txt
call flutter build web --release --no-web-resources-cdn -o build\web_terminal >> build\claude_build_web.txt 2>&1
if errorlevel 1 goto fail
for %%D in (Debug Release) do if exist build\windows\x64\runner\%%D (
  if exist build\windows\x64\runner\%%D\web_terminal rmdir /s /q build\windows\x64\runner\%%D\web_terminal
  xcopy /e /i /q /y build\web_terminal build\windows\x64\runner\%%D\web_terminal >> build\claude_build_web.txt
)
echo EXIT 0 %time% >> build\claude_build_web.txt
goto :eof
:fail
echo EXIT %errorlevel% %time% >> build\claude_build_web.txt
