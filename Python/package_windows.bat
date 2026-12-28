@echo off
rem 在 Windows 上打包 QcoreScanKit 水印工具为独立应用目录（自带 Python 环境）。
rem 用法：双击本文件，或在命令行执行 package_windows.bat [--no-archive]
setlocal
cd /d "%~dp0"

where py >nul 2>nul
if %errorlevel%==0 (
    py -3 packaging\package.py %*
    goto :done
)
where python >nul 2>nul
if %errorlevel%==0 (
    python packaging\package.py %*
    goto :done
)
echo 未找到 Python 3，请先安装 Python 3.9-3.14（安装时勾选 tcl/tk 与 Add Python to PATH）。
set EXIT_CODE=1
goto :end

:done
set EXIT_CODE=%errorlevel%

:end
if not "%EXIT_CODE%"=="0" (
    echo.
    echo 打包失败，退出码 %EXIT_CODE%。
)
pause
exit /b %EXIT_CODE%