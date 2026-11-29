# Speed and size of the Windows compiler on Abla's own C library against the /MT one, on one runner
# (docs/design/windows-crt-free-compiler.md, step 7; .github/workflows/windows-crt-switch.yml). Both toolchain zips are
# unpacked, and with only System32 on the PATH, alternating between the two compilers each round:
#   - cold hello: tests/cases/libc-imports/hello.ab built --no-cache with a fresh cache directory, then run;
#   - cold JSON: tests/cases/alias-stdlib-json/main.ab the same way (it parses JSON and exits 42);
#   - self-build: src/orc_windows_main.ab compiled to its COFF object (the step that ends in the SDK link, as
#     check-compiler-fixpoint.ps1 does), with the source tree as the sysroot.
# Each time is the median of its rounds. The candidate fails when a median is more than -Tolerance slower than the
# baseline's, or its ablac.exe or zip more than -SizeTolerance larger (0.3%: the +0.2% that the C library's own code
# adds in place of the UCRT pieces is accepted, see the design doc's first run). The table goes to the job summary and
# measure.json to -Directory.
param(
    [Parameter(Mandatory)][string]$Baseline,
    [Parameter(Mandatory)][string]$Candidate,
    [Parameter(Mandatory)][string]$Directory,
    [ValidateSet('x64', 'arm64')][string]$Architecture = 'x64',
    [ValidateRange(1, 50)][int]$Rounds = 5,
    [ValidateRange(1, 10)][int]$SelfRounds = 3,
    [double]$Tolerance = 0.05,
    [double]$SizeTolerance = 0.003,
    # Also two self-builds of each compiler with ABLA_GC_TRACE=1, not timed into the medians: one as it runs (how many
    # collections, how many built the collector's page directory rather than taking the lazy lookup, their time, and the
    # heap mapped at the last one) and one with ABLA_GC_LOOKUP=nomaps, which builds the directory at every collection (its
    # GC time and seconds: what the lazy lookup saves), as information rows under the table and in measure.json.
    [switch]$GcTrace,
    # Also one more self-build of each compiler, not timed, watched from outside: its peak commit and working set
    # (GetProcessMemoryInfo) and, every half second, a VirtualQueryEx walk of its address space. The walk with the most
    # private memory committed is kept: committed bytes by type (private, mapped, image), the private reservations
    # grouped by size, and the largest 25 of them, as information rows and in measure.json (memory).
    [switch]$MemoryProfile
)

$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $false
$root = (Resolve-Path (Join-Path $PSScriptRoot '../..')).Path
$work = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Directory)
New-Item -ItemType Directory -Path $work | Out-Null
$bundle = if ($Architecture -eq 'arm64') { 'aarch64' } else { 'x86_64' }
$target = if ($Architecture -eq 'arm64') { 'aarch64-windows' } else { 'x86_64-windows' }

function Unpack([string]$Label, [string]$Archive) {
    $path = (Resolve-Path -LiteralPath $Archive).Path
    $destination = Join-Path $work $Label
    New-Item -ItemType Directory -Path $destination | Out-Null
    & "$env:SystemRoot\System32\tar.exe" -xf $path -C $destination
    if ($LASTEXITCODE -ne 0) { throw "could not unpack $Archive" }
    $ablac = Join-Path $destination "abla-toolchain-$bundle-windows/bin/ablac.exe"
    if (!(Test-Path -LiteralPath $ablac -PathType Leaf)) { throw "$Archive holds no bin/ablac.exe" }
    [pscustomobject]@{
        Label = $Label; Ablac = $ablac; Zip = (Get-Item $path).Length; Exe = (Get-Item $ablac).Length
        Hello = [Collections.Generic.List[double]]::new(); Json = [Collections.Generic.List[double]]::new()
        Self = [Collections.Generic.List[double]]::new(); Gc = $null; GcDirectory = $null; Memory = $null
    }
}

# One timed build with a fresh cache directory; the status must be $Expected.
function Time-Build([object]$Compiler, [string]$Sample, [string[]]$Arguments, [int]$Expected, [string]$Sysroot) {
    $cache = Join-Path $work "cache-$($Compiler.Label)-$Sample"
    $log = Join-Path $work "$($Compiler.Label)-$Sample.log"
    $env:ABLA_CACHE_DIR = $cache
    if ($Sysroot) { $env:ABLA_SYSROOT = $Sysroot } else { Remove-Item Env:ABLA_SYSROOT -ErrorAction Ignore }
    $clock = [Diagnostics.Stopwatch]::StartNew()
    & $Compiler.Ablac @Arguments *> $log
    $clock.Stop()
    $status = $LASTEXITCODE
    Remove-Item -Recurse -Force -LiteralPath $cache -ErrorAction Ignore
    if ($status -ne $Expected) {
        Get-Content $log -Tail 30 | Out-Host
        throw "$($Compiler.Label) $Sample exited $status, not $Expected"
    }
    $clock.Elapsed.TotalSeconds
}

# The -MemoryProfile watcher: Win32's VirtualQueryEx and K32GetProcessMemoryInfo on the running compiler's handle.
if ($MemoryProfile) {
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;

public static class AblaMemoryProfile
{
    [StructLayout(LayoutKind.Sequential)]
    private struct MemoryInfo
    {
        public IntPtr BaseAddress, AllocationBase;
        public uint AllocationProtect;
        public ushort PartitionId;
        public IntPtr RegionSize;
        public uint State, Protect, Type;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct Counters
    {
        public uint Size, PageFaultCount;
        public UIntPtr PeakWorkingSetSize, WorkingSetSize, QuotaPeakPagedPoolUsage, QuotaPagedPoolUsage;
        public UIntPtr QuotaPeakNonPagedPoolUsage, QuotaNonPagedPoolUsage, PagefileUsage, PeakPagefileUsage;
    }

    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern IntPtr VirtualQueryEx(IntPtr process, IntPtr address, out MemoryInfo info, IntPtr length);
    [DllImport("kernel32.dll", SetLastError = true)]
    private static extern bool K32GetProcessMemoryInfo(IntPtr process, out Counters counters, uint size);

    private const uint Commit = 0x1000, Free = 0x10000, Image = 0x1000000, Mapped = 0x40000, Private = 0x20000;

    public class Reservation
    {
        public string Base;
        public long Reserved, Committed;
        public int Regions;
        public string Protect;
    }

    public class Snapshot
    {
        public double Seconds;
        public long Private, Mapped, Image;
        public int Reservations;
        public SortedDictionary<string, long[]> PrivateBySize = new SortedDictionary<string, long[]>();
        public List<Reservation> Largest = new List<Reservation>();
    }

    public class Profile
    {
        public long PeakCommit, PeakWorkingSet;
        public int Exit, Samples;
        public Snapshot Busiest;
    }

    // The private reservations by reserved size, so the heap's chunks, the stacks and the large blocks show apart.
    private static string SizeClass(long reserved)
    {
        long[] limits = { 64L << 10, 1L << 20, 4L << 20, 16L << 20, 64L << 20, 256L << 20 };
        string[] names = { "a <= 64 KiB", "b <= 1 MiB", "c <= 4 MiB", "d <= 16 MiB", "e <= 64 MiB", "f <= 256 MiB" };
        for (int i = 0; i < limits.Length; i++) if (reserved <= limits[i]) return names[i];
        return "g > 256 MiB";
    }

    private static Snapshot Walk(IntPtr process)
    {
        var snapshot = new Snapshot();
        var reservations = new Dictionary<long, Reservation>();
        var types = new Dictionary<long, uint>();
        long address = 0;
        var length = new IntPtr(Marshal.SizeOf<MemoryInfo>());
        MemoryInfo info;
        while (VirtualQueryEx(process, new IntPtr(address), out info, length) != IntPtr.Zero)
        {
            long start = info.BaseAddress.ToInt64(), size = info.RegionSize.ToInt64();
            if (info.State != Free)
            {
                long owner = info.AllocationBase.ToInt64();
                Reservation reservation;
                if (!reservations.TryGetValue(owner, out reservation))
                {
                    reservation = new Reservation { Base = "0x" + owner.ToString("x") };
                    reservations[owner] = reservation;
                    types[owner] = info.Type;
                }
                reservation.Reserved += size;
                reservation.Regions++;
                if (info.State == Commit)
                {
                    reservation.Committed += size;
                    if (reservation.Protect == null) reservation.Protect = "0x" + info.Protect.ToString("x");
                    if (info.Type == Private) snapshot.Private += size;
                    else if (info.Type == Mapped) snapshot.Mapped += size;
                    else if (info.Type == Image) snapshot.Image += size;
                }
            }
            if (size <= 0 || start + size <= address) break;
            address = start + size;
        }
        var owned = reservations.Where(pair => types[pair.Key] == Private).Select(pair => pair.Value).ToList();
        snapshot.Reservations = owned.Count;
        foreach (var reservation in owned)
        {
            long[] row;
            string key = SizeClass(reservation.Reserved);
            if (!snapshot.PrivateBySize.TryGetValue(key, out row)) snapshot.PrivateBySize[key] = row = new long[3];
            row[0]++;
            row[1] += reservation.Reserved;
            row[2] += reservation.Committed;
        }
        snapshot.Largest = owned.OrderByDescending(reservation => reservation.Committed).Take(25).ToList();
        return snapshot;
    }

    // Walks the process every intervalMs until it exits; the walk with the most private memory committed is kept.
    public static Profile Watch(Process process, int intervalMs)
    {
        IntPtr handle = process.Handle;
        var clock = Stopwatch.StartNew();
        var profile = new Profile();
        while (!process.WaitForExit(intervalMs))
        {
            Snapshot snapshot = Walk(handle);
            profile.Samples++;
            if (profile.Busiest == null || snapshot.Private > profile.Busiest.Private)
            {
                snapshot.Seconds = clock.Elapsed.TotalSeconds;
                profile.Busiest = snapshot;
            }
        }
        process.WaitForExit();
        Counters counters;
        if (K32GetProcessMemoryInfo(handle, out counters, (uint)Marshal.SizeOf<Counters>()))
        {
            profile.PeakCommit = (long)counters.PeakPagefileUsage.ToUInt64();
            profile.PeakWorkingSet = (long)counters.PeakWorkingSetSize.ToUInt64();
        }
        profile.Exit = process.ExitCode;
        return profile;
    }
}
'@
}

# The -MemoryProfile self-build: as Time-Build's, watched by AblaMemoryProfile, with its output in a log of its own.
function Profile-Build([object]$Compiler, [string[]]$Arguments, [string]$Sysroot) {
    $cache = Join-Path $work "cache-$($Compiler.Label)-memory"
    $log = Join-Path $work "$($Compiler.Label)-memory"
    $env:ABLA_CACHE_DIR = $cache
    $env:ABLA_SYSROOT = $Sysroot
    $process = Start-Process -FilePath $Compiler.Ablac -ArgumentList $Arguments -NoNewWindow -PassThru `
        -RedirectStandardOutput "$log.out" -RedirectStandardError "$log.log"
    $profile = [AblaMemoryProfile]::Watch($process, 500)
    Remove-Item -Recurse -Force -LiteralPath $cache -ErrorAction Ignore
    # Status 1, as the timed self-builds: the link stops after the object.
    if ($profile.Exit -ne 1) { throw "$($Compiler.Label) memory self-build exited $($profile.Exit), not 1" }
    $busiest = $profile.Busiest
    $bySize = [ordered]@{}
    if ($busiest) {
        foreach ($entry in $busiest.PrivateBySize.GetEnumerator()) {
            $bySize[$entry.Key] = [ordered]@{ count = $entry.Value[0]; reserved = $entry.Value[1]; committed = $entry.Value[2] }
        }
    }
    [ordered]@{
        peakCommit = $profile.PeakCommit; peakWorkingSet = $profile.PeakWorkingSet; samples = $profile.Samples
        busiest = if ($busiest) {
            [ordered]@{
                seconds = $busiest.Seconds; private = $busiest.Private; mapped = $busiest.Mapped; image = $busiest.Image
                reservations = $busiest.Reservations
                privateBySize = $bySize
                largest = @($busiest.Largest | ForEach-Object {
                    [ordered]@{ base = $_.Base; reserved = $_.Reserved; committed = $_.Committed; regions = $_.Regions; protect = $_.Protect } })
            }
        } else { $null }
    }
}

function Check-Run([string]$Program, [int]$Expected, [string]$Output) {
    $said = (& $Program | Out-String).Trim()
    if ($LASTEXITCODE -ne $Expected -or ($Output -and $said -cne $Output)) {
        throw "$Program exited $LASTEXITCODE with '$said'"
    }
}

function Median([Collections.Generic.List[double]]$Values) {
    $sorted = @($Values | Sort-Object)
    $middle = [math]::Floor($sorted.Count / 2)
    if ($sorted.Count % 2) { return $sorted[$middle] }
    ($sorted[$middle - 1] + $sorted[$middle]) / 2
}

$compilers = @((Unpack 'baseline' $Baseline), (Unpack 'candidate' $Candidate))
$savedPath = $env:PATH
$env:PATH = "$env:SystemRoot\System32"
$env:ABLA_DEBUG = '0'
Push-Location $root
try {
    foreach ($compiler in $compilers) { & $compiler.Ablac --version | Out-Host }
    for ($round = 1; $round -le $Rounds; $round++) {
        # Alternate which compiler goes first, so neither always finds the other's file cache warm.
        $order = if ($round % 2) { $compilers } else { @($compilers[1], $compilers[0]) }
        foreach ($compiler in $order) {
            $hello = Join-Path $work "$($compiler.Label)-hello.exe"
            $compiler.Hello.Add((Time-Build $compiler "hello-$round" @('build', 'tests/cases/libc-imports/hello.ab', '--no-cache', '-o', $hello) 0 ''))
            Check-Run $hello 0 'hello'
            $json = Join-Path $work "$($compiler.Label)-json.exe"
            $compiler.Json.Add((Time-Build $compiler "json-$round" @('build', 'tests/cases/alias-stdlib-json/main.ab', '--no-cache', '-o', $json) 0 ''))
            Check-Run $json 42 'alias ok'
        }
    }
    for ($round = 1; $round -le $SelfRounds; $round++) {
        $order = if ($round % 2) { $compilers } else { @($compilers[1], $compilers[0]) }
        foreach ($compiler in $order) {
            $self = Join-Path $work "$($compiler.Label)-self/ablac.exe"
            New-Item -ItemType Directory -Force -Path (Split-Path $self) | Out-Null
            # Status 1: the program link stops without the compiler's CRT and LLVM, after the object (as in the fixpoint check).
            $seconds = Time-Build $compiler "self-$round" @('build', 'src/orc_windows_main.ab', '--target', $target, '--no-cache', '-o', $self) 1 $root
            if (!(Test-Path -LiteralPath "$self.o" -PathType Leaf)) { throw "$($compiler.Label) self-build wrote no object" }
            Remove-Item -Recurse -Force -LiteralPath (Split-Path $self)
            $compiler.Self.Add($seconds)
        }
    }
    if ($GcTrace) {
        foreach ($compiler in $compilers) {
            foreach ($lookup in @('', 'nomaps')) {
                $sample = if ($lookup) { "self-gc-$lookup" } else { 'self-gc' }
                $self = Join-Path $work "$($compiler.Label)-self/ablac.exe"
                New-Item -ItemType Directory -Force -Path (Split-Path $self) | Out-Null
                $env:ABLA_GC_TRACE = '1'
                if ($lookup) { $env:ABLA_GC_LOOKUP = $lookup }
                try {
                    $seconds = Time-Build $compiler $sample @('build', 'src/orc_windows_main.ab', '--target', $target, '--no-cache', '-o', $self) 1 $root
                } finally {
                    Remove-Item Env:ABLA_GC_TRACE -ErrorAction Ignore
                    Remove-Item Env:ABLA_GC_LOOKUP -ErrorAction Ignore
                }
                Remove-Item -Recurse -Force -LiteralPath (Split-Path $self)
                # Every collection traces "gc: directory reason <n>" (0: the lazy lookup; 8: a parallel mark, an adaptive collection of
                # a large heap, which always builds the directory) and "gc: live ... <ms> ms, mapped <bytes> ...".
                # The log is read whole with any NUL dropped (a trace from before the runtime's lengths were fixed wrote one).
                $trace = Join-Path $work "$($compiler.Label)-$sample.log"
                $lines = ([IO.File]::ReadAllText($trace, [Text.Encoding]::UTF8) -replace "`0", '') -split "`r?`n"
                $lazy = @($lines | Where-Object { $_ -match '^gc: directory reason 0$' }).Count
                $lives = @($lines | ForEach-Object { if ($_ -match '^gc: live .* (\d+) ms, mapped (\d+)') { $Matches.Clone() } })
                $gc = [ordered]@{
                    seconds = $seconds; collections = $lives.Count; directory = $lives.Count - $lazy
                    milliseconds = [long](($lives | ForEach-Object { [long]$_[1] } | Measure-Object -Sum).Sum)
                    mapped = if ($lives.Count) { [long]$lives[-1][2] } else { [long]0 }
                }
                if ($lookup) { $compiler.GcDirectory = $gc } else { $compiler.Gc = $gc }
            }
        }
    }
    if ($MemoryProfile) {
        foreach ($compiler in $compilers) {
            $self = Join-Path $work "$($compiler.Label)-self/ablac.exe"
            New-Item -ItemType Directory -Force -Path (Split-Path $self) | Out-Null
            # Information only: a watcher that fails says why in measure.json, and the verdict stands on the timings.
            try {
                $compiler.Memory = Profile-Build $compiler @('build', 'src/orc_windows_main.ab', '--target', $target, '--no-cache', '-o', $self) $root
            } catch {
                $compiler.Memory = [ordered]@{ error = "$_" }
                Write-Warning "$($compiler.Label) memory profile: $_"
            }
            Remove-Item -Recurse -Force -LiteralPath (Split-Path $self)
        }
    }
} finally {
    Pop-Location
    $env:PATH = $savedPath
}

$base = $compilers[0]
$cand = $compilers[1]
$rows = @(
    @{ Name = 'cold hello (s)'; Base = (Median $base.Hello); Cand = (Median $cand.Hello); Time = $true },
    @{ Name = 'cold JSON (s)'; Base = (Median $base.Json); Cand = (Median $cand.Json); Time = $true },
    @{ Name = 'self-build object (s)'; Base = (Median $base.Self); Cand = (Median $cand.Self); Time = $true },
    @{ Name = 'ablac.exe (bytes)'; Base = $base.Exe; Cand = $cand.Exe; Time = $false },
    @{ Name = 'toolchain zip (bytes)'; Base = $base.Zip; Cand = $cand.Zip; Time = $false }
)
$failures = @()
$table = @("| $Architecture | /MT | Abla C library | change | verdict |", '|---|---:|---:|---:|---|')
foreach ($row in $rows) {
    $limit = $row.Base * (1 + $(if ($row.Time) { $Tolerance } else { $SizeTolerance }))
    $ok = $row.Cand -le $limit
    if (!$ok) { $failures += $row.Name }
    $change = if ($row.Base) { '{0:+0.0;-0.0;0.0}%' -f (100 * ($row.Cand - $row.Base) / $row.Base) } else { 'n/a' }
    $format = if ($row.Time) { '{0:0.000}' } else { '{0:N0}' }
    $table += "| $($row.Name) | $($format -f $row.Base) | $($format -f $row.Cand) | $change | $(if ($ok) { 'ok' } else { 'WORSE' }) |"
}
if ($GcTrace) {
    foreach ($row in @(@('GC collections (traced self-build)', 'collections'), @('GC page-directory builds', 'directory'),
            @('GC time (ms)', 'milliseconds'), @('heap mapped at the last GC (bytes)', 'mapped'),
            @('GC page-directory builds, ABLA_GC_LOOKUP=nomaps', 'directory', 'GcDirectory'),
            @('GC time, ABLA_GC_LOOKUP=nomaps (ms)', 'milliseconds', 'GcDirectory'),
            @('self-build, ABLA_GC_LOOKUP=nomaps (s)', 'seconds', 'GcDirectory'))) {
        $field = if ($row.Count -gt 2) { $row[2] } else { 'Gc' }
        $b = $base.$field[$row[1]]
        $c = $cand.$field[$row[1]]
        $change = if ($b) { '{0:+0.0;-0.0;0.0}%' -f (100 * ($c - $b) / $b) } else { 'n/a' }
        $format = if ($row[1] -eq 'seconds') { '{0:N1}' } else { '{0:N0}' }
        $table += "| $($row[0]) | $($format -f $b) | $($format -f $c) | $change | info |"
    }
}
if ($MemoryProfile) {
    foreach ($row in @(@('peak commit, memory self-build (bytes)', 'peakCommit', ''), @('peak working set (bytes)', 'peakWorkingSet', ''),
            @('private committed, busiest walk (bytes)', 'private', 'busiest'), @('private reservations, busiest walk', 'reservations', 'busiest'))) {
        $b = $base.Memory; $c = $cand.Memory
        if ($row[2]) { $b = $b.($row[2]); $c = $c.($row[2]) }
        $b = if ($b) { $b[$row[1]] } else { $null }
        $c = if ($c) { $c[$row[1]] } else { $null }
        $change = if ($b -and $c) { '{0:+0.0;-0.0;0.0}%' -f (100 * ($c - $b) / $b) } else { 'n/a' }
        $table += "| $($row[0]) | $('{0:N0}' -f $b) | $('{0:N0}' -f $c) | $change | info |"
    }
}
$table | Out-Host
if ($env:GITHUB_STEP_SUMMARY) { ($table + '') | Add-Content -LiteralPath $env:GITHUB_STEP_SUMMARY }
[ordered]@{
    architecture = $Architecture; rounds = $Rounds; selfRounds = $SelfRounds; tolerance = $Tolerance; sizeTolerance = $SizeTolerance
    baseline = [ordered]@{ hello = $base.Hello; json = $base.Json; self = $base.Self; exe = $base.Exe; zip = $base.Zip; gc = $base.Gc; gcDirectory = $base.GcDirectory; memory = $base.Memory }
    candidate = [ordered]@{ hello = $cand.Hello; json = $cand.Json; self = $cand.Self; exe = $cand.Exe; zip = $cand.Zip; gc = $cand.Gc; gcDirectory = $cand.GcDirectory; memory = $cand.Memory }
} | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath (Join-Path $work 'measure.json')
if ($failures.Count) { throw "The Abla C library compiler is worse than /MT in: $($failures -join ', ')" }
Write-Host "Abla C library compiler ($Architecture): no worse than /MT in speed (tolerance $Tolerance) or size (tolerance $SizeTolerance)"
# A GitHub pwsh step exits with the status of the last native command the script ran (the measured programs and
# builds may end non-zero by design): every check above passed, so say so.
exit 0
