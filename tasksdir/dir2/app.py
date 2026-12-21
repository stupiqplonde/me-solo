import os
import sys

TASKS_FILE = "tasks.txt"
ANSWERS_FILE = "answers.txt"

TASKS = [
    "SUM 10 20 30 40",
    "SORT 9 2 7 1 5",
    "MAX 4 18 9 22 7",
    "MIN 4 18 9 -5 7",
    "AVG 10 20 30 40",
    "REV hello_cpp",
    "MUL 6 7",
]


def produce_tasks():
    with open(TASKS_FILE, "w", encoding="utf-8") as f:
        for task in TASKS:
            f.write(task + "\n")

    # Удаляем старый файл ответов для чистого цикла
    if os.path.exists(ANSWERS_FILE):
        os.remove(ANSWERS_FILE)

    print(f"[Постановщик Python] Создан файл '{TASKS_FILE}' ({len(TASKS)} заданий).")
    print("Python НЕ запускает C++ сам. Теперь выполните вручную:")
    print("  1) .\\processor.exe")
    print("  2) python app.py verify\n")


def solve_python(task_line):
    parts = task_line.strip().split()
    cmd = parts[0]

    if cmd in ("SUM", "MAX", "MIN", "SORT", "AVG"):
        nums = list(map(int, parts[1:]))
        if cmd == "SUM":
            return str(sum(nums))
        elif cmd == "MAX":
            return str(max(nums))
        elif cmd == "MIN":
            return str(min(nums))
        elif cmd == "SORT":
            return " ".join(map(str, sorted(nums)))
        elif cmd == "AVG":
            return f"{sum(nums) / len(nums):.2f}"
    elif cmd == "REV":
        return parts[1][::-1] if len(parts) > 1 else ""
    elif cmd == "MUL":
        return str(int(parts[1]) * int(parts[2]))

    return "ERROR: unknown command"


def verify_answers():
    if not os.path.exists(TASKS_FILE):
        print(f"Ошибка: файл '{TASKS_FILE}' не найден. Сначала выполните: python app.py produce")
        return

    if not os.path.exists(ANSWERS_FILE):
        print(f"Ошибка: файл '{ANSWERS_FILE}' не найден.")
        print("Сначала запустите скомпилированный C++ обработчик (.\\processor.exe).")
        return

    with open(TASKS_FILE, "r", encoding="utf-8") as f:
        tasks = [line.strip() for line in f if line.strip()]

    cpp_answers = {}
    with open(ANSWERS_FILE, "r", encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if "|" not in line:
                continue
            idx_str, res = line.split("|", 1)
            cpp_answers[int(idx_str)] = res.strip()

    print("=" * 82)
    print("ПРОВЕРКА ЦИКЛА: ЗАДАНИЕ -> ФАЙЛ -> ОТВЕТ -> ПРОВЕРКА")
    print("=" * 82)
    print(f"{'№':<3} | {'Задание':<20} | {'Ответ C++':<16} | {'Ответ Python':<16} | {'Статус'}")
    print("-" * 82)

    all_ok = True
    matched = 0

    for i, task in enumerate(tasks, start=1):
        py_res = solve_python(task)
        cpp_res = cpp_answers.get(i)

        if cpp_res is None:
            cpp_disp = "<НЕТ>"
            status = "НЕТ ОТВЕТА"
            all_ok = False
        else:
            cpp_disp = cpp_res
            if cpp_res == py_res:
                status = "OK"
                matched += 1
            else:
                status = "РАСХОЖДЕНИЕ"
                all_ok = False

        print(f"{i:<3} | {task:<20} | {cpp_disp:<16} | {py_res:<16} | {status}")

    print("=" * 82)
    print(f"Всего заданий: {len(tasks)} | Получено ответов: {len(cpp_answers)} | Совпало с Python: {matched}/{len(tasks)}")
    print("ИТОГ:", "УСПЕШНО (все ответы на месте и совпадают)" if all_ok else "ЕСТЬ ОШИБКИ / ПРОПУСКИ")


if __name__ == "__main__":
    if len(sys.argv) < 2:
        print("Использование:")
        print("  python app.py produce  — создать файл заданий tasks.txt")
        print("  python app.py verify   — проверить answers.txt и сравнить с Python")
    elif sys.argv[1] == "produce":
        produce_tasks()
    elif sys.argv[1] == "verify":
        verify_answers()
    else:
        print("Неизвестная команда. Доступно: produce, verify")