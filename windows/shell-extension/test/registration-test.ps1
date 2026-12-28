<#
.SYNOPSIS
    Installs, updates and uninstalls the Explorer extension for real, on a build server of GitHub only.

.DESCRIPTION
    Builds explorer-test.nsi (explorer.nsh in an installer of its own), runs it, asks Windows for a thumbnail the way
    Explorer does, installs again while the DLL is loaded, uninstalls, and compares the registry with how it was.
    It changes the registry of the user who runs it, so it refuses to start anywhere else.
#>
[CmdletBinding()]
param([ValidateSet('x64', 'arm64')][string]$Arch = 'x64')
$ErrorActionPreference = 'Stop'
if ($env:GITHUB_ACTIONS -ne 'true') { Write-Host 'This test installs and uninstalls: it runs on GitHub''s build servers only.'; exit 2 }

$here = $PSScriptRoot
$dll = (Resolve-Path (Join-Path $here "..\bin\$Arch\vibeview-explorer.dll")).Path
$makensis = Get-ChildItem "$env:LOCALAPPDATA\electron-builder\Cache" -Recurse -Filter makensis.exe | Where-Object { $_.DirectoryName -like '*\Bin' } | Select-Object -First 1
if (-not $makensis) { Write-Host 'error: makensis not found: build the installer first'; exit 1 }
$work = Join-Path $env:RUNNER_TEMP 'explorer-test'
New-Item -ItemType Directory -Force $work | Out-Null
$setup = Join-Path $work 'setup.exe'
$env:NSISDIR = $makensis.Directory.Parent.FullName
& $makensis.FullName -V2 -WX "-DDLL=$dll" "-DOUT=$setup" (Join-Path $here 'explorer-test.nsi')
if ($LASTEXITCODE -ne 0) { Write-Host 'error: makensis failed'; exit 1 }

$failed = 0
function Test-That([bool]$ok, [string]$what) { if ($ok) { Write-Host "  ok: $what" } else { Write-Host "  FAILED: $what"; $script:failed++ } }
$thumbnail = '{BC268142-F0C0-4376-9D93-9E3B9DBE701D}'; $preview = '{B07FA4F7-021B-4B7E-87A9-604525818DC0}'
$thumbKey = '{E357FCCD-A995-4576-B01F-234630154E96}'; $previewKey = '{8895b1c6-b41f-4c1c-a562-0d564250836f}'
$classes = 'Registry::HKEY_CURRENT_USER\Software\Classes'
$own = Join-Path $env:LOCALAPPDATA 'VibeView\Explorer\vibeview-explorer.dll'
function Get-Default([string]$key) { if (Test-Path -LiteralPath $key) { (Get-Item -LiteralPath $key).GetValue('') } }
function Get-State {
    $keys = @(Get-ChildItem -LiteralPath $classes -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -like '.*' } | ForEach-Object { $_; Get-ChildItem -LiteralPath $_.PSPath -Recurse -ErrorAction SilentlyContinue })
    ($keys | ForEach-Object { $k = $_; $k.Name; foreach ($n in $k.GetValueNames()) { "$($k.Name)|$n|$($k.GetValue($n))" } } | Sort-Object) -join "`n"
}

# Handlers and values of others, which must survive: a thumbnail handler for .cml, a bare value under .gro.
New-Item -Force "$classes\.cml\shellex\$thumbKey" -Value '{00000000-0000-0000-0000-0000000000AA}' | Out-Null
New-Item -Force "$classes\.gro" -Value 'somebody.gro' | Out-Null
$before = Get-State

Start-Process $setup '/S' -Wait
Test-That (Test-Path $own) 'the DLL is in its folder'
Test-That ((Get-Default "$classes\.xyz\shellex\$thumbKey") -eq $thumbnail) '.xyz has thumbnails'
Test-That ((Get-Default "$classes\.xyz\shellex\$previewKey") -eq $preview) '.xyz has a preview'
Test-That ((Get-Default "$classes\.cml\shellex\$thumbKey") -like '*AA}') 'the other handler of .cml stays'
Test-That ((Get-Default "$classes\.cml\shellex\$previewKey") -eq $preview) '.cml has a preview'
Test-That (-not (Test-Path -LiteralPath "$classes\.log\shellex")) '.log is left alone'

Add-Type -TypeDefinition @'
using System; using System.Runtime.InteropServices;
public static class Shell {
    [ComImport, Guid("bcc18b79-ba16-442f-80c4-8a59c30c463b"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IShellItemImageFactory { [PreserveSig] int GetImage(SIZE size, int flags, out IntPtr bitmap); }
    [StructLayout(LayoutKind.Sequential)] struct SIZE { public int cx, cy; }
    [DllImport("shell32.dll", CharSet = CharSet.Unicode, PreserveSig = false)]
    static extern void SHCreateItemFromParsingName(string path, IntPtr context, [MarshalAs(UnmanagedType.LPStruct)] Guid iid, [MarshalAs(UnmanagedType.Interface)] out IShellItemImageFactory item);
    [DllImport("gdi32.dll")] static extern bool DeleteObject(IntPtr o);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr LoadLibrary(string path);
    [DllImport("kernel32.dll")] public static extern bool FreeLibrary(IntPtr module);
    public static int Thumbnail(string path) {               // SIIGBF_THUMBNAILONLY
        IShellItemImageFactory item; IntPtr bitmap; SIZE size; size.cx = size.cy = 256;
        SHCreateItemFromParsingName(path, IntPtr.Zero, typeof(IShellItemImageFactory).GUID, out item);
        int hr = item.GetImage(size, 0x8, out bitmap);
        if (bitmap != IntPtr.Zero) DeleteObject(bitmap);
        return hr;
    }
}
'@
$sample = Join-Path $work 'water.xyz'
Set-Content $sample "3`nwater`nO 0 0 0`nH 0 0.76 0.59`nH 0 -0.76 0.59" -Encoding ascii
$hr = [Shell]::Thumbnail($sample)
Test-That ($hr -eq 0) ('Windows makes a thumbnail (0x{0:X8})' -f $hr)

# The switch in VibeView's settings.
New-Item -Force 'HKCU:\Software\VibeView' | Out-Null
New-ItemProperty 'HKCU:\Software\VibeView' -Name ExplorerPictures -Value 0 -PropertyType DWord -Force | Out-Null
$second = Join-Path $work 'water2.xyz'
Copy-Item $sample $second
Test-That ([Shell]::Thumbnail($second) -ne 0) 'switched off: no thumbnail'
Set-ItemProperty 'HKCU:\Software\VibeView' -Name ExplorerPictures -Value 1

$loaded = [Shell]::LoadLibrary($own)
Test-That ($loaded -ne [IntPtr]::Zero) 'the DLL loads'
Start-Process $setup '/S' -Wait
Test-That ((Get-Default "$classes\.xyz\shellex\$thumbKey") -eq $thumbnail) 'installed again while the DLL was in use'
Test-That (@(Get-ChildItem (Split-Path $own) -Filter '*.old').Count -ge 1) 'the DLL in use was put aside'
[void][Shell]::FreeLibrary($loaded)

Start-Process (Join-Path $env:TEMP 'vibeview-explorer-test\uninstall.exe') '/S' -Wait
for ($i = 0; $i -lt 40 -and (Test-Path -LiteralPath "$classes\CLSID\$thumbnail"); $i++) { Start-Sleep -Milliseconds 500 }   # it runs on as a copy of itself
Start-Sleep 5
Test-That ((Get-State) -eq $before) 'the file types are as they were'
Test-That (-not (Test-Path -LiteralPath "$classes\CLSID\$thumbnail") -and -not (Test-Path -LiteralPath "$classes\CLSID\$preview")) 'the classes are gone'
Test-That (-not (Test-Path $own)) 'the DLL is gone'
if ($failed) { Write-Host "$failed failed"; exit 1 }
Write-Host 'registration: all passed'
