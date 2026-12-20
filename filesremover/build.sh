#!/usr/bin/env sh
# Сборка safeclean без IDE (Linux/macOS). Требуется компилятор с C++17.
set -eu
cd "$(dirname "$0")"
mkdir -p build
CXX="${CXX:-c++}"
echo "[build] Компилятор: $CXX"
"$CXX" -std=c++17 -O2 -Wall -Wextra -Wpedantic -o build/safeclean src/main.cpp
echo "[build] Готово: build/safeclean"
