// safeclean — безопасная очистка каталога от файлов с заданным расширением.
// Стандарт: C++17. Внешние библиотеки не используются.
//
// Главный принцип: по умолчанию ничего не меняется (dry-run), а реальное
// выполнение без --hard-delete не удаляет файлы, а переносит их в бэкап.

#include <algorithm>
#include <chrono>
#include <cstdint>
#include <cstdio>
#include <ctime>
#include <cwctype>
#include <deque>
#include <exception>
#include <filesystem>
#include <iomanip>
#include <iostream>
#include <limits>
#include <locale>
#include <optional>
#include <set>
#include <sstream>
#include <string>
#include <system_error>
#include <vector>

#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#else
#include <cerrno>
#include <unistd.h>
#endif

namespace fs = std::filesystem;

namespace {

constexpr unsigned kMaxBackupSuffix = 10000;  // предел перебора имён " (1)", " (2)", ...

#ifdef _WIN32
// Внутри программы все строки и пути в UTF-8. На Windows аргументы приходят
// в UTF-16 (wmain), поэтому конвертируем их. path_from_utf8 использует
// u8path, чтобы корректно работать с кириллицей в путях.
std::string utf8_from_wide(const wchar_t* text) {
    if (!text || !*text) return {};
    const int size = WideCharToMultiByte(CP_UTF8, 0, text, -1, nullptr, 0, nullptr, nullptr);
    if (size <= 1) return {};
    std::string out(static_cast<std::size_t>(size - 1), '\0');
    WideCharToMultiByte(CP_UTF8, 0, text, -1, out.data(), size - 1, nullptr, nullptr);
    return out;
}
#endif

fs::path path_from_utf8(const std::string& text) {
    return fs::u8path(text);
}

std::string path_to_utf8(const fs::path& path) {
    return path.u8string();  // в C++17 возвращает std::string с UTF-8
}

// Текст системной ошибки. На Windows error_code.message() может вернуть
// строку в кодировке ANSI, поэтому для Win32-ошибок берём сообщение через
// FormatMessageW и переводим в UTF-8.
std::string error_text(const std::error_code& ec) {
#ifdef _WIN32
    if (ec.category() == std::system_category() && ec.value() != 0) {
        LPWSTR buffer = nullptr;
        const DWORD flags = FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM |
                            FORMAT_MESSAGE_IGNORE_INSERTS;
        const DWORD length = FormatMessageW(
            flags, nullptr, static_cast<DWORD>(ec.value()),
            MAKELANGID(LANG_NEUTRAL, SUBLANG_DEFAULT),
            reinterpret_cast<LPWSTR>(&buffer), 0, nullptr);
        if (length != 0 && buffer != nullptr) {
            std::wstring wide(buffer, length);
            LocalFree(buffer);
            while (!wide.empty() &&
                   (wide.back() == L'\r' || wide.back() == L'\n' ||
                    wide.back() == L' ' || wide.back() == L'.')) {
                wide.pop_back();
            }
            return utf8_from_wide(wide.c_str());
        }
        if (buffer != nullptr) LocalFree(buffer);
    }
#endif
    return ec.message();
}

std::string describe_error(const std::error_code& ec) {
    std::string text = error_text(ec);
    if (text.empty()) text = "неизвестная ошибка";
    return text + " (код " + std::to_string(ec.value()) + ")";
}

std::string trim_ascii(const std::string& value) {
    std::size_t begin = 0;
    std::size_t end = value.size();
    while (begin < end && static_cast<unsigned char>(value[begin]) <= 0x20) ++begin;
    while (end > begin && static_cast<unsigned char>(value[end - 1]) <= 0x20) --end;
    return value.substr(begin, end - begin);
}

char ascii_lower_char(char ch) {
    return (ch >= 'A' && ch <= 'Z') ? static_cast<char>(ch - 'A' + 'a') : ch;
}

std::string timestamp_now() {
    const std::time_t now = std::time(nullptr);
    std::tm local{};
#ifdef _WIN32
    localtime_s(&local, &now);
#else
    localtime_r(&now, &local);
#endif
    char buffer[32] = {};
    std::strftime(buffer, sizeof(buffer), "%Y%m%d-%H%M%S", &local);
    return buffer;
}

std::string format_bytes(std::uintmax_t bytes) {
    std::ostringstream out;
    out.imbue(std::locale::classic());
    if (bytes < 1024) {
        out << bytes << " Б";
        return out.str();
    }
    static const char* const units[] = {"КиБ", "МиБ", "ГиБ", "ТиБ", "ПиБ", "ЭиБ"};
    double value = static_cast<double>(bytes);
    std::size_t divisions = 0;
    // 1500 Б -> 1 деление -> units[0] = КиБ; 1 МиБ -> 2 деления -> units[1] = МиБ.
    while (value >= 1024.0 && divisions < sizeof(units) / sizeof(units[0])) {
        value /= 1024.0;
        ++divisions;
    }
    out << bytes << " Б (" << std::fixed << std::setprecision(2) << value << ' '
        << units[divisions - 1] << ')';
    return out.str();
}

void add_bytes(std::uintmax_t& total, std::uintmax_t value) {
    const std::uintmax_t max_value = std::numeric_limits<std::uintmax_t>::max();
    total = (total > max_value - value) ? max_value : total + value;
}

// Проверка расширения. Возвращает нормализованное расширение без ведущей
// точки и в нижнем регистре (ASCII) либо nullopt и текст ошибки.
std::optional<std::string> normalize_extension(const std::string& raw, std::string& error) {
    std::string ext = trim_ascii(raw);
    if (!ext.empty() && ext.front() == '.') ext.erase(ext.begin());  // ".tmp" -> "tmp"

    if (ext.empty()) {
        error = "расширение не может быть пустым, точкой или состоять из одних точек";
        return std::nullopt;
    }
    for (const unsigned char ch : ext) {
        const bool forbidden =
            ch <= 0x20 || ch == 0x7f ||                      // пробелы и управляющие символы
            ch == '/' || ch == '\\' || ch == '*' || ch == '?' ||
            ch == '<' || ch == '>' || ch == ':' || ch == '"' ||
            ch == '|' || ch == '[' || ch == ']';
        if (forbidden) {
            error = "расширение содержит недопустимый символ (пробел, слэш, *, ?, кавычки и т.п.)";
            return std::nullopt;
        }
    }
    if (ext.front() == '.' || ext.back() == '.' || ext.find("..") != std::string::npos) {
        error = "расширение не должно начинаться/заканчиваться точкой или содержать \"..\"";
        return std::nullopt;
    }
    for (char& ch : ext) ch = ascii_lower_char(ch);
    return ext;
}

// Совпадает ли имя файла с "<что-угодно>.<ext>". Имя ".tmp" (dotfile без
// имени) и файл без расширения не считаются совпадением. Регистр ASCII
// не важен; расширение уже нормализовано в нижний регистр.
bool has_extension(const std::string& filename_utf8, const std::string& ext_lower) {
    if (filename_utf8.size() <= ext_lower.size() + 1) return false;
    const std::size_t dot = filename_utf8.size() - ext_lower.size() - 1;
    if (filename_utf8[dot] != '.') return false;
    for (std::size_t i = 0; i < ext_lower.size(); ++i) {
        if (ascii_lower_char(filename_utf8[dot + 1 + i]) != ext_lower[i]) return false;
    }
    return true;
}

// Симлинки и «ссылочные» reparse-точки Windows (junction и т.п.) нельзя
// обходить и удалять. Обычные reparse-файлы (например, облачные плейсхолдеры
// OneDrive) не являются ссылками на каталоги и обрабатываются как файлы.
// Для обычных файлов дополнительный Win32-вызов не нужен: junction бывает
// только каталогом, а файловые симлинки уже отсечены is_symlink().
bool is_link_like(const fs::path& path, const fs::file_status& status) {
    if (fs::is_symlink(status)) return true;
    if (!fs::is_directory(status)) return false;
#ifdef _WIN32
    const DWORD attributes = GetFileAttributesW(path.c_str());
    if (attributes == INVALID_FILE_ATTRIBUTES || (attributes & FILE_ATTRIBUTE_REPARSE_POINT) == 0) {
        return false;
    }
    WIN32_FIND_DATAW data{};
    const HANDLE handle = FindFirstFileW(path.c_str(), &data);
    if (handle == INVALID_HANDLE_VALUE) return true;  // не смогли проверить — считаем ссылкой
    FindClose(handle);
    return (data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0 &&
           IsReparseTagNameSurrogate(data.dwReserved0) != 0;
#else
    return false;
#endif
}

// Ключ пути для сравнения: нормализованный путь; на Windows — в нижнем
// регистре, т.к. файловая система обычно регистронезависима.
fs::path path_key(const fs::path& path) {
    fs::path normalized = path.lexically_normal();
#ifdef _WIN32
    std::wstring text = normalized.native();
    for (wchar_t& ch : text) ch = static_cast<wchar_t>(std::towlower(ch));
    return fs::path(text);
#else
    return normalized;
#endif
}

bool is_same_path(const fs::path& a, const fs::path& b) {
    return path_key(a) == path_key(b);
}

// Находится ли child внутри parent (или совпадает с ним). Оба пути должны
// быть абсолютными и по возможности каноническими.
bool path_is_within(const fs::path& child, const fs::path& parent) {
    const fs::path relative = path_key(child).lexically_relative(path_key(parent));
    return !relative.empty() && *relative.begin() != fs::path("..");
}

// symlink_status для пути, которого может не быть. Разные реализации STL
// ведут себя по-разному: одни возвращают not_found с пустым ec, другие
// (например, MSVC) выставляют ec=ENOENT. Нормализуем «не найдено» в
// not_found без ошибки, а реальные ошибки (доступ, ENOTDIR и т.п.) оставляем.
bool is_missing_error(const std::error_code& ec) {
#ifdef _WIN32
    if (ec.category() == std::system_category() &&
        (ec.value() == ERROR_FILE_NOT_FOUND || ec.value() == ERROR_PATH_NOT_FOUND)) {
        return true;
    }
#endif
    return ec == std::errc::no_such_file_or_directory;
}

fs::file_status symlink_status_safe(const fs::path& path, std::error_code& ec) {
    ec.clear();
    fs::file_status status = fs::symlink_status(path, ec);
    if (ec && is_missing_error(ec)) {
        ec.clear();
        return fs::file_status(fs::file_type::not_found);
    }
    return status;
}

// Состояние элемента файловой системы без следования по ссылке.
enum class EntryState { Missing, Present, Error };

EntryState probe_entry(const fs::path& path, std::error_code& ec) {
    const fs::file_status status = symlink_status_safe(path, ec);
    if (ec) return EntryState::Error;
    if (status.type() == fs::file_type::not_found) return EntryState::Missing;
    return EntryState::Present;
}

struct CliOptions {
    std::string target_raw;
    std::string extension_raw;
    bool apply = false;          // --apply / --confirm
    bool hard_delete = false;    // --hard-delete
    bool recursive = false;      // --recursive
    bool dry_run_flag = false;   // --dry-run (режим по умолчанию и так dry-run)
    bool help = false;
    std::optional<std::string> backup_raw;  // --backup <path>
};

struct ParseResult {
    bool ok = false;
    CliOptions options;
    std::string error;
};

const char* const kUsage =
    "safeclean — безопасная очистка папки от файлов с заданным расширением\n"
    "\n"
    "Использование:\n"
    "  safeclean <папка> <расширение> [параметры]\n"
    "\n"
    "Аргументы:\n"
    "  <папка>         целевая папка (обязательно)\n"
    "  <расширение>    например tmp или .tmp (обязательно; регистронезависимо)\n"
    "\n"
    "Параметры:\n"
    "  --dry-run            предпросмотр без изменений (режим по умолчанию)\n"
    "  --apply, --confirm   выполнить действия (по умолчанию — в бэкап)\n"
    "  --backup <папка>     корень бэкапа (по умолчанию: ./trash_backup/<метка времени>/)\n"
    "  --hard-delete        удалять безвозвратно (только вместе с --apply)\n"
    "  --recursive          обходить вложенные папки (по умолчанию только верхний уровень)\n"
    "  --                   конец списка параметров (для путей, начинающихся с '-')\n"
    "  -h, --help           показать эту справку\n"
    "\n"
    "Безопасность:\n"
    "  * без --apply ничего не изменяется;\n"
    "  * без --hard-delete файлы перемещаются в бэкап с сохранением структуры;\n"
    "  * симлинки и junction-точки не обходятся и не удаляются;\n"
    "  * папка бэкапа внутри целевой папки исключается из очистки;\n"
    "  * существующие файлы в бэкапе не перезаписываются: к имени добавляется \" (1)\", \" (2)\", ...\n"
    "\n"
    "Коды возврата: 0 — успех; 1 — ошибка или часть файлов пропущена; 2 — неверные аргументы.\n";

ParseResult parse_arguments(const std::vector<std::string>& args) {
    ParseResult result;
    CliOptions& opts = result.options;
    bool end_of_options = false;
    bool backup_seen = false;

    for (std::size_t i = 1; i < args.size(); ++i) {
        const std::string& arg = args[i];

        if (!end_of_options && arg == "--") {
            end_of_options = true;
            continue;
        }
        if (!end_of_options && (arg == "-h" || arg == "--help")) {
            opts.help = true;
            result.ok = true;
            return result;
        }
        if (!end_of_options && arg == "--dry-run") {
            opts.dry_run_flag = true;
            continue;
        }
        if (!end_of_options && (arg == "--apply" || arg == "--confirm")) {
            opts.apply = true;
            continue;
        }
        if (!end_of_options && arg == "--hard-delete") {
            opts.hard_delete = true;
            continue;
        }
        if (!end_of_options && arg == "--recursive") {
            opts.recursive = true;
            continue;
        }
        if (!end_of_options && arg == "--backup") {
            if (backup_seen) {
                result.error = "параметр --backup указан более одного раза";
                return result;
            }
            if (i + 1 >= args.size()) {
                result.error = "после --backup не указан путь к папке бэкапа";
                return result;
            }
            opts.backup_raw = args[++i];
            backup_seen = true;
            continue;
        }
        if (!end_of_options && arg.size() > 1 && arg.front() == '-') {
            result.error = "неизвестный параметр: " + arg;
            return result;
        }

        // Позиционные аргументы: папка, затем расширение.
        if (opts.target_raw.empty()) {
            opts.target_raw = arg;
        } else if (opts.extension_raw.empty()) {
            opts.extension_raw = arg;
        } else {
            result.error = "лишний позиционный аргумент: " + arg;
            return result;
        }
    }

    if (opts.target_raw.empty()) {
        result.error = "не указана целевая папка";
        return result;
    }
    if (opts.extension_raw.empty()) {
        result.error = "не указано расширение файлов";
        return result;
    }
    if (opts.apply && opts.dry_run_flag) {
        result.error = "параметры --apply/--confirm и --dry-run несовместимы";
        return result;
    }
    if (opts.hard_delete && backup_seen) {
        result.error = "параметры --hard-delete и --backup несовместимы";
        return result;
    }
    result.ok = true;
    return result;
}

struct Candidate {
    fs::path path;      // абсолютный путь к файлу
    fs::path relative;  // путь относительно целевой папки
    std::uintmax_t size = 0;
};

struct Stats {
    std::uintmax_t scanned_files = 0;   // все обычные файлы, которые увидели
    std::uintmax_t found = 0;           // подходящие обычные файлы
    std::uintmax_t moved = 0;           // в dry-run — сколько было бы перемещено
    std::uintmax_t deleted = 0;         // в dry-run — сколько было бы удалено
    std::uintmax_t skipped_errors = 0;  // ошибки по отдельным файлам/элементам
    std::uintmax_t skipped_symlinks = 0;
    std::uintmax_t skipped_special = 0; // FIFO, сокеты, устройства и т.п.
    std::uintmax_t dir_errors = 0;      // не удалось прочитать папку
    std::uintmax_t bytes = 0;           // освобождено (в dry-run — оценка)
};

struct ScanResult {
    std::vector<Candidate> candidates;
    Stats stats;
    bool backup_excluded_reported = false;
};

struct DirTask {
    fs::path path;
    fs::path relative;
};

// Ручной обход в ширину вместо recursive_directory_iterator:
//  * сами управляем обработкой ошибок доступа к каждой папке;
//  * не заходим в симлинки/junction;
//  * пропускаем папку бэкапа, даже если она лежит внутри целевой;
//  * фиксируем порядок вывода (сортировка имён в каждой папке).
ScanResult scan_target(const fs::path& target, const std::string& ext_lower,
                       bool recursive, bool backup_inside_target,
                       const fs::path& backup_relative) {
    ScanResult result;
    std::deque<DirTask> queue;
    queue.push_back({target, fs::path()});

    while (!queue.empty()) {
        DirTask task = queue.front();
        queue.pop_front();

        std::error_code ec;
        fs::directory_iterator it(task.path, fs::directory_options::none, ec);
        if (ec) {
            std::cout << "[ОШИБКА] Не удалось прочитать папку \"" << path_to_utf8(task.path)
                      << "\": " << describe_error(ec) << '\n';
            ++result.stats.dir_errors;
            continue;
        }

        std::vector<fs::directory_entry> entries;
        const fs::directory_iterator end;
        while (it != end) {
            entries.push_back(*it);
            it.increment(ec);
            if (ec) {
                std::cout << "[ОШИБКА] Ошибка при чтении папки \"" << path_to_utf8(task.path)
                          << "\" (часть списка может быть не прочитана): " << describe_error(ec) << '\n';
                ++result.stats.dir_errors;
                break;
            }
        }

        std::sort(entries.begin(), entries.end(),
                  [](const fs::directory_entry& a, const fs::directory_entry& b) {
                      return a.path().filename().u8string() < b.path().filename().u8string();
                  });

        for (const fs::directory_entry& entry : entries) {
            const fs::path full = task.path / entry.path().filename();
            const fs::path relative = task.relative.empty() ? fs::path(entry.path().filename())
                                                            : (task.relative / entry.path().filename());
            const std::string name = entry.path().filename().u8string();
            const bool name_matches = has_extension(name, ext_lower);

            // symlink_status()/file_size() у directory_entry используют
            // кэш, полученный при чтении каталога (меньше системных вызовов).
            std::error_code status_ec;
            const fs::file_status status = entry.symlink_status(status_ec);
            if (status_ec) {
                std::cout << "[ОШИБКА] Не удалось получить статус \"" << path_to_utf8(full)
                          << "\": " << describe_error(status_ec) << '\n';
                ++result.stats.skipped_errors;
                continue;
            }
            if (status.type() == fs::file_type::none || status.type() == fs::file_type::not_found) {
                std::cout << "[ОШИБКА] Элемент исчез или недоступен: \"" << path_to_utf8(full) << "\"\n";
                ++result.stats.skipped_errors;
                continue;
            }

            // Симлинки/junction: не следуем и не трогаем. Если имя подходит
            // под расширение — честно сообщаем, что кандидат пропущен.
            if (is_link_like(full, status)) {
                if (name_matches) {
                    ++result.stats.skipped_symlinks;
                    std::cout << "[ПРОПУСК] " << path_to_utf8(full)
                              << " — симлинк/точка монтирования; цель не затрагивается\n";
                }
                continue;
            }

            if (fs::is_directory(status)) {
                // Папка бэкапа (или контейнер trash_backup) исключается целиком.
                if (recursive && backup_inside_target && is_same_path(relative, backup_relative)) {
                    if (!result.backup_excluded_reported) {
                        std::cout << "[ПРОПУСК] " << path_to_utf8(full)
                                  << " — папка бэкапа исключена из очистки (включая вложенные файлы)\n";
                        result.backup_excluded_reported = true;
                    }
                    continue;
                }
                if (recursive) queue.push_back({full, relative});
                continue;
            }

            if (!fs::is_regular_file(status)) {
                // FIFO, сокет, устройство и прочие особые файлы не трогаем.
                if (name_matches) {
                    ++result.stats.skipped_special;
                    std::cout << "[ПРОПУСК] " << path_to_utf8(full)
                              << " — не обычный файл, не обрабатывается\n";
                }
                continue;
            }

            ++result.stats.scanned_files;
            if (!name_matches) continue;

            ++result.stats.found;
            std::error_code size_ec;
            const std::uintmax_t size = entry.file_size(size_ec);
            if (size_ec) {
                std::cout << "[ОШИБКА] " << path_to_utf8(full)
                          << " — не удалось определить размер: " << describe_error(size_ec) << '\n';
                ++result.stats.skipped_errors;
                continue;
            }
            result.candidates.push_back({full, relative, size});
        }
    }
    return result;
}

// "report.tmp" + 1 -> "report (1).tmp"; "archive" + 1 -> "archive (1)".
fs::path numbered_path(const fs::path& preferred, unsigned number) {
    if (number == 0) return preferred;
    const std::string stem = preferred.stem().u8string();
    const std::string extension = preferred.extension().u8string();
    const std::string name = stem + " (" + std::to_string(number) + ")" + extension;
    return preferred.parent_path() / path_from_utf8(name);
}

std::optional<fs::path> choose_default_backup_root(const fs::path& container,
                                                   const std::string& timestamp,
                                                   std::error_code& ec) {
    const fs::path base = container / path_from_utf8(timestamp);
    for (unsigned n = 0; n < kMaxBackupSuffix; ++n) {
        fs::path candidate = base;
        if (n > 0) {
            candidate = container / path_from_utf8(timestamp + "-" + std::to_string(n));
        }
        std::error_code probe_ec;
        const EntryState state = probe_entry(candidate, probe_ec);
        if (state == EntryState::Missing) {
            ec.clear();
            return candidate;
        }
        if (state == EntryState::Error) {
            ec = probe_ec;
            return std::nullopt;
        }
    }
    ec = std::make_error_code(std::errc::file_exists);
    return std::nullopt;
}

// Подбор свободного имени в бэкапе (для dry-run: ничего не создаёт).
std::optional<fs::path> preview_backup_destination(const fs::path& preferred, std::error_code& ec) {
    for (unsigned n = 0; n < kMaxBackupSuffix; ++n) {
        const fs::path candidate = numbered_path(preferred, n);
        std::error_code probe_ec;
        const EntryState state = probe_entry(candidate, probe_ec);
        if (state == EntryState::Missing) {
            ec.clear();
            return candidate;
        }
        if (state == EntryState::Error) {
            ec = probe_ec;
            return std::nullopt;
        }
        // Present — имя занято, пробуем следующий суффикс.
    }
    ec = std::make_error_code(std::errc::file_exists);
    return std::nullopt;
}

enum class MoveOutcome { Moved, Collision, Failed };

// Перемещение файла без права перезаписи существующего dst.
//  * Windows: fs::rename не перезаписывает существующий файл; при ошибке
//    (например, другой том) — copy_file без перезаписи + удаление источника.
//  * POSIX: link() + unlink() даёт атомарное «перемещение без перезаписи»
//    (link вернёт EEXIST, если имя занято). Если hardlink недоступен
//    (другая ФС, ограничения ФС) — такой же fallback через copy_file.
MoveOutcome try_move_no_replace(const fs::path& src, const fs::path& dst, std::error_code& ec) {
    ec.clear();
#ifndef _WIN32
    if (::link(src.c_str(), dst.c_str()) == 0) {
        if (::unlink(src.c_str()) == 0) return MoveOutcome::Moved;
        const int unlink_error = errno;
        ::unlink(dst.c_str());  // откат: источник остался на месте
        ec = std::error_code(unlink_error, std::generic_category());
        return MoveOutcome::Failed;
    }
    const int link_error = errno;
    if (link_error == EEXIST) {
        ec = std::error_code(link_error, std::generic_category());
        return MoveOutcome::Collision;
    }
#else
    fs::rename(src, dst, ec);
    if (!ec) return MoveOutcome::Moved;
    const std::error_code rename_ec = ec;
#endif

    // Fallback для перемещения между томами/ФС: копия с запретом перезаписи,
    // затем удаление источника. При сбое удаления источника удаляем копию.
    std::error_code copy_ec;
    fs::copy_file(src, dst, fs::copy_options::none, copy_ec);
    if (copy_ec) {
        if (copy_ec == std::errc::file_exists) {
            ec = copy_ec;
            return MoveOutcome::Collision;
        }
#ifdef _WIN32
        ec = rename_ec;
#else
        ec = copy_ec;
#endif
        return MoveOutcome::Failed;
    }
    std::error_code remove_ec;
    fs::remove(src, remove_ec);
    if (remove_ec) {
        std::error_code rollback_ec;
        fs::remove(dst, rollback_ec);
        ec = remove_ec;
        return MoveOutcome::Failed;
    }
    ec.clear();
    return MoveOutcome::Moved;
}

// Переносит файл в бэкап, подбирая уникальное имя при конфликте.
// prepared_dirs — кэш уже созданных родительских папок бэкапа: не дёргаем
// create_directories() повторно для каждого файла из одной папки.
bool move_to_backup(const fs::path& src, const fs::path& preferred, fs::path& actual,
                    std::set<std::string>& prepared_dirs, std::error_code& ec) {
    ec.clear();
    const fs::path& parent = preferred.parent_path();
    const std::string parent_key = path_key(parent).u8string();
    if (prepared_dirs.find(parent_key) == prepared_dirs.end()) {
        std::error_code mkdir_ec;
        fs::create_directories(parent, mkdir_ec);
        if (mkdir_ec) {
            ec = mkdir_ec;
            return false;
        }
        prepared_dirs.insert(parent_key);
    }

    for (unsigned n = 0; n < kMaxBackupSuffix; ++n) {
        const fs::path candidate = numbered_path(preferred, n);
        std::error_code probe_ec;
        const EntryState state = probe_entry(candidate, probe_ec);
        if (state == EntryState::Error) {
            ec = probe_ec;
            return false;
        }
        if (state == EntryState::Present) continue;

        std::error_code move_ec;
        const MoveOutcome outcome = try_move_no_replace(src, candidate, move_ec);
        if (outcome == MoveOutcome::Moved) {
            actual = candidate;
            ec.clear();
            return true;
        }
        if (outcome == MoveOutcome::Collision) continue;  // имя заняли параллельно
        ec = move_ec;
        return false;
    }
    ec = std::make_error_code(std::errc::file_exists);
    return false;
}

void print_header(const CliOptions& opts, const std::string& ext, const fs::path& target,
                  const std::optional<fs::path>& backup_root, bool backup_inside_target,
                  const std::optional<fs::path>& backup_exclude) {
    std::cout << "Режим:           "
              << (opts.apply ? "ВЫПОЛНЕНИЕ (--apply)" : "предпросмотр (dry-run), изменения не вносятся")
              << '\n';
    std::cout << "Способ:          "
              << (opts.hard_delete ? "безвозвратное удаление (--hard-delete)"
                                   : "перемещение в бэкап (безопасный режим)")
              << '\n';
    std::cout << "Целевая папка:   " << path_to_utf8(target) << '\n';
    std::cout << "Расширение:      ." << ext << " (регистронезависимо)\n";
    std::cout << "Обход подпапок:  " << (opts.recursive ? "да (--recursive)" : "нет (только верхний уровень)")
              << '\n';
    if (opts.hard_delete) {
        std::cout << "Бэкап:           не используется (--hard-delete)\n";
    } else if (backup_root.has_value()) {
        std::cout << "Бэкап:           " << path_to_utf8(*backup_root) << '\n';
        if (backup_inside_target && backup_exclude.has_value()) {
            std::cout << "Исключено:       " << path_to_utf8(target / *backup_exclude)
                      << " (папка бэкапа внутри целевой — в очистку не попадает)\n";
        }
    }
    std::cout << '\n';
}

void print_summary(const Stats& stats, bool apply, bool hard_delete, long long elapsed_ms) {
    std::cout << "\n=== Итог ===\n";
    std::cout << "Просканировано обычных файлов: " << stats.scanned_files << '\n';
    std::cout << "Найдено подходящих файлов:     " << stats.found << '\n';
    if (apply) {
        std::cout << "Перемещено в бэкап:            " << stats.moved << '\n';
        std::cout << "Удалено безвозвратно:          " << stats.deleted << '\n';
    } else {
        std::cout << "Будет перемещено в бэкап:      " << (hard_delete ? 0 : stats.moved) << '\n';
        std::cout << "Будет удалено безвозвратно:    " << (hard_delete ? stats.deleted : 0) << '\n';
    }
    std::cout << "Пропущено из-за ошибок:        " << stats.skipped_errors << '\n';
    std::cout << "Пропущено симлинков:           " << stats.skipped_symlinks << '\n';
    std::cout << "Пропущено особых файлов:       " << stats.skipped_special << '\n';
    std::cout << "Ошибок чтения папок:           " << stats.dir_errors << '\n';
    std::cout << (apply ? "Освобождено:                   " : "Будет освобождено (оценка):    ")
              << format_bytes(stats.bytes) << '\n';
    std::cout << "Время выполнения:              " << elapsed_ms << " мс\n";
}

int run(const std::vector<std::string>& args) {
    std::ios::sync_with_stdio(false);
    const auto started_at = std::chrono::steady_clock::now();

    const ParseResult parsed = parse_arguments(args);
    if (!parsed.ok) {
        std::cerr << "Ошибка аргументов: " << parsed.error << "\n\n" << kUsage;
        return 2;
    }
    CliOptions opts = parsed.options;
    if (opts.help) {
        std::cout << kUsage;
        return 0;
    }

    std::string extension_error;
    const std::optional<std::string> normalized_ext = normalize_extension(opts.extension_raw, extension_error);
    if (!normalized_ext.has_value()) {
        std::cerr << "Ошибка аргументов: " << extension_error << ".\n"
                  << "Укажите простое расширение, например: tmp, .tmp, log, tar.gz.\n";
        return 2;
    }
    const std::string ext = *normalized_ext;

    // --- Проверка целевой папки ---
    const fs::path target_arg = path_from_utf8(opts.target_raw);
    std::error_code ec;
    const fs::file_status target_status = fs::status(target_arg, ec);  // следует по ссылке, если это ссылка на папку
    if (ec) {
        if (ec == std::errc::no_such_file_or_directory) {
            std::cerr << "Ошибка: папка не найдена: " << opts.target_raw << '\n';
        } else {
            std::cerr << "Ошибка: не удалось проверить целевую папку \"" << opts.target_raw
                      << "\": " << describe_error(ec) << '\n';
        }
        return 1;
    }
    if (!fs::exists(target_status)) {
        std::cerr << "Ошибка: папка не найдена: " << opts.target_raw << '\n';
        return 1;
    }
    if (!fs::is_directory(target_status)) {
        std::cerr << "Ошибка: путь указывает не на папку: " << opts.target_raw << '\n';
        return 1;
    }

    fs::path target = fs::canonical(target_arg, ec);
    if (ec) {
        std::cerr << "Ошибка: не удалось получить канонический путь целевой папки: "
                  << describe_error(ec) << '\n';
        return 1;
    }

    const fs::path cwd = fs::current_path(ec);
    if (ec) {
        std::cerr << "Ошибка: не удалось определить текущую папку: " << describe_error(ec) << '\n';
        return 1;
    }

    // --- Определение папки бэкапа ---
    std::optional<fs::path> backup_root;    // куда переносить (для --hard-delete отсутствует)
    std::optional<fs::path> backup_exclude; // какое поддерево целевой папки не сканировать
    bool backup_inside_target = false;

    if (!opts.hard_delete) {
        fs::path exclude_candidate;

        if (opts.backup_raw.has_value()) {
            if (opts.backup_raw->empty()) {
                std::cerr << "Ошибка: путь для --backup пуст.\n";
                return 1;
            }
            fs::path custom = path_from_utf8(*opts.backup_raw);
            if (!custom.is_absolute()) custom = cwd / custom;
            custom = custom.lexically_normal();

            std::error_code backup_ec;
            const fs::file_status pre_status = symlink_status_safe(custom, backup_ec);
            if (backup_ec) {
                std::cerr << "Ошибка: не удалось проверить путь бэкапа \"" << path_to_utf8(custom)
                          << "\": " << describe_error(backup_ec) << '\n';
                return 1;
            }
            if (pre_status.type() != fs::file_type::not_found) {
                std::error_code follow_ec;
                const fs::file_status followed = fs::status(custom, follow_ec);
                if (follow_ec || !fs::is_directory(followed)) {
                    std::cerr << "Ошибка: путь бэкапа существует, но не является папкой: "
                              << path_to_utf8(custom) << '\n';
                    return 1;
                }
            }
            backup_root = fs::weakly_canonical(custom, backup_ec);
            if (backup_ec) {
                std::cerr << "Ошибка: не удалось нормализовать путь бэкапа \"" << path_to_utf8(custom)
                          << "\": " << describe_error(backup_ec) << '\n';
                return 1;
            }
            // Для --backup исключаем ровно указанную папку бэкапа.
            exclude_candidate = *backup_root;
        } else {
            // По умолчанию: <текущая папка>/trash_backup/<timestamp>[-N].
            // Из очистки исключается весь контейнер trash_backup, чтобы старые
            // карантинные копии тоже не были задеты.
            const fs::path container_raw = cwd / "trash_backup";
            std::error_code container_ec;
            const fs::file_status container_status = symlink_status_safe(container_raw, container_ec);
            if (container_ec) {
                std::cerr << "Ошибка: не удалось проверить папку бэкапа по умолчанию: "
                          << describe_error(container_ec) << '\n';
                return 1;
            }
            if (container_status.type() != fs::file_type::not_found) {
                std::error_code follow_ec;
                const fs::file_status followed = fs::status(container_raw, follow_ec);
                if (follow_ec || !fs::is_directory(followed)) {
                    std::cerr << "Ошибка: \"" << path_to_utf8(container_raw)
                              << "\" существует, но не является папкой; укажите другой --backup.\n";
                    return 1;
                }
            }
            std::error_code normalize_ec;
            const fs::path container = fs::weakly_canonical(container_raw, normalize_ec);
            if (normalize_ec) {
                std::cerr << "Ошибка: не удалось нормализовать путь бэкапа по умолчанию: "
                          << describe_error(normalize_ec) << '\n';
                return 1;
            }
            backup_root = choose_default_backup_root(container, timestamp_now(), normalize_ec);
            if (!backup_root.has_value()) {
                std::cerr << "Ошибка: не удалось подобрать свободное имя для папки бэкапа: "
                          << describe_error(normalize_ec) << '\n';
                return 1;
            }
            exclude_candidate = container;
            // Особый случай: целью является сам контейнер trash_backup.
            // Тогда контейнер исключать бессмысленно (это и есть цель),
            // поэтому защищаем от сканирования только текущую папку-бэкап.
            if (is_same_path(exclude_candidate, target)) {
                exclude_candidate = *backup_root;
            }
        }

        // Бэкап не может совпадать с целевой папкой: иначе «перемещение»
        // превратилось бы в перезапись/рекурсию, а очистка задела бы бэкап.
        if (is_same_path(*backup_root, target)) {
            std::cerr << "Ошибка: папка бэкапа совпадает с целевой папкой. Укажите другой --backup.\n";
            return 1;
        }

        backup_inside_target = path_is_within(exclude_candidate, target);
        if (backup_inside_target) {
            backup_exclude = path_key(exclude_candidate).lexically_relative(path_key(target));
            // Для сравнения с relative при обходе используем регистронезависимый
            // ключ на Windows; на POSIX path_key ничего не меняет.
        }
    }

    print_header(opts, ext, target, backup_root, backup_inside_target, backup_exclude);

    // --- Сканирование ---
    ScanResult scan = scan_target(target, ext, opts.recursive, backup_inside_target,
                                  backup_exclude.value_or(fs::path()));
    Stats stats = scan.stats;

    if (scan.candidates.empty() && stats.skipped_symlinks == 0 && stats.skipped_special == 0 &&
        stats.skipped_errors == 0 && stats.dir_errors == 0) {
        std::cout << "Подходящих файлов с расширением \"." << ext << "\" не найдено.\n";
    }

    // --- Обработка кандидатов ---
    std::set<std::string> prepared_backup_dirs;  // кэш созданных папок бэкапа
    for (const Candidate& candidate : scan.candidates) {
        const std::string source_text = path_to_utf8(candidate.path);

        if (!opts.apply) {
            // DRY-RUN: только план, никаких изменений в файловой системе.
            if (opts.hard_delete) {
                std::cout << "[ПЛАН] " << source_text << " (" << candidate.size
                          << " Б) — удалить безвозвратно\n";
                ++stats.deleted;
            } else {
                std::error_code plan_ec;
                const fs::path preferred = *backup_root / candidate.relative;
                const std::optional<fs::path> planned =
                    preview_backup_destination(preferred, plan_ec);
                if (!planned.has_value()) {
                    std::cout << "[ОШИБКА] " << source_text
                              << " — не удалось подобрать имя в бэкапе: "
                              << describe_error(plan_ec) << '\n';
                    ++stats.skipped_errors;
                    continue;
                }
                std::cout << "[ПЛАН] " << source_text << " (" << candidate.size << " Б) -> "
                          << path_to_utf8(*planned) << '\n';
                ++stats.moved;
            }
            add_bytes(stats.bytes, candidate.size);
            continue;
        }

        // APPLY: перед изменением ещё раз проверяем, что по пути всё ещё
        // обычный файл (не симлинк, не папка). Это защищает от гонки, когда
        // файл подменили между сканированием и обработкой.
        std::error_code recheck_ec;
        const fs::file_status recheck = fs::symlink_status(candidate.path, recheck_ec);
        if (recheck_ec) {
            std::cout << "[ОШИБКА] " << source_text << " — файл стал недоступен: "
                      << describe_error(recheck_ec) << '\n';
            ++stats.skipped_errors;
            continue;
        }
        if (is_link_like(candidate.path, recheck) || !fs::is_regular_file(recheck)) {
            std::cout << "[ОШИБКА] " << source_text
                      << " — после сканирования это уже не обычный файл; пропущено\n";
            ++stats.skipped_errors;
            continue;
        }

        if (opts.hard_delete) {
            std::error_code remove_ec;
            fs::remove(candidate.path, remove_ec);
            if (remove_ec) {
                std::cout << "[ОШИБКА] " << source_text << " — не удалось удалить: "
                          << describe_error(remove_ec) << '\n';
                ++stats.skipped_errors;
                continue;
            }
            std::cout << "[УДАЛЕНО] " << source_text << " (" << candidate.size << " Б)\n";
            ++stats.deleted;
            add_bytes(stats.bytes, candidate.size);
            continue;
        }

        const fs::path preferred = *backup_root / candidate.relative;
        fs::path actual;
        std::error_code move_ec;
        if (!move_to_backup(candidate.path, preferred, actual, prepared_backup_dirs, move_ec)) {
            std::cout << "[ОШИБКА] " << source_text << " — не удалось переместить в бэкап: "
                      << describe_error(move_ec) << '\n';
            ++stats.skipped_errors;
            continue;
        }
        std::cout << "[БЭКАП] " << source_text << " (" << candidate.size << " Б) -> "
                  << path_to_utf8(actual) << '\n';
        ++stats.moved;
        add_bytes(stats.bytes, candidate.size);
    }

    const auto finished_at = std::chrono::steady_clock::now();
    const auto elapsed_ms =
        std::chrono::duration_cast<std::chrono::milliseconds>(finished_at - started_at).count();
    print_summary(stats, opts.apply, opts.hard_delete, static_cast<long long>(elapsed_ms));

    if (!opts.apply && (stats.moved > 0 || stats.deleted > 0)) {
        std::cout << "\nПредпросмотр: изменения не вносились. Для выполнения добавьте --apply";
        if (opts.hard_delete) std::cout << " (файлы будут удалены безвозвратно!)";
        std::cout << ".\n";
    }

    return (stats.skipped_errors > 0 || stats.dir_errors > 0) ? 1 : 0;
}

}  // namespace

#ifdef _WIN32
int wmain(int argc, wchar_t* argv[]) {
    SetConsoleOutputCP(CP_UTF8);  // чтобы русский текст и UTF-8 пути выводились корректно
    std::vector<std::string> args;
    args.reserve(static_cast<std::size_t>(argc));
    for (int i = 0; i < argc; ++i) args.push_back(utf8_from_wide(argv[i]));
#else
int main(int argc, char* argv[]) {
    std::vector<std::string> args(argv, argv + argc);
#endif
    try {
        return run(args);
    } catch (const fs::filesystem_error& error) {
        std::cerr << "Критическая ошибка файловой системы: " << describe_error(error.code());
        if (!error.path1().empty()) std::cerr << " [путь: " << path_to_utf8(error.path1()) << ']';
        if (!error.path2().empty()) std::cerr << " [путь: " << path_to_utf8(error.path2()) << ']';
        std::cerr << '\n';
        return 1;
    } catch (const std::exception& error) {
        std::cerr << "Критическая ошибка: " << error.what() << '\n';
        return 1;
    } catch (...) {
        std::cerr << "Критическая ошибка: неизвестное исключение\n";
        return 1;
    }
}
