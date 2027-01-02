# Packages through a real git on Windows (used by exercise-toolchain.ps1, which holds the toolchain to System32 first; Wine has no git, so
# this runs nowhere else). The dependency is a small repository made here and git reads github.com/owner/dep from it: no network.
#   - `package update` writes the lock, and a build gets the locked package and runs;
#   - `package install` fills an empty package cache from the lock;
#   - `package vendor` copies the package into the project, which then builds --offline with another empty cache.
# The package has an executable file and a symbolic link, as most have a script: both are in its digest, and Windows has neither.
# The repository has a text file in CRLF and git is told core.autocrlf=true, as Git for Windows installs it: the package's digest covers the
# files as committed, whatever that setting does to a checkout. The project's path has a space and an accent.
function Check-Packages([string]$ablac, [string]$git, [string]$directory) {
    $saved = @{}
    foreach ($name in 'PATH', 'ABLA_CACHE_DIR', 'ABLA_PACKAGE_CACHE', 'GIT_CONFIG_GLOBAL', 'GIT_CONFIG_NOSYSTEM') {
        $saved[$name] = [Environment]::GetEnvironmentVariable($name)
    }
    $place = Get-Location
    try {
        $env:PATH = (Split-Path -Parent $git) + [IO.Path]::PathSeparator + $env:PATH
        New-Item -ItemType Directory -Path $directory | Out-Null
        $repository = Join-Path $directory 'dep'
        New-Item -ItemType Directory -Path $repository | Out-Null
        $env:ABLA_CACHE_DIR = Join-Path $directory 'compiler-cache'
        $env:GIT_CONFIG_GLOBAL = Join-Path $directory 'gitconfig'
        $env:GIT_CONFIG_NOSYSTEM = '1'
        $address = $repository.Replace('\', '/')
        [IO.File]::WriteAllText($env:GIT_CONFIG_GLOBAL, "[core]`n`tautocrlf = true`n[safe]`n`tdirectory = *`n" +
            "[user]`n`tname = test`n`temail = test@example.invalid`n" +
            "[url `"$address`"]`n`tinsteadOf = https://github.com/owner/dep.git`n")
        [IO.File]::WriteAllText((Join-Path $repository 'abla.toml'), "name = `"dep`"`nversion = `"0.1.0`"`nentry = `"dep.ab`"`n")
        [IO.File]::WriteAllText((Join-Path $repository 'dep.ab'), "fun depValue(): int = 7`n")
        [IO.File]::WriteAllText((Join-Path $repository 'notes.txt'), "one`r`ntwo`r`n")
        [IO.File]::WriteAllText((Join-Path $repository '.gitattributes'), "notes.txt -text`n")
        Run $git @('-C', $repository, 'init', '--quiet', '--initial-branch=main') 'git init' | Out-Null
        # An executable file and a link, which the digest covers and Windows doesn't have. They are set in the index, as on Linux they come with the files.
        [IO.File]::WriteAllText((Join-Path $repository 'run.sh'), "#!/bin/sh`n")
        [IO.File]::WriteAllText((Join-Path $repository 'link.ab'), 'dep.ab')
        Run $git @('-C', $repository, 'add', '-A') 'git add' | Out-Null
        Run $git @('-C', $repository, 'update-index', '--chmod=+x', 'run.sh') 'git update-index' | Out-Null
        $blob = (Run $git @('-C', $repository, 'hash-object', 'link.ab') 'git hash-object').Trim()
        Run $git @('-C', $repository, 'update-index', '--cacheinfo', "120000,$blob,link.ab") 'git update-index' | Out-Null
        Run $git @('-C', $repository, 'commit', '--quiet', '-m', 'first') 'git commit' | Out-Null

        $project = Join-Path $directory "my proj$([char]0xe9)t"
        New-Item -ItemType Directory -Path $project | Out-Null
        [IO.File]::WriteAllText((Join-Path $project 'abla.toml'), "name = `"app`"`nversion = `"0.1.0`"`nentry = `"main.ab`"`n")
        [IO.File]::WriteAllText((Join-Path $project 'main.ab'),
            "import `"abla/io`"`nimport github(`"owner/dep`")`nfun main { println(`"value `${depValue()}`") }`n")
        Set-Location -LiteralPath $project

        function Check-Program([string]$label, [string[]]$options) {
            $program = Join-Path $project "$label.exe"
            Run $ablac (@('build', 'main.ab', '--no-cache', '-o', "$label.exe") + $options) "package build ($label)" | Out-Null
            $said = (Run $program @() "package run ($label)").Trim()
            if ($said -cne 'value 7') { Fail "the program with a package ($label) printed '$said'" }
        }
        $env:ABLA_PACKAGE_CACHE = Join-Path $directory 'packages-update'
        Run $ablac @('package', 'update') 'package update' | Out-Null
        if (-not (Test-Path -LiteralPath (Join-Path $project 'abla.lock') -PathType Leaf)) { Fail 'package update wrote no abla.lock' }
        Check-Program 'updated' @()

        $env:ABLA_PACKAGE_CACHE = Join-Path $directory 'packages-install'
        Run $ablac @('package', 'install') 'package install' | Out-Null
        Check-Program 'installed' @('--offline')

        Run $ablac @('package', 'vendor') 'package vendor' | Out-Null
        if (-not (Test-Path -LiteralPath (Join-Path $project 'vendor/dep/dep.ab') -PathType Leaf)) { Fail 'package vendor made no vendor/dep/dep.ab' }
        $env:ABLA_PACKAGE_CACHE = Join-Path $directory 'packages-vendor'
        $generated = Join-Path $project '.abla'
        if (Test-Path -LiteralPath $generated) { Remove-Item -LiteralPath $generated -Recurse -Force }
        Check-Program 'vendored' @('--offline')
        Write-Host 'windows toolchain: package update, install and vendor work with git, and the vendored package builds offline'
    } finally {
        Set-Location -LiteralPath $place.Path
        foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name]) }
    }
}

# A release WebAssembly program needs nothing beside the compiler; the user's own wasm-opt makes it smaller (the compiler sets its
# variable itself: Windows has no `env`).
function Check-Wasm([string]$ablac, [string]$wasmOpt, [string]$directory) {
    $saved = $env:PATH
    try {
        New-Item -ItemType Directory -Path $directory | Out-Null
        $source = Join-Path $directory 'hello.ab'
        [IO.File]::WriteAllText($source, "import `"abla/io`"`nfun main { println(`"hello`") }`n")
        $plain = Build-Wasm $ablac $source (Join-Path $directory 'plain.wasm') $true
        if (-not $wasmOpt) {
            Write-Host 'windows toolchain: a release wasm32-wasi program builds without clang and wasm-opt; with wasm-opt is NOT checked: none on this machine'
            return
        }
        $env:PATH = ((Split-Path -Parent $wasmOpt), $env:PATH) -join [IO.Path]::PathSeparator
        $small = Build-Wasm $ablac $source (Join-Path $directory 'small.wasm') $false
        if ($small -ge $plain) { Fail "wasm-opt left hello.wasm at $small bytes ($plain without it)" }
        Write-Host "windows toolchain: a release wasm32-wasi program builds without clang, $plain bytes without wasm-opt and $small with it"
    } finally { $env:PATH = $saved }
}

# Builds a release module, checks whether the compiler says that wasm-opt is missing, and returns the module's size.
function Build-Wasm([string]$ablac, [string]$source, [string]$module, [bool]$noted) {
    $output = Run $ablac @('build', $source, '--target', 'wasm32-wasi', '-o', $module, '--no-cache') "release wasm32-wasi build $(Split-Path -Leaf $module)"
    if ($output.Contains('`wasm-opt` was not found') -ne $noted) { Fail "the release wasm32-wasi build printed: $output" }
    $bytes = [IO.File]::ReadAllBytes($module)
    if ($bytes.Length -lt 8 -or $bytes[0] -ne 0 -or $bytes[1] -ne 0x61 -or $bytes[2] -ne 0x73 -or $bytes[3] -ne 0x6d) { Fail "$module is not a WebAssembly module" }
    $bytes.Length
}
