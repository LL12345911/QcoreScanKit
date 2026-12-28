@echo off
rem 一键在 Windows 上生成 macOS、Windows、Linux 三套自带运行环境的独立应用。
setlocal
chcp 65001 >nul
cd /d "%~dp0"
if exist ".venv\Scripts\python.exe" (
    ".venv\Scripts\python.exe" packaging\package.py %* --target all
    goto :done
)
where py >nul 2>nul
if %errorlevel%==0 (
    py -3.12 packaging\package.py %* --target all
    goto :done
)
where python >nul 2>nul
if %errorlevel%==0 (
    python packaging\package.py %* --target all
    goto :done
)
echo 未找到 Python 3.12。
set EXIT_CODE=1
goto :end
:done
set EXIT_CODE=%errorlevel%
:end
if not "%EXIT_CODE%"=="0" echo 打包失败，退出码 %EXIT_CODE%。
if /i not "%QCORE_NO_PAUSE%"=="1" pause
exit /b %EXIT_CODE%
