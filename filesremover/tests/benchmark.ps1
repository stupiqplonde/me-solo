# Замер «как было / как стало» для README (Windows, PowerShell 5.1+).
# Запуск: powershell -NoProfile -ExecutionPolicy Bypass -File tests\benchmark.ps1
#
# «Как было» — эквивалентная ручная рутина, записанная на PowerShell:
# поиск файлов, создание структуры бэкапа, перенос/удаление по одному файлу.
# Это заведомо быстрее настоящего ручного перебора в Проводнике, зато
# воспроизводимо и честно замеряется на том же наборе данных.

param(
    [int]$Files = 2000,
    [int]$Dirs = 40,
    [int]$Repeats = 3
)

$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
$exe = (Resolve-Path (Join-Path $PSScriptRoot '..\build\safeclean.exe')).Path
$root = Join-Path ([System.IO.Path]::GetTempPath()) ('safeclean_bench_' + [Guid]::NewGuid().ToString('N').Substring(0, 8))
[void](New-Item -ItemType Directory -Force -Path $root)

function Quote-Arg([string]$a) {
    if ($null -eq $a -or $a -eq '') { return '""' }
    if ($a -notmatch '[\s"]') { return $a }
    $b = $a -replace '(\\*)"', '$1$1\"'
    $b = $b -replace '(\\+)$', '$1$1'
    return '"' + $b + '"'
}

function Invoke-ExeTimed {
    param([string[]]$ToolArgs, [string]$Cwd)
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $exe
    $psi.WorkingDirectory = $Cwd
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.StandardOutputEncoding = [System.Text.Encoding]::UTF8
    $psi.StandardErrorEncoding = [System.Text.Encoding]::UTF8
    $psi.Arguments = (($ToolArgs | ForEach-Object { Quote-Arg $_ }) -join ' ')
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $p = New-Object System.Diagnostics.Process
    $p.StartInfo = $psi
    [void]$p.Start()
    $out = $p.StandardOutput.ReadToEnd()
    $err = $p.StandardError.ReadToEnd()
    $p.WaitForExit()
    $sw.Stop()
    if ($p.ExitCode -ne 0) { throw ("safeclean завершился с кодом " + $p.ExitCode + ": " + $err) }
    $internal = -1
    if ($out -match 'Время выполнения:\s+(\d+) мс') { $internal = [int]$Matches[1] }
    $moved = 0
    if ($out -match '(?m)^Перемещено в бэкап:\s+(\d+)') { $moved = [int]$Matches[1] }
    $deleted = 0
    if ($out -match '(?m)^Удалено безвозвратно:\s+(\d+)') { $deleted = [int]$Matches[1] }
    return [pscustomobject]@{
        WallMs = $sw.Elapsed.TotalMilliseconds
        InternalMs = $internal
        Moved = $moved
        Deleted = $deleted
        Out = $out
    }
}

function Add-TmpFiles([string]$Data, [int]$Count, [int]$DirCount) {
    $perDir = [int][Math]::Floor($Count / $DirCount)
    for ($d = 0; $d -lt $DirCount; $d++) {
        $dir = Join-Path $Data ('dir{0:D2}' -f ($d + 1))
        if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Force -Path $dir) }
        for ($j = 0; $j -lt $perDir; $j++) {
            $idx = $d * $perDir + $j
            $ext = '.tmp'
            if ($idx % 3 -eq 0) { $ext = '.TMP' } elseif ($idx % 3 -eq 2) { $ext = '.Tmp' }
            $path = Join-Path $dir ('file{0:D4}{1}' -f $idx, $ext)
            $size = 128 + (($idx * 37) % 4000)
            [System.IO.File]::WriteAllBytes($path, (New-Object byte[] $size))
        }
    }
}

function Add-Distractors([string]$Data, [int]$DirCount) {
    for ($d = 0; $d -lt $DirCount; $d++) {
        $dir = Join-Path $Data ('dir{0:D2}' -f ($d + 1))
        if (-not (Test-Path -LiteralPath $dir)) { [void](New-Item -ItemType Directory -Force -Path $dir) }
        for ($j = 0; $j -lt 25; $j++) {
            $path = Join-Path $dir ('note{0:D3}.txt' -f $j)
            [System.IO.File]::WriteAllText($path, ('x' * 50), (New-Object System.Text.UTF8Encoding($false)))
        }
    }
}

function Get-MatchingFiles([string]$Data) {
    return @(Get-ChildItem -LiteralPath $Data -Recurse -File -Filter '*.tmp' |
             Where-Object { $_.Extension -ieq '.tmp' -and (($_.Attributes -band [IO.FileAttributes]::ReparsePoint) -eq 0) })
}

function Measure-Median([double[]]$Values) {
    $sorted = @($Values | Sort-Object)
    $n = $sorted.Count
    if ($n % 2 -eq 1) { return $sorted[($n - 1) / 2] }
    return ($sorted[$n / 2 - 1] + $sorted[$n / 2]) / 2.0
}

$results = @{
    PreviewPs = @(); PreviewTool = @(); PreviewToolInternal = @()
    MovePs = @(); MoveTool = @(); MoveToolInternal = @()
    DeletePs = @(); DeleteTool = @(); DeleteToolInternal = @()
    Bytes = @()
}

try {
    for ($rep = 1; $rep -le $Repeats; $rep++) {
        $base = Join-Path $root ('run' + $rep)
        $data = Join-Path $base 'data'
        $cwd = Join-Path $base 'cwd'
        [void](New-Item -ItemType Directory -Force -Path $cwd)

        Add-TmpFiles -Data $data -Count $Files -DirCount $Dirs
        Add-Distractors -Data $data -DirCount $Dirs

        # --- Предпросмотр: как было (PowerShell) ---
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $found = Get-MatchingFiles -Data $data
        $bytes = ($found | Measure-Object -Property Length -Sum).Sum
        $sw.Stop()
        $results.PreviewPs += $sw.Elapsed.TotalMilliseconds
        if ($found.Count -ne $Files) { throw "Ожидалось $Files файлов, найдено $($found.Count)" }

        # --- Предпросмотр: как стало (safeclean, dry-run по умолчанию) ---
        $r = Invoke-ExeTimed -ToolArgs @($data, 'tmp', '--recursive') -Cwd $cwd
        $results.PreviewTool += $r.WallMs
        $results.PreviewToolInternal += $r.InternalMs
        if ($r.Moved -ne 0 -or $r.Deleted -ne 0) { throw 'dry-run не должен ничего перемещать' }

        # --- Перенос в бэкап: как было (PowerShell) ---
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $psBackup = Join-Path $base 'ps_backup'
        [void](New-Item -ItemType Directory -Force -Path $psBackup)
        $allDirs = @(Get-ChildItem -LiteralPath $data -Recurse -Directory)
        foreach ($d in $allDirs) {
            $rel = $d.FullName.Substring($data.Length).TrimStart('\')
            [void](New-Item -ItemType Directory -Force -Path (Join-Path $psBackup $rel))
        }
        $found = Get-MatchingFiles -Data $data
        $movedBytes = 0
        foreach ($f in $found) {
            $movedBytes += $f.Length
            $rel = $f.FullName.Substring($data.Length).TrimStart('\')
            Move-Item -LiteralPath $f.FullName -Destination (Join-Path $psBackup $rel)
        }
        $sw.Stop()
        $results.MovePs += $sw.Elapsed.TotalMilliseconds
        if ((Get-MatchingFiles -Data $data).Count -ne 0) { throw 'PowerShell-перенос оставил .tmp файлы' }

        # --- Перенос в бэкап: как стало (safeclean --apply) ---
        Add-TmpFiles -Data $data -Count $Files -DirCount $Dirs
        $r = Invoke-ExeTimed -ToolArgs @($data, 'tmp', '--recursive', '--apply') -Cwd $cwd
        $results.MoveTool += $r.WallMs
        $results.MoveToolInternal += $r.InternalMs
        if ($r.Moved -ne $Files) { throw "safeclean переместил $($r.Moved), ожидалось $Files" }
        if ((Get-MatchingFiles -Data $data).Count -ne 0) { throw 'safeclean-перенос оставил .tmp файлы' }

        # --- Безвозвратное удаление: как было (PowerShell) ---
        Add-TmpFiles -Data $data -Count $Files -DirCount $Dirs
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $found = Get-MatchingFiles -Data $data
        foreach ($f in $found) { Remove-Item -LiteralPath $f.FullName -Force }
        $sw.Stop()
        $results.DeletePs += $sw.Elapsed.TotalMilliseconds

        # --- Безвозвратное удаление: как стало (safeclean --apply --hard-delete) ---
        Add-TmpFiles -Data $data -Count $Files -DirCount $Dirs
        $r = Invoke-ExeTimed -ToolArgs @($data, 'tmp', '--recursive', '--apply', '--hard-delete') -Cwd $cwd
        $results.DeleteTool += $r.WallMs
        $results.DeleteToolInternal += $r.InternalMs
        if ($r.Deleted -ne $Files) { throw "safeclean удалил $($r.Deleted), ожидалось $Files" }
        if ((Get-MatchingFiles -Data $data).Count -ne 0) { throw 'safeclean-удаление оставило .tmp файлы' }
        $leftTxt = @(Get-ChildItem -LiteralPath $data -Recurse -File -Filter '*.txt').Count
        if ($leftTxt -ne ($Dirs * 25)) { throw 'посторонние .txt файлы были затронуты' }

        $results.Bytes += $bytes
        Remove-Item -LiteralPath $base -Recurse -Force
    }
} finally {
    Remove-Item -LiteralPath $root -Recurse -Force -ErrorAction SilentlyContinue
}

$pPs = Measure-Median $results.PreviewPs
$pTl = Measure-Median $results.PreviewTool
$mPs = Measure-Median $results.MovePs
$mTl = Measure-Median $results.MoveTool
$dPs = Measure-Median $results.DeletePs
$dTl = Measure-Median $results.DeleteTool

Write-Host ("Набор: {0} файлов .tmp/.TMP/.Tmp в {1} папках + {2} файлов .txt; повторов: {3}; медиана, мс" -f $Files, $Dirs, ($Dirs * 25), $Repeats)
Write-Host ("Проверено байт .tmp: {0}" -f $results.Bytes[0])
Write-Host ''
Write-Host ("{0,-34} | {1,18} | {2,18} | {3,9}" -f 'Операция', 'Как было (PS), мс', 'Как стало (tool), мс', 'Ускорение')
Write-Host ('-' * 90)
Write-Host ("{0,-34} | {1,18:F1} | {2,18:F1} | {3,8:F1}x" -f 'Предпросмотр (dry-run)', $pPs, $pTl, ($pPs / $pTl))
Write-Host ("{0,-34} | {1,18:F1} | {2,18:F1} | {3,8:F1}x" -f 'Перенос в бэкап (apply)', $mPs, $mTl, ($mPs / $mTl))
Write-Host ("{0,-34} | {1,18:F1} | {2,18:F1} | {3,8:F1}x" -f 'Удаление (--hard-delete)', $dPs, $dTl, ($dPs / $dTl))
Write-Host ''
Write-Host ("Внутренний замер safeclean (медиана, мс): dry-run {0}; apply {1}; hard-delete {2}" -f (Measure-Median $results.PreviewToolInternal), (Measure-Median $results.MoveToolInternal), (Measure-Median $results.DeleteToolInternal))
Write-Host ("Все замеры wall-clock, мс: preview PS [{0}] tool [{1}]; move PS [{2}] tool [{3}]; delete PS [{4}] tool [{5}]" -f ($results.PreviewPs -join ', '), ($results.PreviewTool -join ', '), ($results.MovePs -join ', '), ($results.MoveTool -join ', '), ($results.DeletePs -join ', '), ($results.DeleteTool -join ', '))
