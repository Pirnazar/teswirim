@echo off
rem Runs the Swift toolchain inside the Visual Studio x64 environment (needed for UCRT/Windows SDK headers).
rem Usage: Tools\swift-win.cmd build ^| test ^| run LiveCheck
setlocal
set "VCVARS=C:\Program Files\Microsoft Visual Studio\2022\Community\VC\Auxiliary\Build\vcvars64.bat"
if not exist "%VCVARS%" for /f "usebackq delims=" %%i in (`"%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" -latest -property installationPath`) do set "VCVARS=%%i\VC\Auxiliary\Build\vcvars64.bat"
call "%VCVARS%" >nul || exit /b 1
cd /d "%~dp0.."
swift %*
