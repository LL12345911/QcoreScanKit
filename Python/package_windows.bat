@echo off
rem 构建 Windows 独立应用（自带 Python + PySide6 运行环境）。
rem 支持在 Windows 原生构建，也可在 macOS/Linux 上交叉组装（运行 package_all.sh 或 python3 packaging/package.py --target windows）。
rem 用法：package_windows.bat [--arch auto|all|x64|arm64|x64,arm64] [--no-archive] [--cross-only]
setlocal
chcp 65001 >nul
cd /d "%~dp0"

if exist ".venv\Scripts\python.exe" (
    ".venv\Scripts\python.exe" packaging\package.py %* --target windows
    goto :done
)
where py >nul 2>nul
if %errorlevel%==0 (
    py -3.12 packaging\package.py %* --target windows
    goto :done
)
where python >nul 2>nul
if %errorlevel%==0 (
    python packaging\package.py %* --target windows
    goto :done
)
echo 未找到 Python 3.12，请先安装 Python 3.12 或通过 PACKAGE_PYTHON 指定解释器。
set EXIT_CODE=1
goto :end

:done
set EXIT_CODE=%errorlevel%

:end
if not "%EXIT_CODE%"=="0" (
    echo.
    echo 打包失败，退出码 %EXIT_CODE%。
)
if /i not "%QCORE_NO_PAUSE%"=="1" pause
exit /b %EXIT_CODE%
