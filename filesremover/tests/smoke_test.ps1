# Дымовой тест safeclean для Windows (PowerShell 5.1+).
# Запуск:  powershell -NoProfile -ExecutionPolicy Bypass -File tests\smoke_test.ps1
# Тест создаёт изолированный каталог во временной папке и удаляет его в конце.

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$script:exe = (Resolve-Path (Join-Path $PSScriptRoot '..\build\safeclean.exe')).Path
$script:passed = 0
$script:failed = 0

function Quote-Arg([string]$a) {
    if ($null -eq $a -or $a -eq '') { return '""' }
    if ($a -notmatch '[\s"]') { return $a }
    $b = $a -replace '(\\*)"', '$1$1\"'
    $b = $b -replace '(\\+)$', '$1$1'
    return '"' + $b + '"'
}

function Invoke-Tool {
    param([string[]]$ToolArgs, [string]$Cwd = (Get-Location).Path)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $script:exe
    $psi.WorkingDirectory = $Cwd
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $psi.Arguments = (($ToolArgs | ForEach-Object { Quote-Arg $_ }) -join ' ')
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    [void]$p.Start()
    $out = $p.StandardOutput.ReadToEnd()
    $err = $p.StandardError.ReadToEnd()
    $p.WaitForExit()
    return [pscustomobject]@{ Code = $p.ExitCode; Out = $out; Err = $err }
}

function Assert([bool]$Condition, [string]$Name, [string]$Details = '') {
    if ($Condition) {
        $script:passed++
        Write-Host "PASS  $Name"
    } else {
        $script:failed++
        Write-Host "FAIL  $Name  $Details" -ForegroundColor Red
    }
}

function Ensure-Parent([string]$Path) {
    $dir = [System.IO.Path]::GetDirectoryName($Path)
    if ($dir -and -not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Force -Path $dir) }
}

function Write-Sized([string]$Path, [int]$Size) {
    Ensure-Parent $Path
    [System.IO.File]::WriteAllBytes($Path, (New-Object byte[] $Size))
}

function Write-Text([string]$Path, [string]$Text) {
    Ensure-Parent $Path
    [System.IO.File]::WriteAllText($Path, $Text, (New-Object System.Text.UTF8Encoding($false)))
}

function Read-Text([string]$Path) {
    return [System.IO.File]::ReadAllText($Path)
}

function Brief($Result) {
    $text = ($Result.Out + "`n" + $Result.Err) -replace "`r?`n", ' | '
    if ($text.Length -gt 500) { $text = $text.Substring(0, 500) + '...' }
    return $text
}

$root = Join-Path ([System.IO.Path]::GetTempPath()) ('safeclean_smoke_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Force -Path $root)

try {
    # ------------------------------------------------------------------ 1. Справка и ошибки аргументов
    $r = Invoke-Tool -ToolArgs @('--help')
    Assert ($r.Code -eq 0 -and $r.Out.Contains('Использование:') -and $r.Out.Contains('--hard-delete')) 'help: код 0 и справка' (Brief $r)

    $r = Invoke-Tool -ToolArgs @()
    Assert ($r.Code -eq 2 -and $r.Err.Contains('не указана целевая папка')) 'нет аргументов: код 2' (Brief $r)

    $badRoot = Join-Path $root 'bad'
    Write-Text (Join-Path $badRoot 'a.tmp') 'a'
    $fileAsTarget = Join-Path $root 'not_a_dir.txt'
    Write-Text $fileAsTarget 'x'

    $invalidExt = @('', '*', '.', '..', '...', '.*', 'a/b', 'a\b', 'tmp?', 'tm*p', 't mp', 'a:b', '..tmp', 'tmp..')
    foreach ($ext in $invalidExt) {
        $r = Invoke-Tool -ToolArgs @($badRoot, $ext)
        Assert ($r.Code -eq 2) ("недопустимое расширение [" + $ext + "]: код 2") (Brief $r)
    }

    $r = Invoke-Tool -ToolArgs @($badRoot, 'tmp', '--apply', '--dry-run')
    Assert ($r.Code -eq 2) '--apply + --dry-run: код 2' (Brief $r)
    $r = Invoke-Tool -ToolArgs @($badRoot, 'tmp', '--hard-delete', '--backup', (Join-Path $root 'b'))
    Assert ($r.Code -eq 2) '--hard-delete + --backup: код 2' (Brief $r)
    $r = Invoke-Tool -ToolArgs @($badRoot, 'tmp', '--unknown')
    Assert ($r.Code -eq 2) 'неизвестный параметр: код 2' (Brief $r)
    $r = Invoke-Tool -ToolArgs @($badRoot, 'tmp', '--backup')
    Assert ($r.Code -eq 2) '--backup без пути: код 2' (Brief $r)
    $r = Invoke-Tool -ToolArgs @($badRoot, 'tmp', 'extra')
    Assert ($r.Code -eq 2) 'лишний аргумент: код 2' (Brief $r)

    $r = Invoke-Tool -ToolArgs @((Join-Path $root 'no_such_dir'), 'tmp')
    Assert ($r.Code -eq 1 -and $r.Err.Contains('не найдена')) 'несуществующая папка: код 1' (Brief $r)
    $r = Invoke-Tool -ToolArgs @($fileAsTarget, 'tmp')
    Assert ($r.Code -eq 1 -and $r.Err.Contains('не на папку')) 'путь — файл, а не папка: код 1' (Brief $r)
    $r = Invoke-Tool -ToolArgs @($badRoot, 'tmp', '--apply', '--backup', $fileAsTarget)
    Assert ($r.Code -eq 1 -and $r.Err.Contains('не является папкой')) 'бэкап — существующий файл: код 1' (Brief $r)
    $r = Invoke-Tool -ToolArgs @($badRoot, 'tmp', '--apply', '--backup', $badRoot)
    Assert ($r.Code -eq 1 -and $r.Err.Contains('совпадает с целевой')) 'бэкап совпадает с целью: код 1' (Brief $r)
    Assert (Test-Path -LiteralPath (Join-Path $badRoot 'a.tmp')) 'после ошибочных запусков файлы не тронуты'

    # ------------------------------------------------------------------ 2. Основной сценарий: dry-run, бэкап по умолчанию, рекурсия, повторный запуск
    $work = Join-Path $root 'work'
    Write-Sized (Join-Path $work 'a.tmp') 100
    Write-Sized (Join-Path $work 'B.TMP') 200
    Write-Sized (Join-Path $work 'c.Tmp') 300
    Write-Sized (Join-Path $work 'sub\d.tmp') 400
    Write-Sized (Join-Path $work 'sub\deep\e.TMP') 500
    Write-Sized (Join-Path $work 'keep.log') 50
    Write-Sized (Join-Path $work 'noext') 10
    Write-Sized (Join-Path $work '.tmp') 20
    Write-Sized (Join-Path $work 'data.tmp.bak') 30
    Write-Sized (Join-Path $work 'sub\keep.txt') 40
    Write-Sized (Join-Path $work 'sub\deep\readme.md') 60

    $r = Invoke-Tool -ToolArgs @('.', '.TMP', '--recursive', '--dry-run') -Cwd $work
    Assert ($r.Code -eq 0 -and $r.Out.Contains('предпросмотр (dry-run)')) 'dry-run: код 0, режим предпросмотра' (Brief $r)
    Assert ($r.Out.Contains('Найдено подходящих файлов:     5') -and $r.Out.Contains('Будет перемещено в бэкап:      5') -and $r.Out.Contains('Будет удалено безвозвратно:    0')) 'dry-run: найдено 5, будет перемещено 5' (Brief $r)
    Assert ($r.Out.Contains('1500 Б') -and $r.Out.Contains('Пропущено из-за ошибок:        0') -and $r.Out.Contains('Время выполнения:')) 'dry-run: байты, ошибки, время' (Brief $r)
    Assert ($r.Out.Contains('[ПЛАН]') -and $r.Out.Contains('a.tmp') -and $r.Out.Contains('sub\deep\e.TMP')) 'dry-run: план содержит нужные файлы' (Brief $r)
    Assert (-not ($r.Out -match '[\\/]\.tmp \(')) 'dotfile .tmp не считается файлом с расширением tmp' (Brief $r)
    Assert (-not (Test-Path -LiteralPath (Join-Path $work 'trash_backup'))) 'dry-run: папка бэкапа не создана'
    Assert (Test-Path -LiteralPath (Join-Path $work 'a.tmp')) 'dry-run: исходные файлы на месте'

    $r = Invoke-Tool -ToolArgs @('.', '.TMP', '--recursive', '--apply') -Cwd $work
    Assert ($r.Code -eq 0 -and $r.Out.Contains('ВЫПОЛНЕНИЕ (--apply)')) 'apply: код 0' (Brief $r)
    Assert ($r.Out.Contains('Найдено подходящих файлов:     5') -and $r.Out.Contains('Перемещено в бэкап:            5') -and $r.Out.Contains('Пропущено из-за ошибок:        0')) 'apply: найдено 5, перемещено 5' (Brief $r)
    Assert ($r.Out.Contains('1500 Б') -and $r.Out.Contains('(1.46 КиБ)')) 'apply: освобождено 1500 Б' (Brief $r)
    Assert (-not (Test-Path -LiteralPath (Join-Path $work 'a.tmp')) -and -not (Test-Path -LiteralPath (Join-Path $work 'sub\deep\e.TMP'))) 'apply: .tmp/.TMP файлы перемещены'
    Assert ((Test-Path -LiteralPath (Join-Path $work 'keep.log')) -and (Test-Path -LiteralPath (Join-Path $work 'noext')) -and (Test-Path -LiteralPath (Join-Path $work '.tmp')) -and (Test-Path -LiteralPath (Join-Path $work 'data.tmp.bak')) -and (Test-Path -LiteralPath (Join-Path $work 'sub\deep\readme.md'))) 'apply: файлы с другими расширениями не тронуты'
    $backupDirs = @(Get-ChildItem -LiteralPath (Join-Path $work 'trash_backup') -Directory)
    Assert ($backupDirs.Count -eq 1) 'apply: создана одна папка бэкапа внутри цели' ("dirs=" + $backupDirs.Count)
    $backup1 = $backupDirs[0].FullName
    $backupFiles1 = @(Get-ChildItem -LiteralPath $backup1 -Recurse -File)
    Assert ($backupFiles1.Count -eq 5) 'apply: в бэкапе 5 файлов' ("files=" + $backupFiles1.Count)
    Assert ((Test-Path -LiteralPath (Join-Path $backup1 'a.tmp')) -and (Test-Path -LiteralPath (Join-Path $backup1 'B.TMP')) -and (Test-Path -LiteralPath (Join-Path $backup1 'sub\d.tmp')) -and (Test-Path -LiteralPath (Join-Path $backup1 'sub\deep\e.TMP'))) 'apply: структура папок в бэкапе сохранена'
    Assert (-not (Test-Path -LiteralPath (Join-Path $backup1 'trash_backup'))) 'apply: бэкап не попал сам в себя'

    # Повторный запуск: старый trash_backup должен быть исключён, даже если он внутри цели.
    Write-Sized (Join-Path $work 'new.tmp') 10
    Write-Sized (Join-Path $work 'sub\deep\new2.Tmp') 20
    $r = Invoke-Tool -ToolArgs @('.', 'tmp', '--recursive', '--apply') -Cwd $work
    Assert ($r.Code -eq 0 -and $r.Out.Contains('Найдено подходящих файлов:     2') -and $r.Out.Contains('Перемещено в бэкап:            2')) 'повторный apply: найдено и перемещено 2' (Brief $r)
    Assert ($r.Out.Contains('папка бэкапа исключена из очистки')) 'повторный apply: trash_backup исключён из обхода' (Brief $r)
    $backupDirs = @(Get-ChildItem -LiteralPath (Join-Path $work 'trash_backup') -Directory)
    Assert ($backupDirs.Count -eq 2) 'повторный apply: появилась вторая папка бэкапа' ("dirs=" + $backupDirs.Count)
    $backupFiles1 = @(Get-ChildItem -LiteralPath $backup1 -Recurse -File)
    Assert ($backupFiles1.Count -eq 5) 'повторный apply: старый бэкап не изменён (5 файлов)' ("files=" + $backupFiles1.Count)
    $backup2 = ($backupDirs | Where-Object { $_.FullName -ne $backup1 } | Select-Object -First 1).FullName
    Assert ((Test-Path -LiteralPath (Join-Path $backup2 'new.tmp')) -and (Test-Path -LiteralPath (Join-Path $backup2 'sub\deep\new2.Tmp'))) 'повторный apply: новые файлы во втором бэкапе'
    Assert ((Test-Path -LiteralPath (Join-Path $work 'keep.log')) -and (Test-Path -LiteralPath (Join-Path $work 'sub\keep.txt'))) 'повторный apply: посторонние файлы на месте'

    # ------------------------------------------------------------------ 3. Без --recursive вложенные папки не обходятся
    $nr = Join-Path $root 'nonrec'
    $nrCwd = Join-Path $root 'nonrec_cwd'
    [void](New-Item -ItemType Directory -Force -Path $nrCwd)
    Write-Sized (Join-Path $nr 'top.tmp') 10
    Write-Sized (Join-Path $nr 'sub\nested.tmp') 20
    $r = Invoke-Tool -ToolArgs @($nr, 'tmp') -Cwd $nrCwd
    Assert ($r.Code -eq 0 -and $r.Out.Contains('Найдено подходящих файлов:     1') -and $r.Out.Contains('Будет перемещено в бэкап:      1')) 'без --recursive: найден только верхний уровень' (Brief $r)
    Assert (-not (Test-Path -LiteralPath (Join-Path $nrCwd 'trash_backup'))) 'dry-run: бэкап в cwd не создан'
    $r = Invoke-Tool -ToolArgs @($nr, 'TMP', '--apply') -Cwd $nrCwd
    Assert ($r.Code -eq 0 -and $r.Out.Contains('Перемещено в бэкап:            1')) 'без --recursive: перемещён 1 файл' (Brief $r)
    $nrBackup = @(Get-ChildItem -LiteralPath (Join-Path $nrCwd 'trash_backup') -Directory)[0].FullName
    Assert ((Test-Path -LiteralPath (Join-Path $nrBackup 'top.tmp')) -and (Test-Path -LiteralPath (Join-Path $nr 'sub\nested.tmp'))) 'без --recursive: вложенный файл остался на месте'
    Assert (-not (Test-Path -LiteralPath (Join-Path $nr 'trash_backup'))) 'бэкап по умолчанию создаётся в cwd, а не в цели'

    # ------------------------------------------------------------------ 4. Конфликты имён в бэкапе
    $col = Join-Path $root 'collisions'
    $colBak = Join-Path $root 'collisions_backup'
    Write-Text (Join-Path $col 'report.tmp') 'NEW_TOP'
    Write-Text (Join-Path $col 'sub\report.tmp') 'NEW_SUB'
    Write-Text (Join-Path $col 'other.TMP') 'NEW_OTHER'
    Write-Text (Join-Path $colBak 'report.tmp') 'OLD_TOP'
    Write-Text (Join-Path $colBak 'other.TMP') 'OLD_OTHER'

    $r = Invoke-Tool -ToolArgs @($col, '.tmp', '--recursive', '--backup', $colBak, '--dry-run')
    Assert ($r.Code -eq 0 -and $r.Out.Contains('report (1).tmp') -and $r.Out.Contains('other (1).TMP') -and $r.Out.Contains('sub\report.tmp')) 'dry-run: конфликтные имена показаны с суффиксом (1)' (Brief $r)
    Assert ((Read-Text (Join-Path $colBak 'report.tmp')) -eq 'OLD_TOP' -and -not (Test-Path -LiteralPath (Join-Path $colBak 'report (1).tmp'))) 'dry-run: бэкап не изменён'

    $r = Invoke-Tool -ToolArgs @($col, '.tmp', '--recursive', '--backup', $colBak, '--apply')
    Assert ($r.Code -eq 0 -and $r.Out.Contains('Перемещено в бэкап:            3')) 'конфликты: перемещено 3 файла' (Brief $r)
    Assert ((Read-Text (Join-Path $colBak 'report.tmp')) -eq 'OLD_TOP' -and (Read-Text (Join-Path $colBak 'report (1).tmp')) -eq 'NEW_TOP') 'конфликты: report.tmp не перезаписан, новый — report (1).tmp'
    Assert ((Read-Text (Join-Path $colBak 'other.TMP')) -eq 'OLD_OTHER' -and (Read-Text (Join-Path $colBak 'other (1).TMP')) -eq 'NEW_OTHER') 'конфликты: other.TMP не перезаписан, новый — other (1).TMP'
    Assert ((Read-Text (Join-Path $colBak 'sub\report.tmp')) -eq 'NEW_SUB') 'конфликты: вложенная структура сохранена'
    Assert (-not (Test-Path -LiteralPath (Join-Path $col 'report.tmp')) -and -not (Test-Path -LiteralPath (Join-Path $col 'sub\report.tmp'))) 'конфликты: источники перемещены'

    # ------------------------------------------------------------------ 5. --hard-delete: только явно и только с --apply
    $hd = Join-Path $root 'hard'
    $hdCwd = Join-Path $root 'hard_cwd'
    [void](New-Item -ItemType Directory -Force -Path $hdCwd)
    Write-Sized (Join-Path $hd 'x.tmp') 10
    Write-Sized (Join-Path $hd 'y.TMP') 20
    Write-Text (Join-Path $hd 'keep.txt') 'keep'
    $r = Invoke-Tool -ToolArgs @($hd, 'tmp', '--hard-delete') -Cwd $hdCwd
    Assert ($r.Code -eq 0 -and $r.Out.Contains('Будет удалено безвозвратно:    2') -and $r.Out.Contains('Будет перемещено в бэкап:      0') -and $r.Out.Contains('30 Б')) '--hard-delete без --apply: только предпросмотр' (Brief $r)
    Assert ((Test-Path -LiteralPath (Join-Path $hd 'x.tmp')) -and (Test-Path -LiteralPath (Join-Path $hd 'y.TMP')) -and -not (Test-Path -LiteralPath (Join-Path $hdCwd 'trash_backup'))) '--hard-delete без --apply: файлы на месте'
    $r = Invoke-Tool -ToolArgs @($hd, 'tmp', '--apply', '--hard-delete') -Cwd $hdCwd
    Assert ($r.Code -eq 0 -and $r.Out.Contains('Удалено безвозвратно:          2') -and $r.Out.Contains('Перемещено в бэкап:            0')) '--apply --hard-delete: удалено 2' (Brief $r)
    Assert (-not (Test-Path -LiteralPath (Join-Path $hd 'x.tmp')) -and -not (Test-Path -LiteralPath (Join-Path $hd 'y.TMP')) -and (Test-Path -LiteralPath (Join-Path $hd 'keep.txt'))) '--hard-delete: удалены только подходящие файлы'
    Assert (-not (Test-Path -LiteralPath (Join-Path $hdCwd 'trash_backup'))) '--hard-delete: бэкап не создаётся'

    # ------------------------------------------------------------------ 6. Пустая папка и отсутствие совпадений
    $empty = Join-Path $root 'empty'
    $emptyCwd = Join-Path $root 'empty_cwd'
    [void](New-Item -ItemType Directory -Force -Path $empty)
    [void](New-Item -ItemType Directory -Force -Path $emptyCwd)
    $r = Invoke-Tool -ToolArgs @($empty, 'tmp', '--apply') -Cwd $emptyCwd
    Assert ($r.Code -eq 0 -and $r.Out.Contains('не найдено') -and $r.Out.Contains('Найдено подходящих файлов:     0') -and $r.Out.Contains('Перемещено в бэкап:            0')) 'пустая папка: код 0, нулевые метрики' (Brief $r)
    Assert (-not (Test-Path -LiteralPath (Join-Path $emptyCwd 'trash_backup'))) 'пустая папка: бэкап не создаётся'
    $nomatch = Join-Path $root 'nomatch'
    Write-Text (Join-Path $nomatch 'file.log') 'x'
    $r = Invoke-Tool -ToolArgs @($nomatch, 'tmp')
    Assert ($r.Code -eq 0 -and $r.Out.Contains('Найдено подходящих файлов:     0') -and -not $r.Out.Contains('[ПЛАН]')) 'нет совпадений: код 0, плана нет' (Brief $r)

    # ------------------------------------------------------------------ 7. Заблокированный файл: предупреждение и продолжение
    $lockDir = Join-Path $root 'locked'
    $lockBak = Join-Path $root 'locked_backup'
    Write-Sized (Join-Path $lockDir 'locked.tmp') 10
    Write-Sized (Join-Path $lockDir 'free.tmp') 20
    Write-Sized (Join-Path $lockDir 'free2.TMP') 30
    $fs = [System.IO.File]::Open((Join-Path $lockDir 'locked.tmp'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    try {
        $r = Invoke-Tool -ToolArgs @($lockDir, 'tmp', '--apply', '--backup', $lockBak)
        Assert ($r.Code -eq 1) 'заблокированный файл: код 1' (Brief $r)
        Assert ($r.Out.Contains('Найдено подходящих файлов:     3') -and $r.Out.Contains('Перемещено в бэкап:            2') -and $r.Out.Contains('Пропущено из-за ошибок:        1')) 'заблокированный файл: 2 перемещено, 1 пропущен' (Brief $r)
        Assert ($r.Out.Contains('locked.tmp') -and $r.Out.Contains('не удалось переместить в бэкап')) 'заблокированный файл: предупреждение выведено' (Brief $r)
        Assert (Test-Path -LiteralPath (Join-Path $lockDir 'locked.tmp')) 'заблокированный файл: источник остался'
        Assert (-not (Test-Path -LiteralPath (Join-Path $lockDir 'free.tmp')) -and -not (Test-Path -LiteralPath (Join-Path $lockDir 'free2.TMP'))) 'заблокированный файл: остальные файлы обработаны'
        Assert ((Test-Path -LiteralPath (Join-Path $lockBak 'free.tmp')) -and (Test-Path -LiteralPath (Join-Path $lockBak 'free2.TMP')) -and -not (Test-Path -LiteralPath (Join-Path $lockBak 'locked.tmp'))) 'заблокированный файл: бэкап корректен'
    } finally {
        $fs.Dispose()
    }

    $lockHd = Join-Path $root 'locked_hd'
    Write-Sized (Join-Path $lockHd 'locked.tmp') 10
    Write-Sized (Join-Path $lockHd 'free.tmp') 20
    $fs = [System.IO.File]::Open((Join-Path $lockHd 'locked.tmp'), [System.IO.FileMode]::Open, [System.IO.FileAccess]::ReadWrite, [System.IO.FileShare]::None)
    try {
        $r = Invoke-Tool -ToolArgs @($lockHd, 'tmp', '--apply', '--hard-delete')
        Assert ($r.Code -eq 1 -and $r.Out.Contains('Удалено безвозвратно:          1') -and $r.Out.Contains('Пропущено из-за ошибок:        1')) 'заблокированный файл (--hard-delete): 1 удалён, 1 пропущен' (Brief $r)
        Assert ((Test-Path -LiteralPath (Join-Path $lockHd 'locked.tmp')) -and -not (Test-Path -LiteralPath (Join-Path $lockHd 'free.tmp'))) 'заблокированный файл (--hard-delete): locked остался, free удалён'
    } finally {
        $fs.Dispose()
    }

    # ------------------------------------------------------------------ 8. Симлинки и junction: не следовать, цели не трогать
    $extDir = Join-Path $root 'external'
    $linkWork = Join-Path $root 'links'
    $linkBak = Join-Path $root 'links_backup'
    Write-Text (Join-Path $extDir 'victim.tmp') 'VICTIM'
    Write-Text (Join-Path $linkWork 'local.tmp') 'LOCAL'
    $symlinkCreated = $false
    $dirSymlinkCreated = $false
    try {
        [void](New-Item -ItemType SymbolicLink -Path (Join-Path $linkWork 'filelink.tmp') -Target (Join-Path $extDir 'victim.tmp') -ErrorAction Stop)
        $symlinkCreated = $true
    } catch { }
    try {
        [void](New-Item -ItemType SymbolicLink -Path (Join-Path $linkWork 'dirlink') -Target $extDir -ErrorAction Stop)
        $dirSymlinkCreated = $true
    } catch { }
    $juncPath = Join-Path $linkWork 'junc'
    & cmd.exe /c "mklink /J `"$juncPath`" `"$extDir`"" | Out-Null
    $junctionCreated = Test-Path -LiteralPath $juncPath

    $r = Invoke-Tool -ToolArgs @($linkWork, 'tmp', '--apply', '--recursive', '--backup', $linkBak)
    Assert ($r.Code -eq 0 -and $r.Out.Contains('Найдено подходящих файлов:     1') -and $r.Out.Contains('Перемещено в бэкап:            1')) 'ссылки: найден и перемещён только local.tmp' (Brief $r)
    Assert ((Test-Path -LiteralPath (Join-Path $extDir 'victim.tmp')) -and ((Read-Text (Join-Path $extDir 'victim.tmp')) -eq 'VICTIM')) 'ссылки: цель ссылки не тронута'
    Assert ((Test-Path -LiteralPath (Join-Path $linkBak 'local.tmp')) -and -not (Test-Path -LiteralPath (Join-Path $linkBak 'victim.tmp'))) 'ссылки: в бэкапе только local.tmp'
    if ($symlinkCreated) {
        Assert ($r.Out.Contains('filelink.tmp') -and $r.Out.Contains('симлинк') -and $r.Out.Contains('Пропущено симлинков:           1')) 'симлинк-файл: предупреждение и счётчик' (Brief $r)
        Assert (Test-Path -LiteralPath (Join-Path $linkWork 'filelink.tmp')) 'симлинк-файл остался на месте'
    } else {
        Write-Host 'SKIP  симлинк-файл: нет прав на создание симлинков (нужен администратор или режим разработчика)'
    }
    if (-not $junctionCreated) { Write-Host 'WARN  junction не создан (нужна NTFS)' }
    if ($dirSymlinkCreated) {
        Assert (Test-Path -LiteralPath (Join-Path $linkWork 'dirlink')) 'симлинк-папка осталась на месте'
    }

    # ------------------------------------------------------------------ 9. --backup внутри цели: исключение и конфликты
    $in = Join-Path $root 'inside'
    $inBak = Join-Path $in 'backup'
    Write-Text (Join-Path $in 'x.tmp') 'NEW_X'
    Write-Text (Join-Path $inBak 'keep.tmp') 'OLD_KEEP'
    Write-Text (Join-Path $inBak 'x.tmp') 'OLD_X'
    $r = Invoke-Tool -ToolArgs @($in, 'tmp', '--recursive', '--apply', '--backup', $inBak)
    Assert ($r.Code -eq 0 -and $r.Out.Contains('Найдено подходящих файлов:     1') -and $r.Out.Contains('Перемещено в бэкап:            1')) '--backup внутри цели: найден только x.tmp' (Brief $r)
    Assert ($r.Out.Contains('Исключено:') -and $r.Out.Contains('исключена из очистки')) '--backup внутри цели: папка бэкапа исключена' (Brief $r)
    Assert ((Read-Text (Join-Path $inBak 'keep.tmp')) -eq 'OLD_KEEP' -and (Read-Text (Join-Path $inBak 'x.tmp')) -eq 'OLD_X' -and (Read-Text (Join-Path $inBak 'x (1).tmp')) -eq 'NEW_X') '--backup внутри цели: старые файлы целы, новый получил (1)'
    Assert (-not (Test-Path -LiteralPath (Join-Path $in 'x.tmp'))) '--backup внутри цели: источник перемещён'

    # ------------------------------------------------------------------ 10. Юникод и пробелы в путях/именах
    $uni = Join-Path $root 'Папка с пробелами'
    $uniBak = Join-Path $root 'uni backup'
    Write-Text (Join-Path $uni 'отчёт.tmp') 'REPORT'
    Write-Text (Join-Path $uni 'DATA.TMP') 'DATA'
    $r = Invoke-Tool -ToolArgs @($uni, 'TMP', '--apply', '--backup', $uniBak)
    Assert ($r.Code -eq 0 -and $r.Out.Contains('отчёт.tmp') -and $r.Out.Contains('Перемещено в бэкап:            2')) 'UTF-8 путь и имя файла: обработано 2' (Brief $r)
    Assert ((Test-Path -LiteralPath (Join-Path $uniBak 'отчёт.tmp')) -and (Test-Path -LiteralPath (Join-Path $uniBak 'DATA.TMP'))) 'UTF-8: файлы в бэкапе с корректными именами'
    Assert ($r.Out.Contains('Папка с пробелами') -and $r.Out.Contains('uni backup')) 'UTF-8: пути в выводе читаемы'
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host ("Итого: {0} PASS, {1} FAIL" -f $script:passed, $script:failed)
if ($script:failed -gt 0) { exit 1 }
