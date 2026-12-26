# Compare both backtrace variants with the Linux reference and show each failure in full.
# tools/windows/debug-programs.ps1 -Programs build/windows-debug
param([Parameter(Mandatory = $true)][string]$Programs, [switch]$WineOnly)
$ErrorActionPreference = 'Stop'
if ($WineOnly) {
    $cases = @(Get-Content "$PSScriptRoot/../../tests/cases/windows/programs.txt" | ForEach-Object {
        if ($_ -match '^tests/cases/(\S+)\.ab\s+\d+\s+wine\s*$') { $Matches[1] -replace '[/.]', '-' }
    })
    if (!$cases.Count) { 'No Wine-only programs listed'; exit 0 }
    foreach ($case in $cases) {
        if (!(Test-Path -LiteralPath (Join-Path $Programs "$case.expected"))) { throw "missing $case.expected" }
    }
}
$symbolizer = (Get-Command llvm-symbolizer -ErrorAction SilentlyContinue).Source
if (-not $symbolizer) { $symbolizer = 'C:\Program Files\LLVM\bin\llvm-symbolizer.exe' }
$failed = @()
$references = @(Get-ChildItem -LiteralPath $Programs -Filter '*.expected')
if (!$references.Count) { throw 'missing debug program references' }
foreach ($reference in $references) {
    foreach ($suffix in '.exe', '-release.exe') {
        if (!(Test-Path -LiteralPath (Join-Path $Programs ($reference.BaseName + $suffix)))) {
            throw "missing $($reference.BaseName)$suffix"
        }
    }
}
foreach ($image in (Get-ChildItem -LiteralPath $Programs -Filter '*.exe' | Sort-Object Name)) {
    $name = $image.BaseName
    "=== $name"
    $work = Join-Path $Programs "$name.run"
    New-Item -ItemType Directory -Force -Path $work | Out-Null
    $stdout = Join-Path $work 'out.txt'
    $stderr = Join-Path $work 'err.txt'
    $process = Start-Process -FilePath $image.FullName -WorkingDirectory $work -PassThru -NoNewWindow `
        -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    if (-not $process.WaitForExit(120000)) { $process.Kill($true); $process.WaitForExit(); $failed += $name; "killed after 120 s" }
    $code = $process.ExitCode
    "exit code $code ($('0x{0:X8}' -f ([BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$code), 0))))"
    '--- stdout'
    Get-Content -LiteralPath $stdout -ErrorAction SilentlyContinue | ForEach-Object { "  $_" }
    '--- stderr'
    $report = @(Get-Content -LiteralPath $stderr -ErrorAction SilentlyContinue)
    $report | ForEach-Object { "  $_" }
    $baseName = $name -replace "-release$", ""
    $expected = [IO.File]::ReadAllText((Join-Path $Programs "$baseName.expected"))
    $wanted = [int](Get-Content -Raw -LiteralPath (Join-Path $Programs "$baseName.status"))
    $actual = [IO.File]::ReadAllText($stdout).Replace("`r`n", "`n")
    if ($code -ne $wanted -or $actual -cne $expected) {
        "Expected status $wanted and stdout:"
        $expected
        $failed += $name
    }
    $loadLine = $report | Where-Object { $_ -match '^load address 0x' } | Select-Object -First 1
    $frames = @($report | Where-Object { $_ -match '^0x[0-9a-f]+ in ' })
    if ($loadLine -and $frames.Count -gt 0 -and (Test-Path -LiteralPath $symbolizer)) {
        $bytes = [IO.File]::ReadAllBytes($image.FullName)
        $header = [BitConverter]::ToInt32($bytes, 60)
        $base = [BitConverter]::ToUInt64($bytes, $header + 48)
        $load = [Convert]::ToUInt64(($loadLine -replace '^load address 0x', ''), 16)
        $addresses = $frames | ForEach-Object {
            $address = [Convert]::ToUInt64(($_ -split ' ')[0].Substring(2), 16)
            '0x{0:x}' -f ($address - $load + $base)
        }
        '--- symbolized stack'
        & $symbolizer "--obj=$($image.FullName)" --inlining --pretty-print @addresses | ForEach-Object { "  $_" }
    } elseif ($frames.Count -eq 0 -and $code -ne 0 -and $code -ne 42) {
        '(no stack on stderr: the exception handler did not run, or ran out of stack)'
    }
}
$global:LASTEXITCODE = 0
exit 0
