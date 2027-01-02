@echo off
setlocal
set "VSROOT=C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools"
set "CMAKE_ROOT=%VSROOT%\Common7\IDE\CommonExtensions\Microsoft\CMake"
set "PATH=C:\Program Files (x86)\Microsoft Visual Studio\Installer;%PATH%"
call "%VSROOT%\VC\Auxiliary\Build\vcvars64.bat" || exit /b 1
set "PATH=%CMAKE_ROOT%\Ninja;%PATH%"
set "SOURCE=%~dp0."
set "BUILD=%~dp0build"
"%CMAKE_ROOT%\CMake\bin\cmake.exe" -S "%SOURCE%" -B "%BUILD%" -G Ninja -DCMAKE_BUILD_TYPE=Release || exit /b 1
"%CMAKE_ROOT%\CMake\bin\cmake.exe" --build "%BUILD%" || exit /b 1
"%CMAKE_ROOT%\CMake\bin\ctest.exe" --test-dir "%BUILD%" --output-on-failure
exit /b %errorlevel%

