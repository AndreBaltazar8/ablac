# The same pre-LLVM cases as test-windows-compiler.sh. Lay out the standard
# library beside the stub image, outside the working directory.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/invoke-program.ps1"
$package = Join-Path $PWD 'build/capture-package'
$work = Join-Path $PWD 'build/capture-work'
New-Item -ItemType Directory -Force "$package/bin", "$package/share/abla", "$work/capture" | Out-Null
Copy-Item ablac.exe "$package/bin/"
foreach ($dir in 'stdlib', 'runtime') {
    New-Item -ItemType Junction -Path "$package/share/abla/$dir" -Target (Join-Path $PWD $dir) | Out-Null
}
Copy-Item tests/cases/windows/capture.ab "$work/capture/main.ab"
$compiler = "$package/bin/ablac.exe"
$env:ABLA_SYSROOT = $null
$env:ABLA_STDLIB = $null
Push-Location $work
try {
    $version = Invoke-TestProgram $compiler '--version'
    if (($version.Out + $version.Err) -notmatch '^ablac [0-9]') { throw 'no compiler version' }
    $hello = "import `"abla/io`"`nfun main {   println(`"hello`")   }`n"
    Set-Content hello.ab -NoNewline -Value $hello
    $null = Invoke-TestProgram $compiler @('fmt', 'hello.ab')
    if ((Get-Content hello.ab -Raw) -ceq $hello) { throw 'fmt left hello.ab unchanged' }
    $build = Invoke-TestProgram $compiler @('build', 'hello.ab', '-o', 'hello.exe') @(1, 2)
    if (($build.Out + $build.Err) -notmatch 'E_LLVM') { throw "expected LLVM stub error: $($build.Err)" }
    Set-Content capture/abla.toml -Value 'compileCapabilities = ["process.io"]'
    $env:ABLA_COMPILE_EVAL = 'interp'
    $run = Invoke-TestProgram $compiler @('build', 'capture/main.ab', '-o', 'capture.exe') @(1, 2)
    $log = $run.Out + $run.Err
    foreach ($match in "capture version: failure='' exit=0 read=[0-9]+ ablac [0-9]",
            "(?m)capture limit: failure='output-limit' exit=-?[0-9]+ read=4 *$",
            "capture missing: failure='launch'") {
        if ($log -cnotmatch $match) { throw "missing $match in $log" }
    }
    if ($log -match 'unsupported Linux system call') { throw $log }
} finally {
    Pop-Location
}
