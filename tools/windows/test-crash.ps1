# Native equivalent of test-windows-crash.sh. The stub compiler never needs LLVM-C
# for symbolize. It calls the same llvm-symbolizer as the existing store check.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/invoke-program.ps1"
$env:PATH += ';C:\Program Files\LLVM\bin'
$env:ABLA_SYSROOT = $PWD.Path
$env:ABLA_STDLIB = (Join-Path $PWD 'stdlib')
$av = -1073741819 # STATUS_ACCESS_VIOLATION, not the low byte seen under Wine
foreach ($image in 'crash', 'crash-backtrace', 'crash-fast') {
    foreach ($kind in 'panic', 'store', 'overflow') {
        $status = if ($kind -eq 'store') { $av } else { 101 }
        $report = (Invoke-TestProgram "$image.exe" $kind $status).Err
        $line = switch ($kind) {
            panic { 'panic: index 5 out of bounds for array of size 3' }
            store { 'fatal signal: a bad memory access at 0x0000000000000010' }
            overflow { 'panic: stack overflow' }
        }
        if (($report -split "`n") -cnotcontains $line) { throw "missing $line in $report" }
        if ($kind -eq 'overflow') { continue }
        if ($image -eq 'crash') {
            if ($report -match '(?m)^stack ') { throw "unexpected release stack: $report" }
            continue
        }
        if ($image -eq 'crash-fast') {
            if ([regex]::Matches($report, '(?m)^0x').Count -lt 3) { throw "short stack: $report" }
        } else {
            if ($report -cnotmatch '(?m)^0x[0-9a-f]+ in main$' -or $report -notmatch '(?m)^load address 0x') {
                throw "missing main or load address: $report"
            }
            if ($kind -eq 'panic' -and $report -cnotmatch '__ablaRuntimePanicArrayIndex') { throw $report }
            if ($kind -eq 'store' -and ($report -notmatch 'the faulting instruction' -or $report -match 'abla_runtime_windows_fault')) { throw $report }
        }
        $log = "$image-$kind.trace"
        [IO.File]::WriteAllText((Join-Path $PWD $log), $report)
        $frames = (Invoke-TestProgram ablac.exe @('symbolize', "$image.exe", $log)).Out
        $position = if ($kind -eq 'store') { 'crash\.ab:11:' } else { 'crash\.ab:(17|22):' }
        if ($frames -notmatch $position) { throw "missing $position in $frames" }
    }
}
$thread = (Invoke-TestProgram crash-backtrace.exe thread-panic 101).Err
if ($thread -cnotmatch '(?m)^0x[0-9a-f]+ in abla_runtime_thread_entry$') { throw $thread }
foreach ($image in 'crash', 'crash-backtrace', 'crash-fast') {
    $overflow = (Invoke-TestProgram "$image.exe" thread-overflow 101).Err
    if (($overflow -split "`n") -cnotcontains 'panic: stack overflow') { throw "no thread overflow report in $overflow" }
}
$copy = (Invoke-TestProgram crash-backtrace.exe copy $av).Err
if ($copy -cnotmatch '(?m)the faulting instruction\)\n0x[0-9a-f]+ in \S*badCopy$') { throw $copy }
Move-Item crash-backtrace.exe.debug crash-backtrace.exe.moved
try {
    $missing = Invoke-TestProgram ablac.exe @('symbolize', 'crash-backtrace.exe', 'crash-backtrace-store.trace')
    if ($missing.Out -match 'crash\.ab:' -or $missing.Err -notmatch 'no application source line') {
        throw "unexpected result without debug file: $($missing.Out) $($missing.Err)"
    }
} finally {
    Move-Item crash-backtrace.exe.moved crash-backtrace.exe.debug
}
