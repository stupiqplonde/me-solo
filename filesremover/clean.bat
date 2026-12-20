@echo off
setlocal EnableExtensions
rem <nul обязателен: иначе chcp при перенаправленном вводе «съедает» stdin
rem и следующие за ним set /p получают пустые значения.
chcp 65001 <nul >nul
set "SCRIPT_DIR=%~dp0"
set "EXE=%SCRIPT_DIR%build\safeclean.exe"

if not exist "%EXE%" (
    echo [ОШИБКА] Не найден "%EXE%".
    echo Сначала соберите утилиту: build.bat
    pause
    exit /b 1
)

rem Режим из терминала: clean.bat "C:\temp" tmp --recursive --apply
if not "%~1"=="" (
    "%EXE%" %*
    exit /b %ERRORLEVEL%
)

rem Интерактивный режим: двойной клик по clean.bat или ярлык на него.
pushd "%SCRIPT_DIR%" || exit /b 1
echo  safeclean — безопасная очистка папки по расширению
echo.
set "TARGET="
set /p "TARGET=Папка для очистки (можно перетащить папку в окно): "
if not defined TARGET (
    echo Папка не указана. Отмена.
    popd
    pause
    exit /b 2
)
set "TARGET=%TARGET:"=%"
if not defined TARGET (
    echo Папка не указана. Отмена.
    popd
    pause
    exit /b 2
)

set "FILE_EXT="
set /p "FILE_EXT=Расширение файлов, например pdf: "
if not defined FILE_EXT (
    echo Расширение не указано. Отмена.
    popd
    pause
    exit /b 2
)

set "DEEP="
set /p "DEEP=Обходить вложенные папки? [y/N]: "
set "REC="
if /i "%DEEP%"=="y" set "REC=--recursive"

echo.
echo Режим:
echo   1 - предпросмотр, ничего не менять [по умолчанию]
echo   2 - переместить найденные файлы в бэкап
echo   3 - удалить найденные файлы БЕЗВОЗВРАТНО
set "MODE=1"
set /p "MODE=Выберите режим [1]: "

if "%MODE%"=="3" goto :hard
if "%MODE%"=="2" goto :backup

"%EXE%" "%TARGET%" "%FILE_EXT%" %REC% --dry-run
set "RC=%ERRORLEVEL%"
goto :done

:backup
"%EXE%" "%TARGET%" "%FILE_EXT%" %REC% --apply
set "RC=%ERRORLEVEL%"
goto :done

:hard
echo.
echo ВНИМАНИЕ: файлы будут удалены без возможности восстановления.
set "OK="
set /p "OK=Для подтверждения введите YES: "
if /i not "%OK%"=="YES" (
    echo Отменено пользователем.
    set "RC=2"
    goto :done
)
"%EXE%" "%TARGET%" "%FILE_EXT%" %REC% --apply --hard-delete
set "RC=%ERRORLEVEL%"

:done
echo.
echo Код возврата: %RC%
popd
pause
exit /b %RC%
