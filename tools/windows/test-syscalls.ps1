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
# Directories made with 0700 (private-mkdir.ab): the owner, SYSTEM and the Administrators only, nothing from the directory above, and what is
# made inside inherits that list. Here the list is the system's own (Wine keeps little of one).
# From here on every check runs, and what failed is reported together.
$failures = @()
trap { if ($failures) { Write-Host ($failures -join "`n") }; break }
$private = New-Item -ItemType Directory -Path private-mkdir -Force
$made = Invoke-TestProgram private-mkdir.exe -Arguments $private.FullName
if ($made.Out -cne "private-mkdir: ok`n") { $failures += "private-mkdir: $($made.Out) $($made.Err)" }
function Get-List { param([string]$Name) (Get-Acl -LiteralPath (Join-Path $private.FullName $Name)).GetSecurityDescriptorSddlForm('Access') }
# The flags and the entries in a fixed order: they all allow, so the order the system gives them in has no meaning. The inherited flag on
# the list itself (AI) depends on how the system made the entry; the entries do not.
function Get-SortedList { param([string]$List) $start = $List.IndexOf('('); $List.Substring(0, $start).Replace('AI', '') + ((($List.Substring($start) -split '(?<=\))' | Where-Object { $_ }) | Sort-Object) -join '') }
$lists = [ordered]@{
    'mkdir' = 'D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FA;;;OW)'
    'mkdirat' = 'D:P(A;OICI;FA;;;SY)(A;OICI;FA;;;BA)(A;OICI;FA;;;OW)'
    'mkdir/inner' = 'D:AI(A;OICIID;FA;;;SY)(A;OICIID;FA;;;BA)(A;OICIID;FA;;;OW)'
    'mkdir/inner/file.txt' = 'D:AI(A;ID;FA;;;SY)(A;ID;FA;;;BA)(A;ID;FA;;;OW)'
}
foreach ($name in $lists.Keys) {
    $list = Get-List $name
    if ((Get-SortedList $list) -cne (Get-SortedList $lists[$name])) { $failures += "the access list of $name is $list" }
}
New-Item -ItemType Directory -Path (Join-Path $private.FullName plain) | Out-Null
foreach ($name in 'open', 'group') {
    if ((Get-List $name) -cne (Get-List plain)) { $failures += "$name has the list $(Get-List $name), a plain directory $(Get-List plain)" }
}
# A directory listed to its end keeps no handle, and the one above it can be renamed (list-rename.ab).
$listed = Invoke-TestProgram list-rename.exe
if ($listed.Out -cne "list-rename: ok`n") { $failures += "list-rename: $($listed.Out) $($listed.Err)" }
# Calls Windows has nothing for are answers the library goes on with (absent-calls.ab), and the example servers, which make one of them at their
# start, answer a request and go on serving.
$absent = Invoke-TestProgram absent-calls.exe
if ($absent.Out -cne "absent-calls: ok`n") { $failures += "absent-calls: $($absent.Out) $($absent.Err)" }
foreach ($server in @(@('context-http-server', 'hit', 'hit 1'), @('event-http-server', '', "event-driven Abla HTTP`n"), @('websocket-echo-server', 'echo', 'hey'))) {
    $name = $server[0]
    $process = Start-Process -FilePath (Resolve-Path "$name.exe").Path -PassThru -NoNewWindow -RedirectStandardError "$name.err"
    $null = $process.Handle
    $answer = $null
    for ($try = 0; $try -lt 50 -and -not $process.HasExited -and $null -eq $answer; $try++) {
        try {
            if ($name -like 'websocket*') {
                $limit = [Threading.CancellationTokenSource]::new(10000)
                $socket = [Net.WebSockets.ClientWebSocket]::new()
                $socket.ConnectAsync("ws://127.0.0.1:8080/$($server[1])", $limit.Token).GetAwaiter().GetResult() | Out-Null
                $socket.SendAsync([ArraySegment[byte]][Text.Encoding]::UTF8.GetBytes('hey'), 'Text', $true, $limit.Token).GetAwaiter().GetResult() | Out-Null
                $buffer = [byte[]]::new(64)
                $got = $socket.ReceiveAsync([ArraySegment[byte]]$buffer, $limit.Token).GetAwaiter().GetResult()
                $answer = [Text.Encoding]::UTF8.GetString($buffer, 0, $got.Count)
                $socket.Dispose()
            }
            else { $answer = (Invoke-WebRequest "http://127.0.0.1:8080/$($server[1])" -TimeoutSec 10).Content }
        }
        catch { $trouble = $_; Start-Sleep -Milliseconds 200 }
    }
    if ($process.HasExited) { $failures += "$name ended with $($process.ExitCode): $(Get-Content "$name.err")" }
    else { $process.Kill(); $process.WaitForExit() }
    if ($answer -cne $server[2]) { $failures += "$name answered '$answer': $trouble" }
}
# removeTree (remove-tree.ab) removes junctions and links themselves, and read-only files as git leaves them; what the links lead to stays.
$outside = New-Item -ItemType Directory -Path remove-tree-outside -Force
Set-Content -LiteralPath (Join-Path $outside.FullName kept.txt) -Value kept
$tree = New-Item -ItemType Directory -Path remove-tree/inner -Force
New-Item -ItemType Junction -Path remove-tree/inner/junction -Target $outside.FullName | Out-Null
New-Item -ItemType SymbolicLink -Path remove-tree/inner/link -Target $outside.FullName | Out-Null
New-Item -ItemType SymbolicLink -Path remove-tree/inner/file -Target (Join-Path $outside.FullName kept.txt) | Out-Null
Set-Content -LiteralPath remove-tree/inner/readonly.txt -Value text
Set-ItemProperty -LiteralPath remove-tree/inner/readonly.txt -Name IsReadOnly -Value $true
# copyTreeTo copies a tree without links, what is read-only included, and refuses one with a junction or a link, copying nothing through it.
New-Item -ItemType Directory -Path copy-tree/inner -Force | Out-Null
Set-Content -LiteralPath copy-tree/inner/readonly.txt -Value text
Set-ItemProperty -LiteralPath copy-tree/inner/readonly.txt -Name IsReadOnly -Value $true
$copied = Invoke-TestProgram remove-tree.exe -Arguments (Resolve-Path copy-tree).Path, (Join-Path (Get-Location).Path copy-tree-made)
if ($copied.Out -cne "copy-tree: 1`n" -or (Get-Content -LiteralPath copy-tree-made/inner/readonly.txt) -cne 'text') { $failures += "copy-tree: $($copied.Out) $($copied.Err)" }
foreach ($name in 'junction', 'link') {
    New-Item -ItemType Directory -Path "copy-$name" -Force | Out-Null
    $type = if ($name -eq 'link') { 'SymbolicLink' } else { 'Junction' }
    New-Item -ItemType $type -Path "copy-$name/$name" -Target $outside.FullName | Out-Null
    $copied = Invoke-TestProgram remove-tree.exe -Arguments (Resolve-Path "copy-$name").Path, (Join-Path (Get-Location).Path "copy-$name-made")
    if ($copied.Out -cne "copy-tree: -1`n" -or (Test-Path -LiteralPath "copy-$name-made/$name/kept.txt")) { $failures += "copy-tree $name`: $($copied.Out) $($copied.Err)" }
}
$removed = Invoke-TestProgram remove-tree.exe -Arguments (Resolve-Path remove-tree).Path
if ($removed.Out -cne "remove-tree: gone`n" -or (Test-Path -LiteralPath remove-tree)) { $failures += "remove-tree: $($removed.Out) $($removed.Err)" }
if ((Get-Content -LiteralPath (Join-Path $outside.FullName kept.txt)) -cne 'kept') { $failures += 'remove-tree removed what a link leads to' }
if ($failures) { throw ($failures -join "`n") }
