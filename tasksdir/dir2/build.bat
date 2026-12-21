@echo off
rem ============================================================
rem  Сборка C++ обработчика processor.cpp -> processor.exe
rem  Использование:
rem    build.bat         - собрать processor.exe
rem    build.bat clean   - удалить артефакты сборки
rem  Требуется Visual Studio 2022 с компонентом C++ (MSVC).
rem ============================================================
chcp 65001 >nul
setlocal

cd /d "%~dp0"

if /i "%~1"=="clean" goto :clean

rem --- Поиск Visual Studio через vswhere ---
set "VSWHERE=%ProgramFiles(x86)%\Microsoft Visual Studio\Installer\vswhere.exe"
if not exist "%VSWHERE%" (
    echo [ОШИБКА] Не найден vswhere.exe. Установлена ли Visual Studio?
    exit /b 1
)

set "VSPATH="
for /f "usebackq tokens=*" %%i in (`"%VSWHERE%" -latest -products * -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath`) do set "VSPATH=%%i"

if not defined VSPATH (
    echo [ОШИБКА] Visual Studio с инструментами C++ не найдена.
    echo          Установите компонент "Разработка классических приложений на C++".
    exit /b 1
)

set "VCVARS=%VSPATH%\VC\Auxiliary\Build\vcvars64.bat"
if not exist "%VCVARS%" (
    echo [ОШИБКА] Не найден vcvars64.bat: "%VCVARS%"
    exit /b 1
)

rem --- Инициализация окружения MSVC ---
call "%VCVARS%" >nul
if errorlevel 1 (
    echo [ОШИБКА] Не удалось инициализировать окружение MSVC.
    exit /b 1
)

rem --- Компиляция ---
echo [Сборка] processor.cpp -^> processor.exe
cl /nologo /EHsc /O2 /std:c++17 processor.cpp /Fe:processor.exe
if errorlevel 1 (
    echo.
    echo [ОШИБКА] Компиляция завершилась с ошибкой.
    exit /b 1
)

echo.
echo [Готово] processor.exe успешно собран.
echo Далее: python app.py produce ^&^& processor.exe ^&^& python app.py verify
exit /b 0

:clean
echo [Очистка] Удаление артефактов сборки...
if exist processor.exe del /q processor.exe
if exist processor.obj del /q processor.obj
echo [Готово] Артефакты удалены.
exit /b 0
