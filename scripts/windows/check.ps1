<#
.SYNOPSIS
    Builds the engine and the checks once and runs the checks in parallel. The quick way to test a change.

.DESCRIPTION
    Any number of terminals can ask at the same time. Only one build runs; a build that started after a request also
    serves that request, so waiting requests share the next build instead of queueing one each. The programs are copied
    to <ScratchPath>\run\<build>\ before they start, so a running check or app never blocks the next build.

    The build is optimised but file by file (the debug layout with -O). A release build compiles each module as one piece:
    it uses one processor for most of the time, and starts over after every edit. What ships is still a release build
    (stage-engine.ps1).

.PARAMETER Filter
    Only checks whose names contain one of these texts, for example -Filter io.vasp,io.qe
.PARAMETER SelfTest
    Also run the engine's self-test, in parts, at the same time.
.PARAMETER BuildOnly
    Build, and print where the programs are.
.PARAMETER Jobs
    Processes for the checks (default 6; 0 picks half the processors).
.PARAMETER Times
    List the slowest checks.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File scripts\windows\check.ps1 -SelfTest
#>
[CmdletBinding()]
param(
    [string[]]$Filter = @(),
    [switch]$SelfTest,
    [switch]$BuildOnly,
    [switch]$Times,
    [int]$Jobs = 6,
    [string]$ScratchPath = '.build-fast'
)
$ErrorActionPreference = 'Stop'
$asked = [DateTime]::UtcNow
$RepoRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
if (-not [IO.Path]::IsPathRooted($ScratchPath)) { $ScratchPath = Join-Path $RepoRoot $ScratchPath }
$Filter = @($Filter | ForEach-Object { $_ -split ',' } | Where-Object { $_ })   # -File passes "a,b" as one text
. (Join-Path $PSScriptRoot 'vsdevenv.ps1')

$run = Join-Path $ScratchPath 'run'
$last = Join-Path $run 'last.json'
New-Item -ItemType Directory -Force $run | Out-Null

# --- One build at a time ------------------------------------------------------------------------
$name = 'Local\vibeview-build-' + ($ScratchPath.ToLowerInvariant() -replace '[^a-z0-9]', '-')
$mutex = New-Object System.Threading.Mutex($false, $name)
try { [void]$mutex.WaitOne() } catch [System.Threading.AbandonedMutexException] { }   # the holder was stopped: ours now
try {
    $build = $null
    if (Test-Path $last) { $build = Get-Content $last -Raw | ConvertFrom-Json }
    if ($build -and ([long]$build.started -ge $asked.Ticks) -and ($build.code -ne 0 -or (Test-Path (Join-Path $build.dir 'vibeview-engine.exe')))) {
        Write-Host '==> Using the build that just finished'
    } else {
        $t = [DateTime]::UtcNow
        $id = $t.ToString('yyyyMMdd-HHmmss')
        $dir = Join-Path $run $id
        $log = Join-Path $run "$id.log"
        Write-Host '==> Building the engine and the checks'
        Push-Location $RepoRoot
        $env:VIBEVIEW_SHIP = $null
        # Warnings on stderr are no reason to stop (Windows PowerShell turns them into error records).
        $ErrorActionPreference = 'Continue'
        & swift build -c debug -Xswiftc -O --scratch-path $ScratchPath *> $log
        $code = $LASTEXITCODE
        $ErrorActionPreference = 'Stop'
        Pop-Location
        if ($code -eq 0) {
            New-Item -ItemType Directory -Force $dir | Out-Null
            $bin = Join-Path $ScratchPath 'out\Products\Debug-windows-x86_64'
            if (-not (Test-Path $bin)) { $bin = Join-Path $ScratchPath 'debug' }
            Copy-Item (Join-Path $bin '*.exe') $dir
            # The checks look for their data next to the program: a link to the sources, so that new files count at once.
            $res = Get-ChildItem $bin -Directory -Filter '*_MolChecks.*' | Select-Object -First 1
            if ($res) {
                $to = Join-Path $dir $res.Name
                New-Item -ItemType Directory -Force $to | Out-Null
                Get-ChildItem $res.FullName -File | Copy-Item -Destination $to
                New-Item -ItemType Junction -Path (Join-Path $to 'TestData') -Target (Join-Path $RepoRoot 'Sources\MolChecks\TestData') | Out-Null
            }
        }
        $build = [pscustomobject]@{ started = $t.Ticks; code = $code; dir = $dir; log = $log; seconds = [int]([DateTime]::UtcNow - $t).TotalSeconds }
        $build | ConvertTo-Json | Set-Content $last -Encoding UTF8
        # Keep the last three builds (named by date; results-* are test output). The programs go first: one that is still
        # running can't be deleted, and then its folder stays whole until the next time. The link to the test data is
        # removed as a link, never its target.
        Get-ChildItem $run -Directory -Filter '2*' | Sort-Object Name -Descending | Select-Object -Skip 3 | ForEach-Object {
            try {
                Get-ChildItem $_.FullName -Filter '*.exe' | ForEach-Object { [IO.File]::Delete($_.FullName) }
                Get-ChildItem $_.FullName -Directory | ForEach-Object {
                    $link = Join-Path $_.FullName 'TestData'
                    if (Test-Path $link) { [IO.Directory]::Delete($link) }
                }
                Remove-Item $_.FullName -Recurse -Force -Confirm:$false -ErrorAction Stop
                Remove-Item "$($_.FullName).log" -Force -ErrorAction SilentlyContinue
            } catch { }
        }
    }
} finally { $mutex.ReleaseMutex(); $mutex.Dispose() }

if ($build.code -ne 0) {
    Write-Host "Build failed after $($build.seconds) s. Log: $($build.log)" -ForegroundColor Red
    Select-String -Path $build.log -Pattern 'error:' | Select-Object -ExpandProperty Line -Unique | Select-Object -First 25 | ForEach-Object { Write-Host $_ }
    exit 1
}
foreach ($exe in 'molscope-check.exe', 'vibeview-engine.exe') {
    if (-not (Test-Path (Join-Path $build.dir $exe))) { Write-Host "FAIL: $exe is missing from $($build.dir)" -ForegroundColor Red; exit 1 }
}
Write-Host "==> Built in $($build.seconds) s: $($build.dir)"
if ($BuildOnly) { exit 0 }

# --- Checks and self-test, side by side ---------------------------------------------------------
$out = Join-Path $run ('results-' + [guid]::NewGuid().ToString('N').Substring(0, 8))
New-Item -ItemType Directory -Force $out | Out-Null
$clock = [Diagnostics.Stopwatch]::StartNew()
$running = @()
function Start-Part([string]$title, [string]$exe, [string[]]$arguments) {
    # The self-test looks for stray files where it was started: give each part its own empty folder.
    $cwd = Join-Path $out $title; New-Item -ItemType Directory -Force $cwd | Out-Null
    $line = ($arguments | ForEach-Object { if ($_ -match '\s') { '"' + $_ + '"' } else { $_ } }) -join ' '
    $p = Start-Process $exe -ArgumentList $line -WorkingDirectory $cwd -NoNewWindow -PassThru -RedirectStandardOutput "$cwd.txt" -RedirectStandardError "$cwd.err.txt"
    [void]$p.Handle   # keeps the exit code readable
    [pscustomobject]@{ title = $title; process = $p; file = "$cwd.txt" }
}
$checkArgs = @($Filter) + @('--jobs', "$Jobs"); if ($Times) { $checkArgs += '--times' }
$running += Start-Part 'checks' (Join-Path $build.dir 'molscope-check.exe') $checkArgs
if ($SelfTest) {
    $data = Join-Path $RepoRoot 'Sources\MolChecks\TestData'
    foreach ($part in 'main', 'fuzz:1/4', 'fuzz:2/4', 'fuzz:3/4', 'fuzz:4/4') {
        $running += Start-Part ('selftest-' + ($part -replace '[:/]', '-')) (Join-Path $build.dir 'vibeview-engine.exe') @('--selftest', '--data', $data, '--part', $part)
    }
}
$failed = 0
foreach ($r in $running) {
    $r.process.WaitForExit()
    $text = @(Get-Content $r.file -Encoding UTF8)
    # No summary line means that it ended early, whatever the exit code says.
    $complete = "$($text | Select-Object -Last 1)" -match 'checks passed$|^selftest: \d+ passed'
    if (-not $complete) { Write-Host "FAIL $($r.title): ended without a result" -ForegroundColor Red }
    if ($r.process.ExitCode -ne 0 -or -not $complete) { $failed++ }
    $text | Where-Object { $_ -match '^FAIL' } | ForEach-Object { Write-Host $_ -ForegroundColor Red }
    if ($Times) { $text | Where-Object { $_ -match '^slowest|^\s+[\d.]+ s  ' } | ForEach-Object { Write-Host $_ } }
    Write-Host ("{0,-18} exit {1}  {2}" -f $r.title, $r.process.ExitCode, ($text | Select-Object -Last 1))
}
Write-Host ("==> {0:N0} s. Full output: {1}" -f $clock.Elapsed.TotalSeconds, $out)
Get-ChildItem $run -Directory -Filter 'results-*' | Where-Object { $_.LastWriteTime -lt (Get-Date).AddHours(-6) } | Remove-Item -Recurse -Force -Confirm:$false -ErrorAction SilentlyContinue
exit $(if ($failed) { 1 } else { 0 })
