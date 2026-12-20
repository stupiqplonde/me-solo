#!/usr/bin/env sh
# Обёртка для safeclean (Linux/macOS).
#  * С аргументами работает как обычный запуск:
#      ./clean.sh /path/to/dir tmp --recursive --apply
#  * Без аргументов (двойной клик / ярлык) спрашивает параметры и показывает
#    результат в конце, чтобы окно терминала не закрылось сразу.

set -u
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
EXE="$SCRIPT_DIR/build/safeclean"

if [ ! -x "$EXE" ]; then
    echo "Ошибка: не найден $EXE. Сначала выполните: ./build.sh" >&2
    exit 1
fi

if [ "$#" -gt 0 ]; then
    exec "$EXE" "$@"
fi

cd "$SCRIPT_DIR" || exit 1
printf '%s\n' '============================================================'
printf '%s\n' ' safeclean — безопасная очистка папки по расширению'
printf '%s\n' '============================================================'
printf '\n'

printf 'Папка для очистки: '
IFS= read -r TARGET || TARGET=""
if [ -z "$TARGET" ]; then
    echo "Папка не указана. Отмена."
    exit 2
fi

printf 'Расширение файлов (например, tmp): '
IFS= read -r FILE_EXT || FILE_EXT=""
if [ -z "$FILE_EXT" ]; then
    echo "Расширение не указано. Отмена."
    exit 2
fi

printf 'Обходить вложенные папки? [y/N]: '
IFS= read -r DEEP || DEEP=""
REC=""
case "$DEEP" in
    y|Y|yes|YES) REC="--recursive" ;;
esac

printf '\n'
printf '%s\n' 'Режим:'
printf '%s\n' '  1 - предпросмотр, ничего не менять [по умолчанию]'
printf '%s\n' '  2 - переместить найденные файлы в бэкап'
printf '%s\n' '  3 - удалить найденные файлы БЕЗВОЗВРАТНО'
printf 'Выберите режим [1]: '
IFS= read -r MODE || MODE=""
[ -n "$MODE" ] || MODE=1

RC=0
if [ "$MODE" = "3" ]; then
    printf '\n%s\n' 'ВНИМАНИЕ: файлы будут удалены без возможности восстановления.'
    printf 'Для подтверждения введите YES: '
    IFS= read -r OK || OK=""
    if [ "$OK" != "YES" ]; then
        echo "Отменено пользователем."
        RC=2
    else
        # $REC намеренно без кавычек: это либо пустая строка, либо один флаг.
        "$EXE" "$TARGET" "$FILE_EXT" $REC --apply --hard-delete
        RC=$?
    fi
elif [ "$MODE" = "2" ]; then
    "$EXE" "$TARGET" "$FILE_EXT" $REC --apply
    RC=$?
else
    "$EXE" "$TARGET" "$FILE_EXT" $REC --dry-run
    RC=$?
fi

printf '\nКод возврата: %s\n' "$RC"
if [ -t 0 ]; then
    printf 'Нажмите Enter для выхода...'
    IFS= read -r _ || true
fi
exit "$RC"
