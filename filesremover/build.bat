@echo off
setlocal EnableExtensions
chcp 65001 >nul
cd /d "%~dp0"
if not exist "build" mkdir "build"

where cl >nul 2>nul
if not errorlevel 1 goto :msvc

where g++ >nul 2>nul
if not errorlevel 1 goto :gcc

rem Если cl/g++ не в PATH, ищем Visual Studio Build Tools через vswhere.
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
if not exist "%VSWHERE%" goto :nocompiler
for /f "usebackq delims=" %%I in (`"%VSWHERE%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VSDIR=%%I"
if not defined VSDIR goto :nocompiler
if not exist "%VSDIR%\VC\Auxiliary\Build\vcvars64.bat" goto :nocompiler
call "%VSDIR%\VC\Auxiliary\Build\vcvars64.bat" >nul
if errorlevel 1 goto :fail

:msvc
echo [build] Компилятор: MSVC cl
cl /nologo /std:c++17 /EHsc /utf-8 /W4 /O2 src\main.cpp /Fe:build\safeclean.exe /Fo:build\
if errorlevel 1 goto :fail
echo [build] Готово: build\safeclean.exe
exit /b 0

:gcc
echo [build] Компилятор: g++ (MinGW)
g++ -std=c++17 -O2 -Wall -Wextra -Wpedantic -o build\safeclean.exe src\main.cpp
if errorlevel 1 goto :fail
echo [build] Готово: build\safeclean.exe
exit /b 0

:nocompiler
echo [build] Не найден компилятор C++.
echo Установите Visual Studio Build Tools с компонентом "C++ Build Tools" или MinGW-w64 (g++).
goto :fail

:fail
echo [build] СБОРКА НЕ УДАЛАСЬ.
exit /b 1
