$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/invoke-program.ps1"
$expected = @(
    'host windows true'
    'host absolute true false'
    'host child C:/x/y'
    'host normalized C:/a/c'
    'host parent C:/a'
    'host verbatim \\?\C:\a\b'
    ''
) -join "`n"
$actual = Invoke-TestProgram path-host.exe
if ($actual.Out -cne $expected) { throw "unexpected host paths: $($actual.Out)" }
