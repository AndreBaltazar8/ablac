# The windows-programs artifact is extracted in the working directory. Keep both
# streams separate, including the final newline, and check Windows' full status.
function Invoke-TestProgram {
    param([string]$Image, [string[]]$Arguments = @(), [int[]]$Status = @(0), [int]$Seconds = 60)
    $start = [Diagnostics.ProcessStartInfo]::new()
    $start.FileName = (Resolve-Path -LiteralPath $Image).Path
    $start.WorkingDirectory = $PWD.Path
    $start.UseShellExecute = $false
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = $start.StandardErrorEncoding = [Text.Encoding]::UTF8
    foreach ($argument in $Arguments) { $start.ArgumentList.Add($argument) }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $process = [Diagnostics.Process]::Start($start)
    try {
        $stdout = $process.StandardOutput.ReadToEndAsync()
        $stderr = $process.StandardError.ReadToEndAsync()
        if (!$process.WaitForExit($Seconds * 1000)) {
            $process.Kill($true)
            throw "$Image $Arguments timed out after $Seconds seconds"
        }
        if (![Threading.Tasks.Task]::WaitAll([Threading.Tasks.Task[]]@($stdout, $stderr), 5000)) {
            throw "$Image $Arguments output still open after exit"
        }
        $out = $stdout.Result.Replace("`r`n", "`n")
        $err = $stderr.Result.Replace("`r`n", "`n")
        Write-Host "$Image $Arguments exited $($process.ExitCode) in $($timer.ElapsedMilliseconds) ms"
        if ($Status -notcontains $process.ExitCode) { throw "expected $Status, got $($process.ExitCode): $out $err" }
        return @{ Out = $out; Err = $err }
    } finally {
        $process.Dispose()
    }
}
