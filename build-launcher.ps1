param(
    [string]$OutExe = ''
)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $MyInvocation.MyCommand.Path
$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path -LiteralPath $csc -PathType Leaf)) {
    throw "csc.exe not found at $csc"
}
[void][System.Management.Automation.PowerShell]
$smaDll = [psobject].Assembly.Location
if ([string]::IsNullOrWhiteSpace($smaDll) -or -not (Test-Path -LiteralPath $smaDll -PathType Leaf)) {
    throw 'Could not locate System.Management.Automation.dll'
}
$pkgPath = Join-Path $root 'package.json'
$appVer = '1.1.0'
if (Test-Path -LiteralPath $pkgPath -PathType Leaf) {
    try {
        $pkg = Get-Content -Raw -Encoding UTF8 -LiteralPath $pkgPath | ConvertFrom-Json
        if ($pkg -and $pkg.version) { $appVer = [string]$pkg.version }
    } catch {}
}
$src = Join-Path $root 'Launcher.cs'
$outExePath = if ([string]::IsNullOrWhiteSpace($OutExe)) {
    Join-Path $root 'CSGO2CS2.exe'
} elseif ([IO.Path]::IsPathRooted($OutExe)) {
    [IO.Path]::GetFullPath($OutExe)
} else {
    [IO.Path]::GetFullPath((Join-Path $root $OutExe))
}
$iconPath = Join-Path $root 'assets\csgo2cs2.ico'

foreach ($stale in (Get-ChildItem -Path ([IO.Path]::GetTempPath()) -Filter 'csgo2cs2_replaced_*.exe' -ErrorAction SilentlyContinue)) {
    try { Remove-Item -LiteralPath $stale.FullName -Force -ErrorAction SilentlyContinue } catch {}
}

if (Test-Path -LiteralPath $outExePath -PathType Leaf) {
    $isLocked = $false
    try {
        $fs = [IO.File]::Open($outExePath, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        $fs.Close()
        $fs.Dispose()
    } catch [IO.IOException] {
        $isLocked = $true
    } catch [System.UnauthorizedAccessException] {
        $isLocked = $true
    }
    if ($isLocked) {
        $outRoot = [IO.Path]::GetPathRoot($outExePath)
        $tmpRoot = [IO.Path]::GetPathRoot([IO.Path]::GetTempPath())
        if ([string]::Equals($outRoot, $tmpRoot, [StringComparison]::OrdinalIgnoreCase)) {
            $movedPath = Join-Path ([IO.Path]::GetTempPath()) ("csgo2cs2_replaced_" + [guid]::NewGuid().ToString('N').Substring(0, 8) + '.exe')
            [IO.File]::Move($outExePath, $movedPath)
        } else {
            throw "Target executable '$outExePath' is currently running/locked on a different volume ($outRoot != $tmpRoot). Please close CSGO2CS2.exe before rebuilding."
        }
    }
}

$args = @(
    '/nologo',
    '/target:winexe',
    '/platform:x64',
    '/optimize+',
    "/out:$outExePath",
    "/reference:$smaDll",
    '/reference:System.Windows.Forms.dll',
    '/reference:System.Drawing.dll'
)
if (Test-Path -LiteralPath $iconPath -PathType Leaf) {
    $args += "/win32icon:$iconPath"
}
$args += $src
& $csc @args
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $outExePath -PathType Leaf)) {
    throw "csc.exe failed with exit code $LASTEXITCODE"
}
try {
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace BuildIconRefresh {
    public static class ShellNotify {
        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        public static extern void SHChangeNotify(int wEventId, int uFlags, IntPtr dwItem1, IntPtr dwItem2);
        [DllImport("shell32.dll", CharSet = CharSet.Unicode)]
        public static extern void SHChangeNotify(int wEventId, int uFlags, string dwItem1, IntPtr dwItem2);
    }
}
'@ -ErrorAction SilentlyContinue
    [BuildIconRefresh.ShellNotify]::SHChangeNotify(0x00002000, 0x0005, $outExePath, [IntPtr]::Zero)
    [BuildIconRefresh.ShellNotify]::SHChangeNotify(0x00001000, 0x0005, (Split-Path -Parent $outExePath), [IntPtr]::Zero)
    [BuildIconRefresh.ShellNotify]::SHChangeNotify(0x08000000, 0x0000, [IntPtr]::Zero, [IntPtr]::Zero)
    $ie4u = Join-Path $env:WINDIR 'System32\ie4uinit.exe'
    if (Test-Path -LiteralPath $ie4u -PathType Leaf) {
        Start-Process -FilePath $ie4u -ArgumentList '-show' -WindowStyle Hidden -ErrorAction SilentlyContinue
    }
} catch {}
Write-Output "Built $outExePath (v$appVer)"
