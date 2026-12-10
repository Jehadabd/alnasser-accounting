@echo off
chcp 65001 >nul
cd /d "%~dp0"
echo START %date% %time% > build\claude_analyze_accounting.txt
call flutter analyze --no-pub lib >> build\claude_analyze_accounting.txt 2>&1
echo ANALYZE_EXIT %errorlevel% %time% >> build\claude_analyze_accounting.txt
echo.
echo DONE - results in build\claude_analyze_accounting.txt
pause
