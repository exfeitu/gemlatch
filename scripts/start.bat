@echo off
setlocal EnableExtensions
chcp 65001 >nul

rem GemLatch Windows double-click launcher.
rem Ships in the extraction root of the Windows release and calls scripts\start.ps1.

set "WORKSPACE="

echo ============================================
echo   GemLatch - Gemini Web MCP Gateway Launcher
echo ============================================
echo.

echo 直接回车使用已配置或上次的工作区，首次默认使用 gemlatch.exe 所在目录。
echo 如需更改，请输入或拖入项目目录:
set /p "WORKSPACE="

rem 去掉路径两端可能存在的双引号（拖入目录时通常带引号）。
if defined WORKSPACE set "WORKSPACE=%WORKSPACE:"=%"

rem 安全剥离末尾多余的反斜杠 \（仅保留类似 C:\ 盘符根的 \），避免 "D:\repo\" 传入 PowerShell 时转义闭合引号。
:strip_trailing_bs
if not defined WORKSPACE goto after_strip_bs
if "%WORKSPACE:~-1%"=="\" (
    if not "%WORKSPACE:~1,2%"==":\" goto do_strip_bs
    if not "%WORKSPACE:~3,1%"=="" goto do_strip_bs
)
goto after_strip_bs
:do_strip_bs
set "WORKSPACE=%WORKSPACE:~0,-1%"
goto strip_trailing_bs
:after_strip_bs

if not exist "%~dp0scripts\start.ps1" (
    echo.
    echo [错误] 找不到 scripts\start.ps1，请确认压缩包已完整解压。
    pause
    exit /b 1
)

echo.
echo 正在启动 GemLatch，工作区:
if defined WORKSPACE (echo     "%WORKSPACE%") else (echo     自动选择已配置的工作区或程序目录)
echo.
echo 启动成功后，完整私密 MCP URL 会写入 .runtime\current-mcp-url.txt，默认不复制到剪贴板。
echo.

powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0scripts\start.ps1" -Workspace "%WORKSPACE%" %*
set "RC=%ERRORLEVEL%"

echo.
if not "%RC%"=="0" (
    echo [失败] 启动脚本以退出码 %RC% 结束，请查看上方报错信息。
) else (
    echo [完成] 启动脚本已结束。
)
pause
endlocal
