# The standalone probes in test-windows-syscalls.sh beyond self, fault-guard,
# watchdog and socket-failure (already exercised by the Windows jobs).
$ErrorActionPreference = 'Stop'
. "$PSScriptRoot/invoke-program.ps1"
$refused = Invoke-TestProgram refuse.exe -Status 70
if (($refused.Out + $refused.Err) -notmatch 'unsupported Linux system call 999') {
    throw "the refusal did not name the system call: $($refused.Err)"
}
$expected = [ordered]@{
    jump = "armed`njumped 7`n"
    'fault-jump' = "armed`nback with 4`n"
    interrupt = "interrupted sleep -4`ninterrupted poll -4`ninterrupted socket poll -4`ninterrupted futex wait -4`ninterrupted wait4 -4`ncollected true`nplain sleep 0`n"
    'watchdog-loader' = "armed 0`nfound 400000 of 400000, asked true`n"
    inherit = "child has the handle: false`n"
}
foreach ($name in $expected.Keys) {
    $status = if ($name -eq 'inherit') { 42 } else { 0 }
    $seconds = if ($name -eq 'interrupt') { 25 } else { 60 }
    $actual = Invoke-TestProgram "$name.exe" -Status $status -Seconds $seconds
    if ($actual.Out -cne $expected[$name]) { throw "unexpected $name output: $($actual.Out) $($actual.Err)" }
}
