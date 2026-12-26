@echo off
setlocal
rem Use the runner's installed SDK with the same clang-cl flags as test-windows-libc.sh.
for /f "usebackq tokens=*" %%i in (`"%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "vs=%%i"
if not defined vs exit /b 1
call "%vs%\Common7\Tools\VsDevCmd.bat" -arch=x64 -host_arch=x64 || exit /b 1
clang-cl /nologo /c /O2 /GS- /Zl tools\windows\static-compiler\crt-free-start.cpp tests\cases\windows\libc\cookie.cpp || exit /b 1
lld-link /nologo /out:cookie.exe /entry:wmainCRTStartup /subsystem:console /nodefaultlib crt-free-start.obj cookie.obj kernel32.lib || exit /b 1
cookie.exe
exit /b %errorlevel%
