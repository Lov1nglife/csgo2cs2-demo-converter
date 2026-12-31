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
$src = Join-Path $root 'Launcher.cs'
$outExe = Join-Path $root 'CSGO2CS2.exe'
$args = @(
    '/nologo',
    '/target:winexe',
    '/platform:x64',
    '/optimize+',
    "/out:$outExe",
    "/reference:$smaDll",
    '/reference:System.Windows.Forms.dll',
    '/reference:System.Drawing.dll',
    $src
)
& $csc @args
if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $outExe -PathType Leaf)) {
    throw "csc.exe failed with exit code $LASTEXITCODE"
}
Write-Output "Built $outExe"
