# Exercise the packaged Windows toolchain the way a user's runner would (release.yml, windows-exercise): unpack
# abla-toolchain-x86_64-windows.zip, then with a PATH that holds nothing but System32 (no clang, no lld-link, no LLVM, no git, no
# Windows SDK) from a directory that is not the toolchain's
#   - `bin\ablac.exe --version` prints `ablac <version>` (the version the release was built as);
#   - a hello-world program builds and runs with the compiler's default cache;
#   - `--fast` builds and runs the same program twice using one cache;
#   - `ablac run` runs it, in process and built (--built);
#   - `ablac new` makes a project, which `ablac run` runs;
#   - a bad memory access and a stack overflow under `ablac run` are named;
#   - compile-time code past the interpreter's trial runs as native code in the compiler;
#   - a program that imports a project module builds and runs;
#   - `--backtrace` builds (the packaged llvm-objcopy.exe is found beside ablac.exe, with no PATH to find it by);
#   - the toolchain moved to another directory still works (it finds its sysroot beside its own image).
# Then with the machine's own tools, which a user installs beside it (exercise-packages.ps1): packages through git from a repository made
# here, and a release WebAssembly build where there are a clang and a wasm-opt it can use (the output says when there are not).
# Any failure stops with a message naming the step.
param(
    [Parameter(Mandatory)][string]$Archive,
    [Parameter(Mandatory)][string]$Version,
    [ValidateSet('x64', 'arm64')][string]$Architecture = 'x64'
)
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false

function Fail([string]$message) { throw "windows toolchain: $message" }
function Run([string]$exe, [string[]]$arguments, [string]$step) {
    Write-Host "step: $step"
    $output = & $exe @arguments 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { Fail "$step failed ($LASTEXITCODE):`n$output" }
    $output
}

. (Join-Path $PSScriptRoot 'move-toolchain.ps1')
. (Join-Path $PSScriptRoot 'exercise-packages.ps1')

# Found before the PATH is cut down to System32 below.
function Find-Tool([string]$name) { (Get-Command $name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1).Source }
$machineGit = Find-Tool 'git'
$machineClang = Find-Tool 'clang'
$machineWasmOpt = Find-Tool 'wasm-opt'

$temp = Join-Path $env:RUNNER_TEMP ('toolchain-' + [Guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $temp | Out-Null
$first = Join-Path $temp 'first'
New-Item -ItemType Directory -Path $first | Out-Null
& "$env:SystemRoot\System32\tar.exe" -xf (Resolve-Path -LiteralPath $Archive).Path -C $first
if ($LASTEXITCODE -ne 0) { Fail 'the archive does not unpack' }
$bundleArchitecture = if ($Architecture -eq 'arm64') { 'aarch64' } else { 'x86_64' }
$top = Join-Path $first "abla-toolchain-$bundleArchitecture-windows"
if ($Architecture -eq 'arm64' -and [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'Arm64') {
    Fail 'the ARM64 toolchain exercise requires an ARM64 operating system'
}
foreach ($required in 'bin\ablac.exe', 'bin\llvm-objcopy.exe', 'share\abla\stdlib', 'share\abla\runtime\windows\imports\kernel32.txt') {
    if (-not (Test-Path -LiteralPath (Join-Path $top $required))) { Fail "the package has no $required" }
}

# Nothing on the PATH but Windows itself: the toolchain must bring everything.
$env:PATH = "$env:SystemRoot\System32"
if ($Architecture -eq 'x64') { $env:PATH += ";$env:SystemRoot" }
foreach ($name in 'ABLA_SYSROOT', 'ABLA_HOME', 'ABLA_LLVM', 'ABLA_LLVM_TOOLS', 'ABLA_LLD') { Remove-Item "Env:$name" -ErrorAction SilentlyContinue }
foreach ($tool in 'clang', 'lld-link', 'llvm-objcopy', 'link', 'cl', 'git') {
    if (Get-Command $tool -ErrorAction SilentlyContinue) { Fail "$tool is still on the PATH; the exercise would not prove the package is self-contained" }
}

function Check-Arm64Image([string]$image) {
    if ($Architecture -ne 'arm64') { return }
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($image))
    try {
        $reader.BaseStream.Position = 0x3c
        $reader.BaseStream.Position = $reader.ReadUInt32()
        if ($reader.ReadUInt32() -ne 0x4550 -or $reader.ReadUInt16() -ne 0xaa64) {
            Fail "$image is not an ARM64 PE"
        }
    } finally {
        $reader.Dispose()
    }
}

function Check-Toolchain([string]$root, [string]$label) {
    $ablac = Join-Path $root 'bin\ablac.exe'
    Check-Arm64Image $ablac
    $reported = (Run $ablac @('--version') "$label --version").Trim()
    if ($reported -cne "ablac $Version") { Fail "$label --version printed '$reported', not 'ablac $Version'" }
    $work = Join-Path $temp "work-$label"
    New-Item -ItemType Directory -Path $work | Out-Null
    Set-Location $work
    $env:ABLA_CACHE_DIR = Join-Path $work 'compiler-cache'
    Set-Content -Path hello.ab -Encoding ascii -Value @'
import "abla/io"
fun main { println("hello from abla on windows") }
'@
    Run $ablac @('build', 'hello.ab', '-o', 'hello.exe') "$label build hello with default cache" | Out-Null
    Check-Arm64Image (Join-Path $work 'hello.exe')
    $said = (Run (Join-Path $work 'hello.exe') @() "$label run hello").Trim()
    if ($said -cne 'hello from abla on windows') { Fail "$label hello printed '$said'" }
    $fastHello = Join-Path $work 'hello-fast.exe'
    foreach ($build in 'first', 'second') {
        Run $ablac @('build', 'hello.ab', '--fast', '-o', 'hello-fast.exe') "$label $build --fast build with default cache" | Out-Null
        Check-Arm64Image $fastHello
        $said = (Run $fastHello @() "$label run $build --fast hello").Trim()
        if ($said -cne 'hello from abla on windows') { Fail "$label $build --fast hello printed '$said'" }
    }
    Write-Host "Windows $Architecture $label passed both --fast builds with the default cache"
    # Compiled in the compiler's own process, and as a cached executable it starts.
    foreach ($mode in '--no-live', '--built') {
        $said = (Run $ablac @('run', $mode, 'hello.ab') "$label run $mode hello").Trim()
        if ($said -cne 'hello from abla on windows') { Fail "$label run $mode hello printed '$said'" }
    }
    Run $ablac @('new', 'demo') "$label new demo" | Out-Null
    Run $ablac @('run', '--project', 'demo') "$label run the new project" | Out-Null
    Set-Content -Path native.ab -Encoding ascii -Value @'
import "abla/io"
import "abla/text"
fun names(n: int): array<string> {
    val out: array<string> = []
    for (i in 0 until n) { if (i % 14 == 0) out.append("item ${i * 2}") }
    out
}
fun count(n: int): int {
    var sum = 0
    for (name in names(n)) sum += name.size
    sum
}
val total = #count(200000)
fun main { println("total ${total}, again ${count(200000)}") }
'@
    $env:ABLA_COMPILE_EVAL = 'jit'
    try { Run $ablac @('build', 'native.ab', '-o', 'native.exe', '--no-cache') "$label build native compile-time code" | Out-Null }
    finally { Remove-Item Env:ABLA_COMPILE_EVAL }
    $said = (Run (Join-Path $work 'native.exe') @() "$label run native compile-time code").Trim()
    if ($said -cne 'total 153175, again 153175') { Fail "$label native compile-time code printed '$said'" }
    # The same under `ablac run`, whose own settings must not reach the compile-time code: asked for, and by itself
    # after enough steps. A panic in it is a compile error, not the end of the compiler. (These pass too when
    # src/ct_jit.ab leaves the run's fault handler settings on: no program found so far shows that one.)
    $spin = @'
import "abla/io"
fun spin(n: int): int {
    var sum = 0
    for (i in 0 until n) sum += i % 3
    sum
}
fun pick(n: int): int = [1, 2][spin(n)]
'@
    Set-Content -Path spin.ab -Encoding ascii -Value "$spin`nval spun = #spin(2000000)`nfun main { println(`"spun `${spun}`") }"
    Set-Content -Path pick.ab -Encoding ascii -Value "$spin`nval picked = #pick(2000000)`nfun main { println(`"picked `${picked}`") }"
    foreach ($eval in 'jit', 'auto') {
        $env:ABLA_COMPILE_EVAL = $eval
        try {
            $said = (Run $ablac @('run', 'native.ab') "$label run native.ab, compile-time code $eval").Trim()
            if ($said -cne 'total 153175, again 153175') { Fail "$label run native.ab ($eval) printed '$said'" }
            $said = (Run $ablac @('run', 'spin.ab') "$label run spin.ab, compile-time code $eval").Trim()
            if ($said -cne 'spun 1999999') { Fail "$label run spin.ab ($eval) printed '$said'" }
            Write-Host "step: $label run pick.ab, compile-time code $eval"
            $said = & $ablac run pick.ab 2>&1 | Out-String
            if ($LASTEXITCODE -ne 1 -or -not $said.Contains('E_EVAL_OUT_OF_BOUNDS') -or -not $said.Contains('compile-time evaluation failed')) {
                Fail "$label run pick.ab ($eval) ended with $LASTEXITCODE and printed '$said'"
            }
        }
        finally { Remove-Item Env:ABLA_COMPILE_EVAL }
    }
    # A program that fails under `ablac run` names its failure, as a built one does.
    Set-Content -Path fault.ab -Encoding ascii -Value @'
import "abla/io"
import "abla/unsafe/memory/raw"
trusted fun bad(at: int): int = ablaUnsafeLoadI64(nativePointerFromAddress(at))
fun main { println("${bad(16)}") }
'@
    Set-Content -Path overflow.ab -Encoding ascii -Value @'
import "abla/io"
@noinline fun down(n: int): int = if (n < 0) 0 else 1 + down(n + 1)
fun main { println("${down(1)}") }
'@
    foreach ($case in @('fault.ab', 'a bad memory access at 0x0000000000000010'), @('overflow.ab', 'panic: stack overflow')) {
        Write-Host "step: $label run $($case[0])"
        $said = & $ablac run $case[0] 2>&1 | Out-String
        if ($LASTEXITCODE -eq 0 -or -not $said.Contains($case[1])) { Fail "$label run $($case[0]) ended with $LASTEXITCODE and printed '$said'" }
    }
    # A program under build/ starts where the current directory is not searched for programs (some tools set this).
    $env:NoDefaultCurrentDirectoryInExePath = '1'
    $said = Run $ablac @('run', '--built', 'hello.ab') "$label run --built hello.ab"
    Remove-Item Env:NoDefaultCurrentDirectoryInExePath
    if (-not $said.Contains('hello from abla on windows')) { Fail "$label run --built printed '$said'" }
    # A test that never ends is stopped with what it started, and the next one runs.
    Set-Content -Path loop.test.ab -Encoding ascii -Value 'fun main { while (true) {} }'
    Set-Content -Path pass.test.ab -Encoding ascii -Value 'fun main: int = 0'
    Write-Host "step: $label test --timeout"
    $said = & $ablac test --timeout 2 loop.test.ab pass.test.ab 2>&1 | Out-String
    if ($LASTEXITCODE -ne 1 -or -not $said.Contains('FAIL loop.test.ab (timeout after 2s)') -or -not $said.Contains('PASS pass.test.ab')) { Fail "$label test --timeout ended with $LASTEXITCODE and printed '$said'" }
    # The stack of a crash, named with what the package brings: no LLVM tool is on PATH here.
    Set-Content -Path crash.ab -Encoding ascii -Value @'
import "abla/io"
@noinline fun inner(values: array<int>, at: int): int = values[at] + 1
fun main { println("${inner([1, 2, 3], 7)}") }
'@
    Run $ablac @('build', 'crash.ab', '--fast', '-o', 'crash.exe') "$label build crash.ab" | Out-Null
    Write-Host "step: $label run crash.exe"
    $crash = & (Join-Path $work 'crash.exe') 2>&1 | Out-String
    if ($LASTEXITCODE -ne 101) { Fail "$label crash.exe ended with $LASTEXITCODE and printed '$crash'" }
    Set-Content -Path crash.log -Encoding ascii -Value $crash
    $said = Run $ablac @('symbolize', 'crash.exe', 'crash.log') "$label symbolize crash.exe"
    if (-not $said.Contains('First application frame: crash.inner at') -or -not $said.Contains('crash.ab:2:')) { Fail "$label symbolize printed '$said'" }
    # A running program takes a save, and one it cannot take (a result type of a function used as a value) starts it again.
    $watched = @'
import "abla/fs"
import "abla/process/arguments"
import "abla/sys/linux/process"
fun value(): int = 1
fun main: int {
    val reading = value
    val first = reading()
    val _written = path(processArgument(0)).writeText("started $first")
    while (value() == first) linuxSleep(1)
    if (value() == 9) 42 else 1
}
'@
    Set-Content -Path watched.ab -Encoding ascii -Value $watched
    Write-Host "step: $label run --watch watched.ab"
    $running = Start-Process -FilePath $ablac -ArgumentList 'run', '--watch', 'watched.ab', '--', 'started.txt' -PassThru -NoNewWindow -RedirectStandardError watched.err
    $null = $running.Handle
    function Await-Start([string]$text) {
        for ($i = 0; $i -lt 600; $i++) {
            if ((Get-Content -Raw -ErrorAction SilentlyContinue started.txt) -eq $text) { return }
            if ($running.HasExited) { break }
            Start-Sleep -Milliseconds 100
        }
        if (-not $running.HasExited) { Stop-Process -Id $running.Id }
        Fail "$label run --watch never wrote '$text': $(Get-Content -Raw watched.err)"
    }
    Await-Start 'started 1'
    Set-Content -Path watched.ab -Encoding ascii -Value $watched.Replace('value(): int = 1', 'value(): i32 = 3')
    Await-Start 'started 3'
    Set-Content -Path watched.ab -Encoding ascii -Value $watched.Replace('value(): int = 1', 'value(): i32 = 9')
    if (-not $running.WaitForExit(60000)) { Stop-Process -Id $running.Id; Fail "$label run --watch did not take the save: $(Get-Content -Raw watched.err)" }
    if ($running.ExitCode -ne 42) { Fail "$label run --watch ended with $($running.ExitCode): $(Get-Content -Raw watched.err)" }
    Set-Content -Path helper.ab -Encoding ascii -Value 'fun answer(): int = 41 + 1'
    Set-Content -Path project.ab -Encoding ascii -Value @'
import "abla/io"
import "helper.ab"
fun main { println("answer ${answer()}") }
'@
    Run $ablac @('build', 'project.ab', '-o', 'project.exe', '--no-cache') "$label build project" | Out-Null
    Check-Arm64Image (Join-Path $work 'project.exe')
    $said = (Run (Join-Path $work 'project.exe') @() "$label run project").Trim()
    if ($said -cne 'answer 42') { Fail "$label project printed '$said'" }
    Run $ablac @('build', 'hello.ab', '-o', 'hello-backtrace.exe', '--no-cache', '--backtrace') "$label build --no-cache --backtrace" | Out-Null
    Check-Arm64Image (Join-Path $work 'hello-backtrace.exe')
    if ($Architecture -eq 'arm64' -and !(Test-Path -LiteralPath (Join-Path $work 'hello-backtrace.exe.debug') -PathType Leaf)) {
        Fail "$label --backtrace did not produce split debug information"
    }
    $said = (Run (Join-Path $work 'hello-backtrace.exe') @() "$label run --backtrace hello").Trim()
    if ($said -cne 'hello from abla on windows') { Fail "$label --backtrace hello printed '$said'" }
}

Check-Toolchain $top 'unpacked'
# Moved to another directory (and another name for the parent): the sysroot is found beside the image, not by where it was unpacked.
$second = Join-Path $temp 'relocated\somewhere else'
New-Item -ItemType Directory -Path (Split-Path -Parent $second) -Force | Out-Null
Move-Toolchain $top $second
if (-not (Test-Path -LiteralPath (Join-Path $second 'bin\ablac.exe'))) { Fail "the moved toolchain has no bin\ablac.exe at $second" }
Check-Toolchain $second 'moved'
Write-Host "windows toolchain: ablac $Version builds with the default cache and with --no-cache, and runs programs from the unpacked and moved toolchain with only System32 on the PATH"
if (-not $machineGit) { Fail 'git is not installed on this machine, so packages are not checked' }
$ablac = Join-Path $second 'bin\ablac.exe'
Check-Packages $ablac $machineGit (Join-Path $temp 'packages')
Check-Wasm $ablac $machineClang $machineWasmOpt 23 (Join-Path $temp 'wasm')
