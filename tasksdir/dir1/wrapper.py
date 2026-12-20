import os
import platform
import random
import subprocess
import time

# Количество элементов для сортировки
N = 100_000


def get_cpp_binary_name():
    # В Windows к имени файла добавляется .exe
    return "core.exe" if platform.system() == "Windows" else "./core"


def main():
    cpp_bin = get_cpp_binary_name()

    if not os.path.exists(cpp_bin):
        print(
            f"[ОШИБКА] Не найден скомпилированный файл '{cpp_bin}'. Сначала скомпилируйте core.cpp!"
        )
        return

    # 1. Генерация данных (фиксируем seed для воспроизводимости)
    random.seed(42)
    data = [random.randint(-1_000_000, 1_000_000) for _ in range(N)]
    input_str = f"{N}\n" + " ".join(map(str, data)) + "\n"

    print(f"Сгенерировано {N} случайных чисел.\n")

    # 2. Замер выполнения C++ программы как внешнего процесса
    start_cpp = time.perf_counter()
    process = subprocess.run(
        [cpp_bin],
        input=input_str,
        text=True,
        capture_output=True,
        check=True,
    )
    end_cpp = time.perf_counter()
    cpp_time = end_cpp - start_cpp

    # Парсим вывод C++ обратно в список чисел для проверки
    cpp_result = list(map(int, process.stdout.strip().split()))

    # 3. Замер выполнения на чистом Python (встроенная сортировка + формирование строки)
    start_py = time.perf_counter()
    py_sorted = sorted(data)
    py_output_str = " ".join(map(str, py_sorted))
    end_py = time.perf_counter()
    py_time = end_py - start_py

    py_result = list(map(int, py_output_str.split()))

    # 4. Проверка совпадения результатов
    is_match = cpp_result == py_result

    # 5. Вывод результатов
    print(f"Время выполнения C++ (через subprocess): {cpp_time:.4f} сек.")
    print(f"Время выполнения чистого Python:         {py_time:.4f} сек.")

    print(f"Результаты совпадают: {'ДА' if is_match else 'НЕТ'}")
    print(
        f"Проверка первых 5 элементов: C++ -> {cpp_result[:5]} | Python -> {py_result[:5]}"
    )
    print(
        f"Проверка последних 5 элементов: C++ -> {cpp_result[-5:]} | Python -> {py_result[-5:]}"
    )


if __name__ == "__main__":
    main()