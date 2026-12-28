<#
.SYNOPSIS
    Builds vibeview-explorer.dll, which gives File Explorer pictures and previews of molecule files.

.DESCRIPTION
    Compiles windows\shell-extension\src with the Visual Studio C++ tools into bin\<Arch>\vibeview-explorer.dll
    (electron-builder ships it as resources\explorer\, the installer registers it: explorer.nsh). The C++ runtime is linked
    in, and the script fails when the DLL would need any DLL that is not part of Windows.

    -Test also builds bin\<Arch>\explorer-test.exe and runs its checks on the sample files (for -Arch arm64 only on an ARM64 computer):
    pictures, previews, damaged files, several threads, leaks. Nothing is registered and no window is shown.

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File windows\shell-extension\build.ps1 -Test
.EXAMPLE
    windows\shell-extension\build.ps1 -Arch arm64        # needs the ARM64 C++ tools of Visual Studio
#>
[CmdletBinding()]
param(
    [ValidateSet('x64', 'arm64')]
    [string]$Arch = 'x64',
    [string]$Version = '',
    [switch]$Test
)

$ErrorActionPreference = 'Stop'
Set-StrictMode -Version 2.0
$Here = $PSScriptRoot
$Root = (Resolve-Path (Join-Path $Here '..\..')).Path
$Bin = Join-Path $Here "bin\$Arch"
$Obj = Join-Path $Here "obj\$Arch"

function Stop-WithError([string]$msg) { Write-Host "error: $msg" -ForegroundColor Red; exit 1 }

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
# The compiler that runs is this computer's own; the code it makes is for $Arch.
$machine = if ([Environment]::GetEnvironmentVariable('PROCESSOR_ARCHITECTURE', 'Machine') -eq 'ARM64') { 'arm64' } else { 'x64' }
$component = if ($Arch -eq 'arm64') { 'Microsoft.VisualStudio.Component.VC.Tools.ARM64' } else { 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64' }
$vs = $null
if (Test-Path $vswhere) { $vs = & $vswhere -latest -products * -requires $component -property installationPath | Select-Object -First 1 }
if (-not $vs) { Stop-WithError "Visual Studio (Build Tools) with the C++ tools for $Arch was not found ($component): run scripts\windows\install-prereqs.ps1 or add it in the Visual Studio Installer." }

if (-not $Version) { $Version = (Get-Content (Join-Path $Root 'windows\package.json') -Raw | ConvertFrom-Json).version }
$numbers = @(($Version -replace '^v', '' -replace '[^0-9.].*$', '').Split('.') | Where-Object { $_ }) + @('0', '0', '0', '0') | Select-Object -First 4

New-Item -ItemType Directory -Force $Bin, $Obj | Out-Null
Remove-Item (Join-Path $Bin 'vibeview-explorer.dll') -ErrorAction SilentlyContinue

# The tools run in their own cmd, with their own environment: the caller's (for Swift) stays as it is. When the caller's is
# already the right one, its tools are used, with nothing else on PATH: loading it twice can make PATH longer than cmd allows,
# and on GitHub's build servers Git's own "link" comes before the linker.
$tools = @(Get-Command cl.exe, rc.exe -ErrorAction SilentlyContinue | ForEach-Object { Split-Path $_.Source } | Select-Object -Unique)
$loaded = $env:VSCMD_ARG_TGT_ARCH -eq $Arch -and $machine -eq $Arch -and $env:INCLUDE -and $env:LIB -and (Get-Command cl.exe -ErrorAction SilentlyContinue) -and (Get-Command rc.exe -ErrorAction SilentlyContinue)
$dll = Join-Path $Bin 'vibeview-explorer.dll'
$common = '/nologo /c /MP /std:c++20 /permissive- /utf-8 /O2 /MT /EHsc /GS /sdl /guard:cf /W4 /WX /DUNICODE /D_UNICODE /DNDEBUG /D_WIN32_WINNT=0x0A00 /DNTDDI_VERSION=0x0A000006'
$cet = if ($Arch -eq 'x64') { '/CETCOMPAT' } else { '' }
$lines = @('@echo off', 'chcp 65001 > nul')
if ($loaded) {
    $lines += "set `"PATH=$($tools -join ';');$env:SystemRoot\System32`""
} else {
    $lines += "set `"PATH=%PATH%;$(Split-Path $vswhere)`""       # VsDevCmd runs vswhere by name
    $lines += "call `"$vs\Common7\Tools\VsDevCmd.bat`" -arch=$Arch -host_arch=$machine -no_logo || exit /b 1"
}
$lines += @(
    "cd /d `"$Obj`" || exit /b 1",
    "rc /nologo /DVV_VERSION=$($numbers -join ',') `"/DVV_VERSION_TEXT=\`"$($numbers[0..2] -join '.')\`"`" /fo version.res `"$Here\src\vibeview-explorer.rc`" || exit /b 1",
    "cl $common `"$Here\src\*.cpp`" || exit /b 1",
    ("link /nologo /DLL /OUT:`"$dll`" /IMPLIB:explorer.lib /DEF:`"$Here\src\vibeview-explorer.def`" /DYNAMICBASE /HIGHENTROPYVA /NXCOMPAT /GUARD:CF $cet /DEPENDENTLOADFLAG:0x800 " +
     '/OPT:REF /OPT:ICF /Brepro clock.obj extension.obj model.obj parsers.obj preview.obj render.obj scene.obj version.res kernel32.lib user32.lib gdi32.lib advapi32.lib ole32.lib uuid.lib || exit /b 1'),
    "dumpbin /nologo /dependents `"$dll`" > dependents.txt || exit /b 1"
)
if ($Test) {
    $lines += "cl /nologo /std:c++20 /permissive- /utf-8 /O2 /MT /EHsc /W4 /WX /DUNICODE /D_UNICODE /DNDEBUG /D_WIN32_WINNT=0x0A00 /DNTDDI_VERSION=0x0A000006 /Fohost.obj /Fe`"$Bin\explorer-test.exe`" `"$Here\test\explorer-test.cpp`" /link user32.lib gdi32.lib ole32.lib shlwapi.lib psapi.lib windowscodecs.lib uuid.lib || exit /b 1"
    # The readers and the renderer once more with the checks of the debug library: every index into a vector or a view is
    # tested, which the DLL itself does not do.
    $lines += "cl /nologo /std:c++20 /permissive- /utf-8 /Od /Ob1 /MTd /RTC1 /EHsc /W4 /WX /D_ITERATOR_DEBUG_LEVEL=2 /DNOMINMAX /Fo.\checked- /Fe`"$Bin\explorer-checked.exe`" `"$Here\test\checked.cpp`" || exit /b 1"
}
$cmdFile = Join-Path $Obj 'build.cmd'
[IO.File]::WriteAllText($cmdFile, ($lines -join "`r`n") + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
Write-Host "==> vibeview-explorer.dll $($numbers[0..2] -join '.') ($Arch)" -ForegroundColor Cyan
& $env:ComSpec /d /c "`"$cmdFile`""
if ($LASTEXITCODE -ne 0) { Stop-WithError "the build failed (exit $LASTEXITCODE)" }

$needs = @(Get-Content (Join-Path $Obj 'dependents.txt') | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '\.dll$' -and $_ -notmatch '^Dump of' })
$foreign = @($needs | Where-Object { $_ -notmatch '^(kernel32|user32|gdi32|advapi32|ole32)\.dll$' })
if ($needs.Count -eq 0 -or $foreign.Count -gt 0) { Stop-WithError "the DLL needs $($foreign -join ', '): it must run with Windows' own DLLs alone" }
Write-Host ('    {0} ({1:N0} KB; needs {2})' -f $dll, ((Get-Item $dll).Length / 1KB), ($needs -join ', '))

if ($Test) {
    $data = Join-Path $Root 'Sources\MolChecks\TestData'
    foreach ($run in @(@('explorer-checked.exe', $data), @('explorer-test.exe', $dll, 'all', $data, (Join-Path $Obj 'pictures')))) {
        & (Join-Path $Bin $run[0]) @($run[1..($run.Count - 1)])
        if ($LASTEXITCODE -ne 0) { Stop-WithError "$($run[0]) failed (exit $LASTEXITCODE)" }
    }
}
