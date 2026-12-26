# The scan/print fixtures have significant tabs and trailing spaces.
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/invoke-program.ps1"
$cases = Join-Path $PWD 'tests/cases/windows/libc'
$inputText = [IO.File]::ReadAllText("$cases/scan-cases.txt").Replace("`r`n", "`n")
[IO.File]::WriteAllText((Join-Path $PWD 'scan-cases.txt'), $inputText)
foreach ($name in 'scan', 'print') {
    $expected = [IO.File]::ReadAllText("$cases/$name-expected.txt").Replace("`r`n", "`n")
    $actual = Invoke-TestProgram "$name.exe"
    if ($actual.Out -cne $expected) { throw "$name differs from $name-expected.txt: $($actual.Out)" }
}
