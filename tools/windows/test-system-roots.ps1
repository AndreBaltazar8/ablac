# The system trust store on real Windows (the runtime's system call 4006), as tools/test-windows-system-roots.sh checks it under Wine:
# tests/cases/windows/system-roots.ab connects to its own TLS server and prints `trusted true|false`, with its certificate in no store, in
# ROOT, also in Disallowed, and in ROOT with an enhanced key usage that names server authentication, lacks it or is empty.
# It writes to the machine's stores: Windows protects a user's ROOT store from direct writes, and the user's view includes the machine's.
# So it runs on a GitHub runner only, and takes the certificate out again whatever happens.
# tools/windows/test-system-roots.ps1 -Program system-roots.exe
param([Parameter(Mandatory = $true)][string]$Program)
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true') { 'system-roots: refused, it changes the trust store of the machine (GitHub runners only)'; exit 1 }
$exe = (Resolve-Path -LiteralPath $Program).Path
$work = Join-Path $PWD 'system-roots-run'
New-Item -ItemType Directory -Force -Path $work | Out-Null
$script:failed = $false

function Invoke-Program([string[]]$Arguments) {
    $out = Join-Path $work 'out.txt'
    $options = @{ FilePath = $exe; WorkingDirectory = $work; PassThru = $true; NoNewWindow = $true
        RedirectStandardOutput = $out; RedirectStandardError = (Join-Path $work 'err.txt') }
    if ($Arguments.Count -gt 0) { $options.ArgumentList = $Arguments }
    $process = Start-Process @options
    if (-not $process.WaitForExit(60000)) { $process.Kill(); throw 'system-roots.exe ran for more than 60 s' }
    if ($process.ExitCode -ne 0) { throw "system-roots.exe exited with $($process.ExitCode)" }
    @(Get-Content -LiteralPath $out)
}

Invoke-Program @('writecert') | Out-Null
$certificate = [Security.Cryptography.X509Certificates.X509Certificate2]::new((Join-Path $work 'system-roots-cert.pem'))
function Get-Key([string]$Store) { "HKLM:\SOFTWARE\Microsoft\SystemCertificates\$Store\Certificates\$($certificate.Thumbprint)" }

# A serialized certificate element: each property is its id, 1, its length and its bytes (CERT_CERT_PROP_ID 32 holds the certificate, last).
function Get-Property([int]$Id, [byte[]]$Bytes) {
    [byte[]]([BitConverter]::GetBytes($Id) + [BitConverter]::GetBytes(1) + [BitConverter]::GetBytes($Bytes.Length) + $Bytes)
}
function Add-To([string]$Store, [byte[]]$Usage) {
    $blob = [byte[]]@()
    if ($null -ne $Usage) { $blob += Get-Property 9 $Usage }
    $blob += Get-Property 32 $certificate.RawData
    New-Item -Force -Path (Get-Key $Store) | Out-Null
    New-ItemProperty -Force -LiteralPath (Get-Key $Store) -Name Blob -PropertyType Binary -Value ([byte[]]$blob) | Out-Null
}
function Clear-Stores {
    foreach ($store in 'ROOT', 'Disallowed') {
        if (Test-Path -LiteralPath (Get-Key $store)) { Remove-Item -Recurse -Force -LiteralPath (Get-Key $store) }
    }
}
function Test-Trust([string]$Name, [string]$Expected) {
    $lines = Invoke-Program @()
    $line = $lines | Where-Object { $_ -like 'trusted *' } | Select-Object -First 1
    if ($line -ceq "trusted $Expected") { "ok   ${Name}: $line" }
    else { "FAIL ${Name}: expected 'trusted $Expected', got '$line'"; $script:failed = $true }
    # The runner's own roots must be there too: an empty list would make every `false` above meaningless.
    $roots = $lines | Where-Object { $_ -match '^roots [1-9]' }
    if (-not $roots) { "FAIL ${Name}: no system roots were read ($lines)"; $script:failed = $true }
}

[byte[]]$serverAuth = 0x30, 0x0a, 0x06, 0x08, 0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01
[byte[]]$codeSigning = 0x30, 0x0a, 0x06, 0x08, 0x2b, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x03
[byte[]]$noUsage = 0x30, 0x00
try {
    Clear-Stores
    Test-Trust 'no certificate in the stores' 'false'
    Add-To ROOT $null
    Test-Trust 'in ROOT' 'true'
    Add-To Disallowed $null
    Test-Trust 'in ROOT and in Disallowed' 'false'
    Clear-Stores
    Add-To ROOT $codeSigning
    Test-Trust 'in ROOT with an enhanced key usage without server authentication' 'false'
    Clear-Stores
    Add-To ROOT $serverAuth
    Test-Trust 'in ROOT with an enhanced key usage naming server authentication' 'true'
    Clear-Stores
    Add-To ROOT $noUsage
    Test-Trust 'in ROOT with an empty enhanced key usage (every usage disabled)' 'false'
    Clear-Stores
    Test-Trust 'removed again' 'false'
} finally {
    Clear-Stores
}
if ($script:failed) { exit 1 }
'system-roots: the system roots are the ROOT store minus Disallowed and the roots disabled for server authentication'
exit 0
