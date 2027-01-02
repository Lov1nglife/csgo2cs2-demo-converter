param(
    [ValidateSet('status', 'install', 'update-plugins', 'enable', 'disable', 'launch', 'smoke-test', 'build-director', 'record-demo', 'record-batch')]
    [string]$Action = 'status',
    [string]$Cs2Root = '',
    [string]$DtrPath = '',
    [string]$DirectorPath = '',
    [string]$OutputDemo = '',
    [string]$BatchSpecPath = '',
    [int]$Round = 21,
    [string]$Map = 'de_dust2',
    [switch]$NoGroundProbe,
    [switch]$UseLatest,
    [double]$RecordTimescale = 4.0,
    [double]$ProbeTimescale = 8.0,
    [switch]$NoFastTimescale
)

$ErrorActionPreference = 'Stop'

function Resolve-Cs2InstallRoot([string]$RequestedRoot) {
    $candidates = New-Object System.Collections.Generic.List[string]
    if (-not [string]::IsNullOrWhiteSpace($RequestedRoot)) { [void]$candidates.Add($RequestedRoot.Trim()) }
    if (-not [string]::IsNullOrWhiteSpace($env:CS2_ROOT)) { [void]$candidates.Add($env:CS2_ROOT.Trim()) }

    $steamPaths = New-Object System.Collections.Generic.List[string]
    foreach ($regPath in @('HKCU:\Software\Valve\Steam', 'HKLM:\SOFTWARE\WOW6432Node\Valve\Steam', 'HKLM:\SOFTWARE\Valve\Steam')) {
        try {
            $props = Get-ItemProperty -LiteralPath $regPath -ErrorAction SilentlyContinue
            if ($null -ne $props) {
                $sp = if ($props.PSObject.Properties['SteamPath']) { [string]$props.SteamPath } elseif ($props.PSObject.Properties['InstallPath']) { [string]$props.InstallPath } else { '' }
                if (-not [string]::IsNullOrWhiteSpace($sp)) { [void]$steamPaths.Add($sp.Replace('/', '\')) }
            }
        } catch {}
    }
    foreach ($sp in $steamPaths) {
        [void]$candidates.Add((Join-Path $sp 'steamapps\common\Counter-Strike Global Offensive'))
        $vdf = Join-Path $sp 'steamapps\libraryfolders.vdf'
        if (Test-Path -LiteralPath $vdf -PathType Leaf) {
            try {
                $txt = [IO.File]::ReadAllText($vdf, [Text.Encoding]::UTF8)
                foreach ($m in [regex]::Matches($txt, '"path"\s+"([^"]+)"')) {
                    $lib = $m.Groups[1].Value.Replace('\\', '\')
                    [void]$candidates.Add((Join-Path $lib 'steamapps\common\Counter-Strike Global Offensive'))
                }
            } catch {}
        }
    }
    foreach ($drv in @('C:', 'D:', 'E:', 'F:', 'G:', 'H:')) {
        [void]$candidates.Add("$drv\Program Files (x86)\Steam\steamapps\common\Counter-Strike Global Offensive")
        [void]$candidates.Add("$drv\Program Files\Steam\steamapps\common\Counter-Strike Global Offensive")
        [void]$candidates.Add("$drv\Steam\steamapps\common\Counter-Strike Global Offensive")
        [void]$candidates.Add("$drv\SteamLibrary\steamapps\common\Counter-Strike Global Offensive")
        [void]$candidates.Add("$drv\Apps\Steam\steamapps\common\Counter-Strike Global Offensive")
    }
    foreach ($c in $candidates) {
        if (-not [string]::IsNullOrWhiteSpace($c) -and (Test-Path -LiteralPath (Join-Path $c 'game\bin\win64\cs2.exe') -PathType Leaf)) {
            return $c
        }
    }
    if (-not [string]::IsNullOrWhiteSpace($RequestedRoot)) { return $RequestedRoot.Trim() }
    return (Join-Path ${env:ProgramFiles(x86)} 'Steam\steamapps\common\Counter-Strike Global Offensive')
}

$Cs2Root = Resolve-Cs2InstallRoot $Cs2Root
$script:RepoRoot = Split-Path -Parent $PSScriptRoot
$script:CacheRoot = Join-Path $script:RepoRoot 'tools\cs2-replay-cache'
$script:DownloadDir = Join-Path $script:CacheRoot 'downloads'
$script:ReplaysDir = Join-Path $script:CacheRoot 'replays'
$script:DemosDir = Join-Path $script:CacheRoot 'demos'
$script:DotnetSdkDir = Join-Path $script:CacheRoot 'dotnet-sdk'
$script:DirectorProjPath = Join-Path $script:RepoRoot 'tools\cs2-director-plugin\CsgoHighlightDirector.csproj'
$script:BackupGameInfoPath = Join-Path $script:CacheRoot 'gameinfo.gi.orig'
$script:Cs2ExePath = Join-Path $Cs2Root 'game\bin\win64\cs2.exe'
$script:Cs2GameDir = Join-Path $Cs2Root 'game\csgo'
$script:GameInfoPath = Join-Path $script:Cs2GameDir 'gameinfo.gi'
$script:AddonsDir = Join-Path $script:Cs2GameDir 'addons'
$script:SmokeCfgName = 'cs2_cross_replay.cfg'
$script:MetamodLine = "`t`t`tGame`tcsgo/addons/metamod"

$script:Packages = @(
    @{
        Name = 'Metamod:Source 2.0'
        File = 'mmsource-2.0.0-git1494-windows.zip'
        Url  = 'https://mms.alliedmods.net/mmsdrop/2.0/mmsource-2.0.0-git1494-windows.zip'
    },
    @{
        Name = 'CounterStrikeSharp (with-runtime)'
        File = 'counterstrikesharp-with-runtime-windows-1.0.381.zip'
        Url  = 'https://github.com/roflmuffin/CounterStrikeSharp/releases/download/v1.0.381/counterstrikesharp-with-runtime-windows-1.0.381.zip'
    },
    @{
        Name = 'DemoTracer CSS Playback'
        File = 'demotracer-css-v1.7.3.zip'
        Url  = 'https://github.com/unicbm/demotracer/releases/download/v1.7.3/demotracer-css-v1.7.3.zip'
    }
)

function Assert-Cs2NotRunning {
    $running = @(Get-Process -Name 'cs2' -ErrorAction SilentlyContinue)
    if ($running.Count -gt 0) {
        throw "cs2.exe is currently running (PID $($running[0].Id)). Close CS2 before changing plugins or gameinfo.gi."
    }
}

function Test-GameInfoMetamodEnabled {
    if (-not (Test-Path -LiteralPath $script:GameInfoPath -PathType Leaf)) {
        throw "Missing gameinfo.gi at $($script:GameInfoPath)"
    }
    $text = [IO.File]::ReadAllText($script:GameInfoPath)
    return ($text -match '(?im)^\s*Game\s+csgo/addons/metamod\s*$')
}

function Get-FileSha256([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return '' }
    return (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
}

function Ensure-CleanGameInfoBackup {
    if (-not (Test-Path -LiteralPath $script:GameInfoPath -PathType Leaf)) {
        throw "Missing gameinfo.gi at $($script:GameInfoPath)"
    }
    New-Item -ItemType Directory -Force -Path $script:CacheRoot | Out-Null
    $isEnabled = Test-GameInfoMetamodEnabled
    if ((Test-Path -LiteralPath $script:BackupGameInfoPath -PathType Leaf) -or $isEnabled) {
        return
    }
    Copy-Item -LiteralPath $script:GameInfoPath -Destination $script:BackupGameInfoPath -Force
}

function Enable-MetamodGameInfo {
    Ensure-CleanGameInfoBackup
    $bytes = [IO.File]::ReadAllBytes($script:GameInfoPath)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $enc = New-Object System.Text.UTF8Encoding($hasBom)
    $text = [IO.File]::ReadAllText($script:GameInfoPath, $enc)
    if ($text -match '(?im)^\s*Game\s+csgo/addons/metamod\s*$') {
        Write-Output 'gameinfo.gi: Metamod SearchPath already enabled.'
        return
    }
    $newline = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
    $rx = [regex]'(?im)^([ \t]*Game_LowViolence[ \t]+csgo_lv[^\r\n]*)(\r?\n)'
    if (-not $rx.IsMatch($text)) {
        throw 'Could not locate "Game_LowViolence csgo_lv" anchor inside gameinfo.gi.'
    }
    $updated = $rx.Replace($text, ('$1$2' + $script:MetamodLine + $newline), 1)
    [IO.File]::WriteAllText($script:GameInfoPath, $updated, $enc)
    if (-not (Test-GameInfoMetamodEnabled)) {
        throw 'Failed to enable Metamod SearchPath in gameinfo.gi.'
    }
    Write-Output 'gameinfo.gi: Metamod SearchPath ENABLED.'
}

function Disable-MetamodGameInfo {
    if (-not (Test-Path -LiteralPath $script:GameInfoPath -PathType Leaf)) { return }
    $bytes = [IO.File]::ReadAllBytes($script:GameInfoPath)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $enc = New-Object System.Text.UTF8Encoding($hasBom)
    $text = [IO.File]::ReadAllText($script:GameInfoPath, $enc)
    $updated = [regex]::Replace($text, '(?im)^[ \t]*Game[ \t]+csgo/addons/metamod[ \t]*\r?\n', '')
    if ($updated -ne $text) {
        [IO.File]::WriteAllText($script:GameInfoPath, $updated, $enc)
    }
    if (Test-GameInfoMetamodEnabled) {
        throw 'Failed to remove Metamod SearchPath from gameinfo.gi.'
    }
    Write-Output 'gameinfo.gi: CLEAN (VAC-safe, Metamod SearchPath removed).'
}

function Ensure-CssCoreConfigForCosmetics {
    $corePath = Join-Path $script:AddonsDir 'counterstrikesharp\configs\core.json'
    if (-not (Test-Path -LiteralPath $corePath -PathType Leaf)) {
        return
    }
    $text = [IO.File]::ReadAllText($corePath, (New-Object Text.UTF8Encoding($false)))
    if ($text -match '"FollowCS2ServerGuidelines"\s*:\s*true') {
        $updated = [regex]::Replace($text, '"FollowCS2ServerGuidelines"\s*:\s*true', '"FollowCS2ServerGuidelines": false', 1)
        [IO.File]::WriteAllText($corePath, $updated, (New-Object Text.UTF8Encoding($false)))
        Write-Output 'core.json: FollowCS2ServerGuidelines set to false (required for BotRandomizer replay cosmetics).'
    }
}

function Show-EnvStatus {
    $cs2Running = @(Get-Process -Name 'cs2' -ErrorAction SilentlyContinue).Count -gt 0
    $enabled = if (Test-Path -LiteralPath $script:GameInfoPath -PathType Leaf) { Test-GameInfoMetamodEnabled } else { $false }
    $mmOk = Test-Path -LiteralPath (Join-Path $script:AddonsDir 'metamod\bin') -PathType Container
    $cssOk = (Test-Path -LiteralPath (Join-Path $script:AddonsDir 'counterstrikesharp\bin') -PathType Container) -and
             (Test-Path -LiteralPath (Join-Path $script:AddonsDir 'counterstrikesharp\dotnet') -PathType Container)
    $dtrOk = Test-Path -LiteralPath (Join-Path $script:AddonsDir 'counterstrikesharp\plugins\DemoTracer\DemoTracer.dll') -PathType Leaf
    $dirOk = Test-Path -LiteralPath (Join-Path $script:AddonsDir 'counterstrikesharp\plugins\CsgoHighlightDirector\CsgoHighlightDirector.dll') -PathType Leaf
    $nestedBug = Test-Path -LiteralPath (Join-Path $script:AddonsDir 'addons') -PathType Container
    $origSha = Get-FileSha256 $script:BackupGameInfoPath
    $curSha = Get-FileSha256 $script:GameInfoPath

    [pscustomobject]@{
        cs2Running              = $cs2Running
        cs2ExeExists            = Test-Path -LiteralPath $script:Cs2ExePath -PathType Leaf
        gameInfoState           = if ($enabled) { 'ENABLED (insecure-only)' } else { 'CLEAN (VAC-safe)' }
        backupExists            = Test-Path -LiteralPath $script:BackupGameInfoPath -PathType Leaf
        matchesBackup           = ($origSha -ne '' -and $origSha -eq $curSha)
        metamodInstalled        = $mmOk
        cssInstalled            = $cssOk
        demoTracerInstalled     = $dtrOk
        directorPluginInstalled = $dirOk
        nestedAddonsBug         = $nestedBug
    } | Format-List
}

function Resolve-LatestPluginPackages {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $hdr = @{ 'User-Agent' = 'csgo2cs2-demo-converter/1.1.0' }
    $resolved = New-Object System.Collections.ArrayList

    $mmPkg = @{ Name = $script:Packages[0].Name; File = $script:Packages[0].File; Url = $script:Packages[0].Url }
    try {
        $resp = Invoke-WebRequest -UseBasicParsing -Uri 'https://mms.alliedmods.net/mmsdrop/2.0/mmsource-latest-windows' -Headers $hdr -TimeoutSec 12
        $fn = ([string]$resp.Content).Trim()
        if ($fn -match '^mmsource-[a-zA-Z0-9._-]+-windows\.zip$') {
            $mmPkg.File = $fn
            $mmPkg.Url = "https://mms.alliedmods.net/mmsdrop/2.0/$fn"
            Write-Output "[UPDATER] Metamod latest -> $fn"
        }
    } catch {
        Write-Output "[UPDATER] Metamod lookup fallback to pinned ($($mmPkg.File)): $($_.Exception.Message)"
    }
    [void]$resolved.Add($mmPkg)

    $cssPkg = @{ Name = $script:Packages[1].Name; File = $script:Packages[1].File; Url = $script:Packages[1].Url }
    try {
        $rel = Invoke-RestMethod -UseBasicParsing -Uri 'https://api.github.com/repos/roflmuffin/CounterStrikeSharp/releases/latest' -Headers $hdr -TimeoutSec 12
        $asset = @($rel.assets | Where-Object { $_.name -match '^counterstrikesharp-with-runtime-windows-.*\.zip$' } | Select-Object -First 1)
        if ($asset.Count -gt 0 -and $asset[0].browser_download_url) {
            $cssPkg.File = [string]$asset[0].name
            $cssPkg.Url = [string]$asset[0].browser_download_url
            Write-Output "[UPDATER] CounterStrikeSharp latest -> $($cssPkg.File)"
        }
    } catch {
        Write-Output "[UPDATER] CounterStrikeSharp lookup fallback to pinned ($($cssPkg.File)): $($_.Exception.Message)"
    }
    [void]$resolved.Add($cssPkg)

    $dtrPkg = @{ Name = $script:Packages[2].Name; File = $script:Packages[2].File; Url = $script:Packages[2].Url }
    try {
        $rel = Invoke-RestMethod -UseBasicParsing -Uri 'https://api.github.com/repos/unicbm/demotracer/releases/latest' -Headers $hdr -TimeoutSec 12
        $asset = @($rel.assets | Where-Object { $_.name -match '^demotracer-css-.*\.zip$' } | Select-Object -First 1)
        if ($asset.Count -gt 0 -and $asset[0].browser_download_url) {
            $dtrPkg.File = [string]$asset[0].name
            $dtrPkg.Url = [string]$asset[0].browser_download_url
            Write-Output "[UPDATER] DemoTracer latest -> $($dtrPkg.File)"
        }
    } catch {
        Write-Output "[UPDATER] DemoTracer lookup fallback to pinned ($($dtrPkg.File)): $($_.Exception.Message)"
    }
    [void]$resolved.Add($dtrPkg)

    return @($resolved.ToArray())
}

function Install-Cs2ReplayPlugins([switch]$Latest) {
    Assert-Cs2NotRunning
    if (-not (Test-Path -LiteralPath $script:Cs2ExePath -PathType Leaf)) {
        throw "cs2.exe not found at $($script:Cs2ExePath)"
    }
    Ensure-CleanGameInfoBackup
    New-Item -ItemType Directory -Force -Path $script:DownloadDir, $script:ReplaysDir | Out-Null
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

    $pkgList = if ($Latest -or $UseLatest) { Resolve-LatestPluginPackages } else { $script:Packages }
    foreach ($pkg in $pkgList) {
        $zipPath = Join-Path $script:DownloadDir $pkg.File
        if (-not (Test-Path -LiteralPath $zipPath -PathType Leaf) -or (Get-Item -LiteralPath $zipPath).Length -lt 1024) {
            Write-Output "Downloading $($pkg.Name)..."
            Invoke-WebRequest -UseBasicParsing -Uri $pkg.Url -OutFile $zipPath -TimeoutSec 180
        } else {
            Write-Output "Using cached $($pkg.File)."
        }

        $stageDir = Join-Path ([IO.Path]::GetTempPath()) ('cs2_pkg_' + [guid]::NewGuid().ToString('N').Substring(0, 8))
        try {
            New-Item -ItemType Directory -Force -Path $stageDir | Out-Null
            [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $stageDir)
            $addonsFound = Get-ChildItem -LiteralPath $stageDir -Filter 'addons' -Directory -Recurse -ErrorAction SilentlyContinue |
                Sort-Object { $_.FullName.Length } |
                Select-Object -First 1
            if ($null -eq $addonsFound) {
                throw "Could not locate addons/ inside $($pkg.File)"
            }
            Copy-Item -Path (Join-Path $addonsFound.FullName '*') -Destination (New-Item -ItemType Directory -Force -Path $script:AddonsDir).FullName -Recurse -Force
        } finally {
            Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    if (Test-Path -LiteralPath (Join-Path $script:AddonsDir 'addons') -PathType Container) {
        throw "Detected invalid nested addons\\addons folder under $($script:AddonsDir)."
    }
    Ensure-CssCoreConfigForCosmetics
    Disable-MetamodGameInfo
    Show-EnvStatus
}

function Get-Cs2WorkshopId([string]$MapSpec) {
    $clean = if ([string]::IsNullOrWhiteSpace($MapSpec)) { '' } else { $MapSpec.Trim() }
    if ($clean -match '^(?:workshop[:/])?(\d{6,})$') {
        return $matches[1]
    }
    return ''
}

function Get-Cs2MapLaunchArg([string]$MapSpec, [string]$BootMap = 'de_anubis') {
    $clean = if ([string]::IsNullOrWhiteSpace($MapSpec)) { 'de_dust2' } else { $MapSpec.Trim() }
    if (-not [string]::IsNullOrWhiteSpace((Get-Cs2WorkshopId $clean))) {
        return "+map $BootMap"
    }
    return "+map $clean"
}

function Ensure-WorkshopMapLoadedOnNetCon($Process, $Stream, [string]$MapSpec, [string]$BootMap = 'de_anubis', [hashtable]$OutResult = $null) {
    $wsId = Get-Cs2WorkshopId $MapSpec
    if ([string]::IsNullOrWhiteSpace($wsId)) {
        $csOut = Send-NetConCommand $Stream 'csd_status' 700
        $live = if ($csOut -match '\[CSD OK\]\s+map=([^\s]+)') { $matches[1].Trim() } else { $MapSpec.Trim() }
        if ($null -ne $OutResult) { $OutResult['liveMap'] = $live }
        return
    }

    Write-Output "[CSD WORKSHOP] Switching dedicated server to workshop:$wsId (host_workshop_map $wsId)..."
    [void](Send-NetConCommand $Stream "game_type 0; game_mode 1; host_workshop_map $wsId" 1200)

    $deadline = (Get-Date).AddSeconds(150)
    $lastStatus = ''
    while ((Get-Date) -lt $deadline) {
        if ($Process.HasExited) {
            throw "cs2.exe -dedicated exited unexpectedly while loading workshop:$wsId (code $($Process.ExitCode))"
        }
        $lastCsd = Send-NetConCommand $Stream 'csd_status' 700
        $loadedMap = ''
        if ($lastCsd -match '\[CSD OK\]\s+map=([^\s]+)') {
            $loadedMap = $matches[1].Trim()
        } else {
            $lastStatus = Send-NetConCommand $Stream 'status' 700
            if ($lastStatus -match '(?im)^\s*map\s*:\s*([^\s/]+)') {
                $loadedMap = $matches[1].Trim()
            } elseif ($lastStatus -match '(?im)loaded spawngroup[^\r\n]*maps/([^\s\.]+)') {
                $loadedMap = $matches[1].Trim()
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($loadedMap) -and
            $loadedMap -ne '<empty>' -and
            $loadedMap -ne $BootMap) {
            Start-Sleep -Milliseconds 2000
            Write-Output "[CSD WORKSHOP] Workshop map loaded: workshop:$wsId -> Server.MapName=$loadedMap"
            if ($null -ne $OutResult) { $OutResult['liveMap'] = $loadedMap }
            return
        }
        Start-Sleep -Milliseconds 1500
    }
    throw "Timed out waiting for CS2 Dedicated to mount/download workshop:${wsId}. Last output: $lastCsd $lastStatus"
}

function Resolve-ExporterScriptPath {
    $bundle = Join-Path $script:RepoRoot 'dist\export-csgo-to-dtr.bundle.js'
    if (Test-Path -LiteralPath $bundle -PathType Leaf) { return $bundle }
    return (Join-Path $script:RepoRoot 'src\export-csgo-to-dtr.js')
}

function Invoke-NodeCommandSafe {
    param(
        [string]$NodeExe,
        [string[]]$Arguments
    )
    $prevEap = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $rawOut = & $NodeExe '--no-deprecation' @Arguments 2>&1
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $prevEap
    }
    $lines = @($rawOut | ForEach-Object {
        if ($_ -is [System.Management.Automation.ErrorRecord]) {
            if ($_.Exception) { $_.Exception.Message } else { $_.ToString() }
        } else {
            [string]$_
        }
    })
    return [pscustomobject]@{
        exitCode = [int]$code
        lines    = $lines
    }
}

function Sync-DtrMapNameToLiveServer([string]$DtrFilePath, [string]$LiveMapName) {
    if ([string]::IsNullOrWhiteSpace($DtrFilePath) -or [string]::IsNullOrWhiteSpace($LiveMapName)) { return }
    $exporterPath = Resolve-ExporterScriptPath
    if (-not (Test-Path -LiteralPath $exporterPath -PathType Leaf)) { return }
    $nodeCmd = Get-Command 'node.exe' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1
    if (-not $nodeCmd) { $nodeCmd = 'node' }
    $patchRes = Invoke-NodeCommandSafe $nodeCmd @($exporterPath, '--patch-dtr-map', $DtrFilePath, '--dtr-map', $LiveMapName, '--verify')
    if ($patchRes.exitCode -ne 0) {
        throw "Failed to patch DTR map name to '${LiveMapName}': $($patchRes.lines -join ' | ')"
    }
}

function Stage-AsciiReplayFile([string]$SourceFile, [string]$Label = 'file') {
    if ([string]::IsNullOrWhiteSpace($SourceFile) -or -not (Test-Path -LiteralPath $SourceFile -PathType Leaf)) {
        throw "Missing ${Label}: $SourceFile"
    }
    New-Item -ItemType Directory -Force -Path $script:ReplaysDir | Out-Null
    $leaf = [IO.Path]::GetFileName($SourceFile)
    $asciiLeaf = ($leaf -replace '[^a-zA-Z0-9._-]', '_')
    $dest = Join-Path $script:ReplaysDir $asciiLeaf
    $srcFull = [IO.Path]::GetFullPath($SourceFile)
    $dstFull = [IO.Path]::GetFullPath($dest)
    if (-not $srcFull.Equals($dstFull, [StringComparison]::OrdinalIgnoreCase)) {
        Copy-Item -LiteralPath $srcFull -Destination $dstFull -Force
    }
    return $dstFull
}

function Stage-AsciiReplayDtr([string]$SourceDtr) {
    return Stage-AsciiReplayFile $SourceDtr 'DTR file'
}

function Stage-AsciiCompanionKtrack([string]$DirCand, [string]$DtrCand) {
    $ktCand = $null
    if ($DirCand -and ($DirCand -match '\.director\.json$')) {
        $c1 = ($DirCand -replace '\.director\.json$', '.ktrack')
        if (Test-Path -LiteralPath $c1 -PathType Leaf) { $ktCand = $c1 }
    }
    if (-not $ktCand -and $DtrCand) {
        $c2 = ($DtrCand -replace '\.dtr$', '') + '.ktrack'
        if (Test-Path -LiteralPath $c2 -PathType Leaf) { $ktCand = $c2 }
    }
    if ($ktCand) {
        return Stage-AsciiReplayFile $ktCand 'kinematic track'
    }
    return ''
}

function Build-HighlightDirector {
    if (-not (Test-Path -LiteralPath $script:DirectorProjPath -PathType Leaf)) {
        throw "Director project not found: $($script:DirectorProjPath)"
    }
    $dotnetExe = ''
    $sysDotnet = Get-Command 'dotnet.exe' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1
    if ($sysDotnet) {
        try {
            $sdks = & $sysDotnet --list-sdks 2>$null
            if ($sdks -match '^10\.') { $dotnetExe = $sysDotnet }
        } catch {}
    }
    if (-not $dotnetExe) {
        $dotnetExe = Join-Path $script:DotnetSdkDir 'dotnet.exe'
        if (-not (Test-Path -LiteralPath $dotnetExe -PathType Leaf)) {
            New-Item -ItemType Directory -Force -Path $script:DownloadDir, $script:DotnetSdkDir | Out-Null
            [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
            $installer = Join-Path $script:DownloadDir 'dotnet-install.ps1'
            if (-not (Test-Path -LiteralPath $installer -PathType Leaf)) {
                Write-Output 'Downloading dotnet-install.ps1...'
                Invoke-WebRequest -UseBasicParsing -Uri 'https://dot.net/v1/dotnet-install.ps1' -OutFile $installer -TimeoutSec 60
            }
            Write-Output 'Installing portable .NET 10 SDK...'
            & $installer -Channel 10.0 -InstallDir $script:DotnetSdkDir -NoPath
        }
    }
    Write-Output 'Building CsgoHighlightDirector...'
    & $dotnetExe build $script:DirectorProjPath -c Release "-p:Cs2Root=$Cs2Root"
    if ($LASTEXITCODE -ne 0) {
        throw "CsgoHighlightDirector build failed (exit=$LASTEXITCODE)"
    }
    $outBin = Join-Path (Split-Path -Parent $script:DirectorProjPath) 'bin\Release\net10.0'
    $pluginDir = New-Item -ItemType Directory -Force -Path (Join-Path $script:AddonsDir 'counterstrikesharp\plugins\CsgoHighlightDirector')
    foreach ($file in @('CsgoHighlightDirector.dll', 'CsgoHighlightDirector.deps.json', 'CsgoHighlightDirector.pdb')) {
        $src = Join-Path $outBin $file
        if (Test-Path -LiteralPath $src -PathType Leaf) {
            Copy-Item -LiteralPath $src -Destination (Join-Path $pluginDir.FullName $file) -Force
        }
    }
    Write-Output "CsgoHighlightDirector deployed to $($pluginDir.FullName)"
}

function Ensure-HighlightDirectorUpToDate {
    $directorDll = Join-Path $script:AddonsDir 'counterstrikesharp\plugins\CsgoHighlightDirector\CsgoHighlightDirector.dll'
    $directorSrc = Join-Path (Split-Path -Parent $script:DirectorProjPath) 'CsgoHighlightDirectorPlugin.cs'
    $needBuild = -not (Test-Path -LiteralPath $directorDll -PathType Leaf)
    if (-not $needBuild -and (Test-Path -LiteralPath $directorSrc -PathType Leaf)) {
        if ((Get-Item -LiteralPath $directorSrc).LastWriteTimeUtc -gt (Get-Item -LiteralPath $directorDll).LastWriteTimeUtc) {
            Write-Output 'CsgoHighlightDirectorPlugin.cs is newer than installed DLL; rebuilding...'
            $needBuild = $true
        }
    }
    if ($needBuild) { Build-HighlightDirector }
}

function Get-FreeTcpPort {
    $listener = New-Object System.Net.Sockets.TcpListener([Net.IPAddress]::Loopback, 0)
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $listener.Stop()
    return $port
}

function Read-NetConAvailable($Stream) {
    $sb = New-Object System.Text.StringBuilder
    $buf = New-Object byte[] 8192
    while ($Stream.DataAvailable) {
        $n = $Stream.Read($buf, 0, $buf.Length)
        if ($n -gt 0) { [void]$sb.Append([Text.Encoding]::UTF8.GetString($buf, 0, $n)) }
    }
    return $sb.ToString()
}

function Send-NetConCommand($Stream, [string]$Command, [int]$WaitMs = 1800) {
    [void](Read-NetConAvailable $Stream)
    $payload = [Text.Encoding]::UTF8.GetBytes($Command + "`r`n")
    $Stream.Write($payload, 0, $payload.Length)
    $Stream.Flush()
    $until = (Get-Date).AddMilliseconds($WaitMs)
    $sb = New-Object System.Text.StringBuilder
    while ((Get-Date) -lt $until) {
        $chunk = Read-NetConAvailable $Stream
        if ($chunk) { [void]$sb.Append($chunk) }
        Start-Sleep -Milliseconds 80
    }
    return $sb.ToString()
}

function Invoke-SmokeTest {
    Assert-Cs2NotRunning
    $stagedDtr = if ($DtrPath) { Stage-AsciiReplayDtr $DtrPath } else { '' }
    $port = Get-FreeTcpPort
    $proc = $null
    $client = $null
    $conLogPath = Join-Path $script:Cs2GameDir 'console.log'
    $conLogBaseline = if (Test-Path -LiteralPath $conLogPath -PathType Leaf) { (Get-Item -LiteralPath $conLogPath).Length } else { 0L }
    Enable-MetamodGameInfo
    try {
        $args = "-dedicated -insecure -console -condebug -netconport $port +sv_lan 1 +map $Map +bot_quota 10"
        Write-Output "Starting headless CS2 dedicated smoke-test (port $port)..."
        $proc = Start-Process -FilePath $script:Cs2ExePath -ArgumentList $args -PassThru -WindowStyle Hidden
        $deadline = (Get-Date).AddSeconds(60)
        $connected = $false
        $readyMarker = '__CS2_SMOKE_READY_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '__'
        $handshakeDone = $false
        $stream = $null
        while ((Get-Date) -lt $deadline) {
            if ($proc.HasExited) {
                throw "cs2.exe -dedicated exited early with code $($proc.ExitCode)"
            }
            if (-not $connected) {
                try {
                    $c = New-Object System.Net.Sockets.TcpClient
                    $ar = $c.BeginConnect('127.0.0.1', $port, $null, $null)
                    if ($ar.AsyncWaitHandle.WaitOne(500, $false)) {
                        $c.EndConnect($ar)
                        $c.NoDelay = $true
                        $client = $c
                        $stream = $client.GetStream()
                        $connected = $true
                    } else {
                        $c.Dispose()
                    }
                } catch {
                    if ($c) { try { $c.Dispose() } catch {} }
                }
            }
            if ($connected -and $stream) {
                $ping = [Text.Encoding]::UTF8.GetBytes("echo $readyMarker`r`n")
                $stream.Write($ping, 0, $ping.Length)
                $stream.Flush()
                Start-Sleep -Milliseconds 300
                $probe = Read-NetConAvailable $stream
                if ($probe.IndexOf($readyMarker, [StringComparison]::Ordinal) -ge 0) {
                    $handshakeDone = $true
                    break
                }
            }
            Start-Sleep -Milliseconds 500
        }
        Write-Output "NetCon connected=$connected handshake=$handshakeDone"
        if ($connected -and $stream) {
            $metaOut = Send-NetConCommand $stream 'meta list' 2000
            $cssOut = Send-NetConCommand $stream 'css_plugins list' 2000
            $rtOut = Send-NetConCommand $stream 'dtr_runtime' 2000
            $docOut = if ($stagedDtr) {
                $dtrEsc = $stagedDtr.Replace('\', '/')
                Send-NetConCommand $stream "dtr_doctor `"$dtrEsc`"" 3000
            } else { '' }
            Write-Output '--- meta list ---'
            Write-Output $metaOut
            Write-Output '--- css_plugins list ---'
            Write-Output $cssOut
            Write-Output '--- dtr_runtime ---'
            Write-Output $rtOut
            if ($docOut) {
                Write-Output '--- dtr_doctor ---'
                Write-Output $docOut
            }
        }
        if (Test-Path -LiteralPath $conLogPath -PathType Leaf) {
            $fs = [IO.File]::Open($conLogPath, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::ReadWrite)
            try {
                if ($fs.Length -gt $conLogBaseline) {
                    $len = [int][math]::Min(32768, $fs.Length - $conLogBaseline)
                    $fs.Seek($conLogBaseline, [IO.SeekOrigin]::Begin) | Out-Null
                    $bytes = New-Object byte[] $len
                    [void]$fs.Read($bytes, 0, $len)
                    Write-Output '--- console.log tail ---'
                    Write-Output ([Text.Encoding]::UTF8.GetString($bytes))
                }
            } finally { $fs.Dispose() }
        }
    } finally {
        if ($client) { try { $client.Close(); $client.Dispose() } catch {} }
        if ($proc -and -not $proc.HasExited) {
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 800
        }
        foreach ($rem in @(Get-Process -Name 'cs2' -ErrorAction SilentlyContinue)) {
            Stop-Process -Id $rem.Id -Force -ErrorAction SilentlyContinue
        }
        Disable-MetamodGameInfo
    }
}

function Invoke-LaunchListenReplay {
    Assert-Cs2NotRunning
    $stagedDtr = Stage-AsciiReplayDtr $DtrPath
    $dtrForward = $stagedDtr.Replace('\', '/')
    $dirCand = if ($DirectorPath) { $DirectorPath } else { ($DtrPath -replace '\.dtr$', '') + '.director.json' }
    $directorCmd = $null
    if (Test-Path -LiteralPath $dirCand -PathType Leaf) {
        $stagedDir = Stage-AsciiReplayFile $dirCand 'director JSON'
        $directorCmd = 'csd_load "' + $stagedDir.Replace('\', '/') + '"'
    }
    [void](Stage-AsciiCompanionKtrack $dirCand $DtrPath)
    $cfgPath = Join-Path $script:Cs2GameDir ("cfg\$($script:SmokeCfgName)")
    $cfgLines = New-Object System.Collections.Generic.List[string]
    foreach ($line in @(
        'sv_cheats 1'
        'sv_hibernate_when_empty 0'
        'sv_reliableavatardata 1'
        'bot_join_after_player 0'
        'mp_forcecamera 0'
        'bot_quota 10'
        'bot_quota_mode normal'
        'mp_autoteambalance 0'
        'mp_limitteams 0'
        'mp_warmup_end'
        'mp_freezetime 5'
        'dtr_handoff off'
        'dtr_preset 0x0F'
    )) { [void]$cfgLines.Add($line) }
    if ($directorCmd) { [void]$cfgLines.Add($directorCmd) }
    [void]$cfgLines.Add("dtr_go round `"$dtrForward`" $Round")
    Ensure-CssCoreConfigForCosmetics
    Enable-MetamodGameInfo
    try {
        [IO.File]::WriteAllText($cfgPath, ($cfgLines -join "`r`n") + "`r`n", (New-Object Text.UTF8Encoding($false)))
        $args = "-worldwide -insecure -console +map $Map +exec $($script:SmokeCfgName)"
        Write-Output "Launching CS2 Listen Server for round $Round replay ($Map)..."
        Write-Output 'When CS2 finishes loading, the bots will replay automatically. Exit CS2 when done to auto-restore gameinfo.gi.'
        $proc = Start-Process -FilePath $script:Cs2ExePath -ArgumentList $args -PassThru
        $proc.WaitForExit()
    } finally {
        Remove-Item -LiteralPath $cfgPath -Force -ErrorAction SilentlyContinue
        Disable-MetamodGameInfo
    }
}

function Invoke-RecordRoundOnNetCon {
    param(
        $Process,
        $Stream,
        [string]$StagedDir,
        [string]$StagedDtr,
        [int]$RoundNum,
        [int]$DurationSec,
        [int]$ExpectedKills,
        [string]$FinalOut,
        [string]$Prefix,
        [bool]$ClearAfter,
        [System.Collections.Generic.List[string]]$TempDemoFiles
    )

    $effRecTs = if ($NoFastTimescale) { 1.0 } else { [math]::Max(1.0, [math]::Min(6.0, [double]$RecordTimescale)) }
    $effFreeze = if ($effRecTs -gt 1.0) { 5 } else { 4 }
    $tsInv = $effRecTs.ToString('0.##', [Globalization.CultureInfo]::InvariantCulture)
    $estWallSec = [math]::Max(10, [int][math]::Ceiling($DurationSec / $effRecTs))

    $dirFwd = $StagedDir.Replace('\', '/')
    $dtrFwd = $StagedDtr.Replace('\', '/')
    $loadOut = Send-NetConCommand $Stream "csd_load `"$dirFwd`"" 1500
    Write-Output $loadOut.Trim()
    if ($loadOut -notmatch '\[CSD OK\]') {
        throw "Director load failed for round ${RoundNum}: $loadOut"
    }

    if ($effRecTs -gt 1.0) {
        [void](Send-NetConCommand $Stream "sv_cheats 1; host_timescale $tsInv; mp_freezetime $effFreeze" 600)
    } else {
        [void](Send-NetConCommand $Stream "host_timescale 1; sv_cheats 0; mp_freezetime $effFreeze" 600)
    }

    $demoBaseName = "${Prefix}_" + [guid]::NewGuid().ToString('N').Substring(0, 8)
    $rawRecordedDem = Join-Path $script:Cs2GameDir ($demoBaseName + '.dem')
    [void]$TempDemoFiles.Add($rawRecordedDem)

    $tvOut = Send-NetConCommand $Stream "demo_writefullupdate_rate 5; tv_record_immediate 1; tv_record `"$demoBaseName`"" 400
    Write-Output $tvOut.Trim()

    $goOut = Send-NetConCommand $Stream "dtr_handoff off; dtr_preset 0x0F; dtr_go round `"$dtrFwd`" $RoundNum" 1500

    $st = @{
        dtrLoaded    = $false
        done         = $false
        doneLine     = ''
        needsRestart = $false
        deadline     = (Get-Date).AddSeconds($estWallSec + 75)
    }

    $inspectNetCon = {
        param([string]$Text, [hashtable]$State)
        if (-not $Text) { return }
        foreach ($line in ($Text -split "`r?`n")) {
            if ($line -match '\[CSD|dtr:|DTR|BotRandomizer|ClientDisconnect|Dropped ') { Write-Output $line }
            if ($line -match '\[DTR ERR\]') {
                throw "DemoTracer error on round ${RoundNum}: $($line.Trim())"
            }
            if ($line -match 'round_prestart:\s*loaded SINGLE|\[CSD START\]') {
                if (-not $State['dtrLoaded']) {
                    $State['dtrLoaded'] = $true
                    $State['needsRestart'] = $false
                    $State['deadline'] = (Get-Date).AddSeconds($estWallSec + 55)
                }
            }
            if ($line -match 'still decoding on round_prestart|keeping it armed for the next') {
                if (-not $State['dtrLoaded']) {
                    $State['needsRestart'] = $true
                }
            }
            if ($line -match '\[CSD DONE\]') {
                $State['doneLine'] = $line
                $State['done'] = $true
            }
        }
    }

    try {
        & $inspectNetCon $goOut $st

        $armRetry = 0
        $maxArmRetries = 4
        $armSince = Get-Date
        while (-not $st['done'] -and ((Get-Date) -lt $st['deadline'])) {
            if ($Process.HasExited) {
                throw "cs2.exe -dedicated exited unexpectedly during round $RoundNum (code $($Process.ExitCode))"
            }
            $chunk = Read-NetConAvailable $Stream
            if ($chunk) {
                & $inspectNetCon $chunk $st
                if ($st['done']) { break }
            }
            if (-not $st['dtrLoaded'] -and ($st['needsRestart'] -or ((Get-Date) - $armSince).TotalSeconds -ge 6.0)) {
                if ($armRetry -ge $maxArmRetries) {
                    throw "DemoTracer failed to finish decoding and load round $RoundNum after $maxArmRetries retries."
                }
                $armRetry++
                $st['needsRestart'] = $false
                Write-Output "[BATCH/REC] DTR still decoding on round_prestart (retry $armRetry/$maxArmRetries); restarting tv_record + mp_restartgame 1..."
                Start-Sleep -Milliseconds 1500
                [void](Send-NetConCommand $Stream 'tv_stoprecord' 700)
                Remove-Item -LiteralPath $rawRecordedDem -Force -ErrorAction SilentlyContinue

                $demoBaseName = "${Prefix}_r${armRetry}_" + [guid]::NewGuid().ToString('N').Substring(0, 8)
                $rawRecordedDem = Join-Path $script:Cs2GameDir ($demoBaseName + '.dem')
                [void]$TempDemoFiles.Add($rawRecordedDem)

                $tvRetryOut = Send-NetConCommand $Stream "demo_writefullupdate_rate 5; tv_record_immediate 1; tv_record `"$demoBaseName`"" 400
                if ($tvRetryOut) { Write-Output $tvRetryOut.Trim() }
                $rstOut = Send-NetConCommand $Stream 'mp_restartgame 1' 1200
                & $inspectNetCon $rstOut $st
                $armSince = Get-Date
                continue
            }
            Start-Sleep -Milliseconds 150
        }

        if (-not $st['done']) {
            $diagOut = Send-NetConCommand $Stream 'csd_status; dtr_status' 1000
            Write-Output $diagOut
            throw "Timed out waiting for [CSD DONE] on round $RoundNum (dtrLoaded=$($st['dtrLoaded']) retries=$armRetry)."
        }
        if ($st['doneLine'] -match 'kills_fired=0/' -and $ExpectedKills -gt 0) {
            throw "Director fired 0 kills on round $RoundNum ($($st['doneLine']))."
        }
    } finally {
        try {
            if ($ClearAfter) {
                [void](Send-NetConCommand $Stream 'tv_stoprecord; dtr_stop all; csd_clear; host_timescale 1; sv_cheats 0' 1500)
            } else {
                [void](Send-NetConCommand $Stream 'tv_stoprecord; dtr_stop all; host_timescale 1; sv_cheats 0' 1400)
            }
        } catch {}
    }
    Start-Sleep -Milliseconds 800

    if (-not (Test-Path -LiteralPath $rawRecordedDem -PathType Leaf) -or (Get-Item -LiteralPath $rawRecordedDem).Length -le 102400) {
        throw "Recorded CS2 demo missing or too small for round ${RoundNum}: $rawRecordedDem"
    }
    Copy-Item -LiteralPath $rawRecordedDem -Destination $FinalOut -Force
    Remove-Item -LiteralPath $rawRecordedDem -Force -ErrorAction SilentlyContinue

    if ($effRecTs -gt 1.0) {
        $exporterPath = Resolve-ExporterScriptPath
        $nodeCmd = Get-Command 'node.exe' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1
        if (-not $nodeCmd) { $nodeCmd = 'node' }
        $cleanRes = Invoke-NodeCommandSafe $nodeCmd @($exporterPath, '--clean-cs2-demo', $FinalOut)
        if ($cleanRes.exitCode -ne 0) {
            throw ("Failed to scrub replicated convars from fast-recorded CS2 demo ($FinalOut): " + ($cleanRes.lines -join ' | '))
        }
        $clLine = @($cleanRes.lines | Where-Object { $_ -match '^\{.*"ok"\s*:\s*true' } | Select-Object -Last 1)
        if ($clLine.Count -gt 0) {
            try {
                $cl = $clLine[0] | ConvertFrom-Json
                Write-Output "[CSD CLEAN] round=$RoundNum timescale=${tsInv}x scrubbed=$(@($cl.dropped).Count) deltaBytes=$($cl.deltaBytes) elapsedMs=$($cl.elapsedMs)"
            } catch {}
        }
    }

    $lenMb = [math]::Round((Get-Item -LiteralPath $FinalOut).Length / 1MB, 2)
    Write-Output "RECORDED_CS2_DEMO=$FinalOut ($lenMb MB)"
    if (-not $ClearAfter) {
        Start-Sleep -Milliseconds 800
    }
}

function Invoke-GroundProbeAndRebakeOnNetCon {
    param(
        $Process,
        $Stream,
        [object[]]$Jobs,
        [string]$MapName,
        [string]$DtrMapName = ''
    )

    if ([string]::IsNullOrWhiteSpace($MapName)) { return }
    $validJobs = @($Jobs | Where-Object { $_ -and -not [string]::IsNullOrWhiteSpace($_.queriesPath) -and (Test-Path -LiteralPath $_.queriesPath -PathType Leaf) })
    if ($validJobs.Count -eq 0) { return }

    $exporterPath = Resolve-ExporterScriptPath
    if (-not (Test-Path -LiteralPath $exporterPath -PathType Leaf)) { return }
    $nodeCmd = Get-Command 'node.exe' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -First 1
    if (-not $nodeCmd) { $nodeCmd = 'node' }

    $cleanMap = $MapName.Trim()
    $safeMap = ($cleanMap -replace '[^a-zA-Z0-9_-]+', '_').Trim('_')
    if ([string]::IsNullOrWhiteSpace($safeMap)) { $safeMap = 'unknown' }
    $mapsDir = Join-Path $script:Cs2GameDir 'maps'
    $cacheDir = Join-Path $script:CacheRoot 'ground-cache'
    New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
    $cachePath = Join-Path $cacheDir ($safeMap + '.json')

    $vpkPath = ''
    if ($cleanMap -match '^(?:workshop[:/])?(\d{6,})$') {
        $wsId = $matches[1]
        $wsDir = Join-Path (Split-Path -Parent (Split-Path -Parent $Cs2Root)) "workshop\content\730\$wsId"
        if (Test-Path -LiteralPath $wsDir -PathType Container) {
            $vpkItem = Get-ChildItem -LiteralPath $wsDir -Filter '*_dir.vpk' -File -ErrorAction SilentlyContinue | Select-Object -First 1
            if (-not $vpkItem) {
                $vpkItem = Get-ChildItem -LiteralPath $wsDir -Filter '*.vpk' -File -ErrorAction SilentlyContinue | Select-Object -First 1
            }
            if ($vpkItem) { $vpkPath = $vpkItem.FullName }
        }
    } else {
        $vpkPath = Join-Path $mapsDir ($(if ($cleanMap.EndsWith('.vpk')) { $cleanMap } else { $cleanMap + '.vpk' }))
    }
    $vpkSig = ''
    if ($vpkPath -and (Test-Path -LiteralPath $vpkPath -PathType Leaf)) {
        $vpkItem = Get-Item -LiteralPath $vpkPath
        $mtimeMs = [long]([DateTimeOffset]$vpkItem.LastWriteTimeUtc).ToUnixTimeMilliseconds()
        $vpkSig = "$($vpkItem.Length)_$mtimeMs"
    }

    $cachedKeys = New-Object 'System.Collections.Generic.HashSet[string]'
    if (Test-Path -LiteralPath $cachePath -PathType Leaf) {
        try {
            $cacheObj = Get-Content -Raw -Encoding UTF8 -LiteralPath $cachePath | ConvertFrom-Json
            $sigOk = [string]::IsNullOrEmpty($vpkSig) -or ([string]$cacheObj.vpkSig -eq $vpkSig)
            if ($cacheObj -and ([int]$cacheObj.version -eq 2) -and ([string]$cacheObj.map -eq $cleanMap) -and $sigOk -and $null -ne $cacheObj.entries) {
                foreach ($prop in $cacheObj.entries.PSObject.Properties) {
                    [void]$cachedKeys.Add([string]$prop.Name)
                }
            }
        } catch {}
    }

    $uncachedQueries = New-Object System.Collections.ArrayList
    $seenUncached = New-Object 'System.Collections.Generic.HashSet[string]'
    foreach ($job in $validJobs) {
        try {
            $qDoc = Get-Content -Raw -Encoding UTF8 -LiteralPath $job.queriesPath | ConvertFrom-Json
            foreach ($q in @($qDoc.queries)) {
                if ($null -eq $q -or [string]::IsNullOrWhiteSpace([string]$q.key)) { continue }
                $k = [string]$q.key
                if (-not $cachedKeys.Contains($k) -and $seenUncached.Add($k)) {
                    [void]$uncachedQueries.Add([pscustomobject]@{
                        key      = $k
                        x        = [double]$q.x
                        y        = [double]$q.y
                        refZ     = [double]$q.refZ
                        crouched = [bool]$q.crouched
                    })
                }
            }
        } catch {}
    }

    $probeOk = $false
    $probeResPath = ''
    $probeReqPath = ''
    $usedProbe = $false
    if ($uncachedQueries.Count -gt 0) {
        $usedProbe = $true
        $gid = [guid]::NewGuid().ToString('N').Substring(0, 8)
        $probeReqPath = Join-Path $script:CacheRoot ("tmp_gprobe_req_$gid.json")
        $probeResPath = Join-Path $script:CacheRoot ("tmp_gprobe_res_$gid.json")
        $reqJson = (@{ queries = @($uncachedQueries.ToArray()) } | ConvertTo-Json -Depth 4 -Compress)
        [IO.File]::WriteAllText($probeReqPath, $reqJson, (New-Object System.Text.UTF8Encoding($false)))
        $reqFwd = $probeReqPath.Replace('\', '/')
        $resFwd = $probeResPath.Replace('\', '/')

        $effProbeTs = if ($NoFastTimescale) { 1.0 } else { [math]::Max(1.0, [math]::Min(8.0, [double]$ProbeTimescale)) }
        $ptsInv = $effProbeTs.ToString('0.##', [Globalization.CultureInfo]::InvariantCulture)
        $probePre = if ($effProbeTs -gt 1.0) { "sv_cheats 1; host_timescale $ptsInv; " } else { 'host_timescale 1; sv_cheats 0; ' }
        Write-Output "[CSD PROBE] Probing $($uncachedQueries.Count) uncached ground-Z keyframe(s) on $cleanMap (timescale=${ptsInv}x)..."
        try {
            [void](Send-NetConCommand $Stream "${probePre}mp_freezetime 0; mp_ignore_round_win_conditions 1; bot_zombie 1; bot_dont_shoot 1; mp_solid_teammates 0; sv_falldamage_scale 0; mp_restartgame 1" 1500)
            Start-Sleep -Milliseconds ([int][math]::Max(600, [math]::Ceiling(2200.0 / $effProbeTs)))

            [void](Read-NetConAvailable $Stream)
            $cmdBytes = [Text.Encoding]::UTF8.GetBytes("csd_probe_ground `"$reqFwd`" `"$resFwd`"`r`n")
            $Stream.Write($cmdBytes, 0, $cmdBytes.Length)
            $Stream.Flush()

            $probeTimeout = [math]::Max(60.0, ($uncachedQueries.Count * 0.08) + 30.0)
            $probeDeadline = (Get-Date).AddSeconds($probeTimeout)
            $probeDone = $false
            $probeErr = $false
            while (-not $probeDone -and -not $probeErr -and ((Get-Date) -lt $probeDeadline)) {
                if ($Process.HasExited) {
                    throw "cs2.exe -dedicated exited unexpectedly during ground probe (code $($Process.ExitCode))"
                }
                $chunk = Read-NetConAvailable $Stream
                if ($chunk) {
                    foreach ($line in ($chunk -split "`r?`n")) {
                        if ($line -match '\[CSD PROBE') { Write-Output $line }
                        if ($line -match '\[CSD PROBE DONE\]') { $probeDone = $true }
                        if ($line -match '\[CSD PROBE ERR\]') { $probeErr = $true }
                    }
                    if ($probeDone -or $probeErr) { break }
                }
                Start-Sleep -Milliseconds 100
            }
            if ($probeDone -and (Test-Path -LiteralPath $probeResPath -PathType Leaf)) {
                try {
                    $resObj = Get-Content -Raw -Encoding UTF8 -LiteralPath $probeResPath | ConvertFrom-Json
                    if ($resObj.ok -and [int]$resObj.hit -gt 0) {
                        $probeOk = $true
                    }
                } catch {}
            }
        } finally {
            try {
                [void](Send-NetConCommand $Stream 'host_timescale 1; sv_cheats 0; bot_zombie 0; bot_dont_shoot 0; mp_ignore_round_win_conditions 0; mp_freezetime 5; sv_falldamage_scale 1' 1000)
            } catch {}
            Remove-Item -LiteralPath $probeReqPath -Force -ErrorAction SilentlyContinue
        }

        if (-not $probeOk) {
            Write-Output '[CSD PROBE WARN] Ground probe incomplete; continuing with fallback Z lift.'
            Remove-Item -LiteralPath $probeResPath -Force -ErrorAction SilentlyContinue
            return
        }
    }

    try {
        $mergedOnce = $false
        foreach ($job in $validJobs) {
            $rbArgs = @(
                $exporterPath,
                '--rebake-dtr', [string]$job.stagedDtr,
                '--ground-queries', [string]$job.queriesPath,
                '--ground-cache', $cachePath,
                '--cs2-root', $Cs2Root,
                '--cs2-maps-dir', $mapsDir,
                '--verify'
            )
            if (-not [string]::IsNullOrWhiteSpace($DtrMapName)) {
                $rbArgs += @('--dtr-map', $DtrMapName)
            }
            if ($usedProbe -and $probeOk -and -not $mergedOnce) {
                $rbArgs += @('--merge-probe-results', $probeResPath)
            }
            $rbRes = Invoke-NodeCommandSafe $nodeCmd $rbArgs
            if ($rbRes.exitCode -eq 0) {
                $mergedOnce = $true
                if ($job.origDtr -and -not ([string]$job.origDtr).Equals([string]$job.stagedDtr, [StringComparison]::OrdinalIgnoreCase)) {
                    Copy-Item -LiteralPath $job.stagedDtr -Destination $job.origDtr -Force
                    $stagedKt = ($job.stagedDtr -replace '\.dtr$', '') + '.ktrack'
                    $origKt = ($job.origDtr -replace '\.dtr$', '') + '.ktrack'
                    if (Test-Path -LiteralPath $stagedKt -PathType Leaf) {
                        Copy-Item -LiteralPath $stagedKt -Destination $origKt -Force
                    }
                }
                $jsonLine = @($rbRes.lines | Where-Object { $_ -match '^\{.*"rebaked"\s*:\s*true' } | Select-Object -Last 1)
                if ($jsonLine.Count -gt 0) {
                    $rb = $jsonLine[0] | ConvertFrom-Json
                    $tag = if ($usedProbe) { 'GROUND_BAKE' } else { 'GROUND_BAKE_CACHE_HIT' }
                    Write-Output "$tag round=$($job.round) bakedPct=$($rb.bakedGroundedPct) meanAbsDelta=$($rb.meanAbsDelta) maxAbsDelta=$($rb.maxAbsDelta)"
                }
            } else {
                Write-Output ("[CSD PROBE WARN] --rebake-dtr failed for round $($job.round): " + ($rbRes.lines -join ' | '))
            }
        }
    } finally {
        if ($probeResPath) {
            Remove-Item -LiteralPath $probeResPath -Force -ErrorAction SilentlyContinue
        }
    }
}

function Invoke-RecordDemo {
    Assert-Cs2NotRunning
    Ensure-CssCoreConfigForCosmetics
    Ensure-HighlightDirectorUpToDate
    $stagedDtr = Stage-AsciiReplayDtr $DtrPath
    $dirCand = if ($DirectorPath) { $DirectorPath } else { ($DtrPath -replace '\.dtr$', '') + '.director.json' }
    $stagedDir = Stage-AsciiReplayFile $dirCand 'director JSON'
    [void](Stage-AsciiCompanionKtrack $dirCand $DtrPath)
    $dirMeta = Get-Content -Raw -Encoding UTF8 $stagedDir | ConvertFrom-Json
    $srcRate = if ($dirMeta.srcTickRate -and [double]$dirMeta.srcTickRate -gt 0) { [double]$dirMeta.srcTickRate } else { 128.0 }
    $durationSec = [math]::Max(15, [int][math]::Ceiling(([double]$dirMeta.windowEndTick - [double]$dirMeta.windowStartTick) / $srcRate))
    if ($dirMeta.map) { $Map = [string]$dirMeta.map }
    if ($dirMeta.round) { $Round = [int]$dirMeta.round }

    $finalOut = if ($OutputDemo) {
        [IO.Path]::GetFullPath($OutputDemo)
    } else {
        New-Item -ItemType Directory -Force -Path $script:DemosDir | Out-Null
        $stem = [IO.Path]::GetFileNameWithoutExtension($stagedDtr)
        Join-Path $script:DemosDir ("csgo2cs2_${stem}.dem")
    }
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $finalOut) | Out-Null

    $port = Get-FreeTcpPort
    $proc = $null
    $client = $null
    $stream = $null
    $tempDemoFiles = New-Object System.Collections.Generic.List[string]
    Enable-MetamodGameInfo
    try {
        $bootMap = if ($dirMeta.PSObject.Properties['sourceMap'] -and ([string]$dirMeta.sourceMap -eq 'de_anubis')) { 'de_ancient' } else { 'de_anubis' }
        $mapArg = Get-Cs2MapLaunchArg $Map $bootMap
        $args = "-dedicated -insecure -console -netconport $port +game_type 0 +game_mode 1 +mp_autokick 0 +sv_reliableavatardata 1 +tv_enable 1 +tv_snapshotrate 64 +tv_delay 0 +tv_record_immediate 1 +demo_writefullupdate_rate 5 +sv_lan 1 +sv_hibernate_when_empty 0 +bot_join_after_player 0 +bot_quota_mode normal +bot_quota 10 +mp_autoteambalance 0 +mp_limitteams 0 +mp_warmuptime 0 +mp_warmuptime_all_players_connected 0 +mp_round_restart_delay 4 +mp_maxrounds 99 +mp_halftime 0 $mapArg"
        $effLogTs = if ($NoFastTimescale) { 1.0 } else { [math]::Max(1.0, [math]::Min(6.0, [double]$RecordTimescale)) }
        $estWallLog = [math]::Max(10, [int][math]::Ceiling($durationSec / $effLogTs))
        Write-Output "Starting CS2 dedicated CSTV recorder (map=$Map round=$Round dur=${durationSec}s est=${estWallLog}s@${effLogTs}x port=$port)..."
        $proc = Start-Process -FilePath $script:Cs2ExePath -ArgumentList $args -PassThru -WindowStyle Hidden

        $readyDeadline = (Get-Date).AddSeconds(60)
        $readyMarker = '__CSD_READY_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '__'
        $ready = $false
        while ((Get-Date) -lt $readyDeadline) {
            if ($proc.HasExited) { throw "cs2.exe -dedicated exited early (code $($proc.ExitCode))" }
            if (-not $client) {
                try {
                    $c = New-Object System.Net.Sockets.TcpClient
                    $ar = $c.BeginConnect('127.0.0.1', $port, $null, $null)
                    if ($ar.AsyncWaitHandle.WaitOne(400, $false)) {
                        $c.EndConnect($ar); $c.NoDelay = $true; $client = $c; $stream = $c.GetStream()
                    } else { $c.Dispose() }
                } catch { if ($c) { try { $c.Dispose() } catch {} } }
            }
            if ($stream) {
                $ping = [Text.Encoding]::UTF8.GetBytes("echo $readyMarker`r`n")
                $stream.Write($ping, 0, $ping.Length); $stream.Flush()
                Start-Sleep -Milliseconds 300
                $probe = Read-NetConAvailable $stream
                if ($probe.IndexOf($readyMarker, [StringComparison]::Ordinal) -ge 0) {
                    $ready = $true; break
                }
            }
            Start-Sleep -Milliseconds 400
        }
        if (-not $ready) { throw 'Timed out waiting for CS2 NetCon readiness.' }

        $wsState = @{ liveMap = '' }
        Ensure-WorkshopMapLoadedOnNetCon $proc $stream $Map $bootMap $wsState
        $liveServerMap = [string]$wsState['liveMap']

        [void](Send-NetConCommand $stream 'mp_warmup_end; mp_freezetime 6; bot_quota_mode normal; mp_autoteambalance 0; mp_limitteams 0; bot_quota 10' 1500)
        $botsDeadline = (Get-Date).AddSeconds(30)
        $botsReady = $false
        $lastBotsOut = ''
        $attempt = 0
        while ((Get-Date) -lt $botsDeadline) {
            $attempt++
            if (($attempt % 3) -eq 0) {
                [void](Send-NetConCommand $stream 'mp_warmup_end; bot_quota_mode normal; mp_autoteambalance 0; mp_limitteams 0; bot_quota 10' 400)
            }
            $lastBotsOut = Send-NetConCommand $stream 'dtr_bots' 700
            if ($lastBotsOut -match 'safe replay candidates=10|strict IsBot=10') { $botsReady = $true; break }
            Start-Sleep -Milliseconds 500
        }
        if (-not $botsReady) { throw "Dedicated server did not reach 10 ready bots in 30s. Last dtr_bots: $lastBotsOut" }
        [void](Send-NetConCommand $stream 'mp_warmup_end; sv_reliableavatardata 1' 1200)
        Start-Sleep -Milliseconds 800

        if (-not $NoGroundProbe) {
            $origFullDtr = [IO.Path]::GetFullPath($DtrPath)
            $queriesCand = ($origFullDtr -replace '\.dtr$', '') + '.ground-queries.json'
            $probeJob = [pscustomobject]@{
                stagedDtr   = $stagedDtr
                origDtr     = $origFullDtr
                queriesPath = $queriesCand
                round       = $Round
                map         = $Map
            }
            Invoke-GroundProbeAndRebakeOnNetCon -Process $proc -Stream $stream -Jobs @($probeJob) -MapName $Map -DtrMapName $liveServerMap
        }
        if (-not [string]::IsNullOrWhiteSpace($liveServerMap) -and $liveServerMap -ne $Map) {
            Sync-DtrMapNameToLiveServer $stagedDtr $liveServerMap
        }

        Invoke-RecordRoundOnNetCon `
            -Process $proc `
            -Stream $stream `
            -StagedDir $stagedDir `
            -StagedDtr $stagedDtr `
            -RoundNum $Round `
            -DurationSec $durationSec `
            -ExpectedKills $dirMeta.kills.Count `
            -FinalOut $finalOut `
            -Prefix 'cs2rec' `
            -ClearAfter $true `
            -TempDemoFiles $tempDemoFiles

        try {
            $quitBytes = [Text.Encoding]::UTF8.GetBytes("quit`r`n")
            $stream.Write($quitBytes, 0, $quitBytes.Length); $stream.Flush()
        } catch {}
        $exitDeadline = (Get-Date).AddSeconds(6)
        while ((Get-Date) -lt $exitDeadline -and -not $proc.HasExited) {
            Start-Sleep -Milliseconds 200
        }
    } finally {
        if ($client) { try { $client.Close(); $client.Dispose() } catch {} }
        if ($proc -and -not $proc.HasExited) {
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 800
        }
        foreach ($rem in @(Get-Process -Name 'cs2' -ErrorAction SilentlyContinue)) {
            Stop-Process -Id $rem.Id -Force -ErrorAction SilentlyContinue
        }
        foreach ($tmpDem in $tempDemoFiles) {
            Remove-Item -LiteralPath $tmpDem -Force -ErrorAction SilentlyContinue
        }
        Disable-MetamodGameInfo
    }
}

function Invoke-RecordDemoBatch {
    Assert-Cs2NotRunning
    if ([string]::IsNullOrWhiteSpace($BatchSpecPath) -or -not (Test-Path -LiteralPath $BatchSpecPath -PathType Leaf)) {
        throw "Missing BatchSpecPath JSON: $BatchSpecPath"
    }
    $parsedBatch = Get-Content -Raw -Encoding UTF8 -LiteralPath $BatchSpecPath | ConvertFrom-Json
    $rawItems = @($parsedBatch | ForEach-Object { $_ } | Where-Object { $null -ne $_ })
    if ($rawItems.Count -eq 0) { throw 'Batch recording spec is empty.' }

    Ensure-CssCoreConfigForCosmetics
    Ensure-HighlightDirectorUpToDate

    $jobs = New-Object System.Collections.ArrayList
    $sharedMap = $null
    foreach ($it in $rawItems) {
        $stagedDtr = Stage-AsciiReplayDtr ([string]$it.dtrPath)
        $dirCand = if ($it.directorPath) { [string]$it.directorPath } else { ([string]$it.dtrPath -replace '\.dtr$', '') + '.director.json' }
        $stagedDir = Stage-AsciiReplayFile $dirCand 'director JSON'
        [void](Stage-AsciiCompanionKtrack $dirCand ([string]$it.dtrPath))
        $dirMeta = Get-Content -Raw -Encoding UTF8 -LiteralPath $stagedDir | ConvertFrom-Json
        $srcRate = if ($dirMeta.srcTickRate -and [double]$dirMeta.srcTickRate -gt 0) { [double]$dirMeta.srcTickRate } else { 128.0 }
        $durSec = [math]::Max(15, [int][math]::Ceiling(([double]$dirMeta.windowEndTick - [double]$dirMeta.windowStartTick) / $srcRate))
        $itemMap = if ($dirMeta.map) { [string]$dirMeta.map } elseif ($it.map) { [string]$it.map } else { $Map }
        $itemRound = if ($dirMeta.round) { [int]$dirMeta.round } elseif ($it.round) { [int]$it.round } else { $Round }
        if ($null -eq $sharedMap) { $sharedMap = $itemMap }
        elseif ($sharedMap -ne $itemMap) { throw "Batch recording requires matching maps ($sharedMap != $itemMap)." }
        $origFullDtr = [IO.Path]::GetFullPath([string]$it.dtrPath)
        $queriesCand = ($origFullDtr -replace '\.dtr$', '') + '.ground-queries.json'
        $finalOut = [IO.Path]::GetFullPath([string]$it.outputDemo)
        New-Item -ItemType Directory -Force -Path (Split-Path -Parent $finalOut) | Out-Null
        [void]$jobs.Add([pscustomobject]@{
            stagedDtr   = $stagedDtr
            origDtr     = $origFullDtr
            queriesPath = $queriesCand
            stagedDir   = $stagedDir
            dirMeta     = $dirMeta
            durationSec = $durSec
            round       = $itemRound
            finalOut    = $finalOut
        })
    }

    $port = Get-FreeTcpPort
    $proc = $null
    $client = $null
    $stream = $null
    $tempDemoFiles = New-Object System.Collections.Generic.List[string]
    Enable-MetamodGameInfo
    try {
        $batchSrcMap = if ($jobs.Count -gt 0 -and $jobs[0].dirMeta.PSObject.Properties['sourceMap']) { [string]$jobs[0].dirMeta.sourceMap } else { '' }
        $bootMap = if ($batchSrcMap -eq 'de_anubis') { 'de_ancient' } else { 'de_anubis' }
        $mapArg = Get-Cs2MapLaunchArg $sharedMap $bootMap
        $args = "-dedicated -insecure -console -netconport $port +game_type 0 +game_mode 1 +mp_autokick 0 +sv_reliableavatardata 1 +tv_enable 1 +tv_snapshotrate 64 +tv_delay 0 +tv_record_immediate 1 +demo_writefullupdate_rate 5 +sv_lan 1 +sv_hibernate_when_empty 0 +bot_join_after_player 0 +bot_quota_mode normal +bot_quota 10 +mp_autoteambalance 0 +mp_limitteams 0 +mp_warmuptime 0 +mp_warmuptime_all_players_connected 0 +mp_round_restart_delay 4 +mp_maxrounds 99 +mp_halftime 0 $mapArg"
        $effBatchTs = if ($NoFastTimescale) { 1.0 } else { [math]::Max(1.0, [math]::Min(6.0, [double]$RecordTimescale)) }
        Write-Output "Starting CS2 dedicated CSTV batch recorder (map=$sharedMap rounds=$($jobs.Count) timescale=${effBatchTs}x port=$port)..."
        $proc = Start-Process -FilePath $script:Cs2ExePath -ArgumentList $args -PassThru -WindowStyle Hidden

        $readyDeadline = (Get-Date).AddSeconds(60)
        $readyMarker = '__CSD_BATCH_READY_' + [guid]::NewGuid().ToString('N').Substring(0, 8) + '__'
        $ready = $false
        while ((Get-Date) -lt $readyDeadline) {
            if ($proc.HasExited) { throw "cs2.exe -dedicated exited early (code $($proc.ExitCode))" }
            if (-not $client) {
                try {
                    $c = New-Object System.Net.Sockets.TcpClient
                    $ar = $c.BeginConnect('127.0.0.1', $port, $null, $null)
                    if ($ar.AsyncWaitHandle.WaitOne(400, $false)) {
                        $c.EndConnect($ar); $c.NoDelay = $true; $client = $c; $stream = $c.GetStream()
                    } else { $c.Dispose() }
                } catch { if ($c) { try { $c.Dispose() } catch {} } }
            }
            if ($stream) {
                $ping = [Text.Encoding]::UTF8.GetBytes("echo $readyMarker`r`n")
                $stream.Write($ping, 0, $ping.Length); $stream.Flush()
                Start-Sleep -Milliseconds 300
                $probe = Read-NetConAvailable $stream
                if ($probe.IndexOf($readyMarker, [StringComparison]::Ordinal) -ge 0) {
                    $ready = $true; break
                }
            }
            Start-Sleep -Milliseconds 400
        }
        if (-not $ready) { throw 'Timed out waiting for CS2 NetCon readiness.' }

        $wsState = @{ liveMap = '' }
        Ensure-WorkshopMapLoadedOnNetCon $proc $stream $sharedMap $bootMap $wsState
        $liveServerMap = [string]$wsState['liveMap']

        [void](Send-NetConCommand $stream 'mp_warmup_end; mp_freezetime 6; bot_quota_mode normal; mp_autoteambalance 0; mp_limitteams 0; bot_quota 10' 1500)
        $botsDeadline = (Get-Date).AddSeconds(30)
        $botsReady = $false
        $lastBotsOut = ''
        $attempt = 0
        while ((Get-Date) -lt $botsDeadline) {
            $attempt++
            if (($attempt % 3) -eq 0) {
                [void](Send-NetConCommand $stream 'mp_warmup_end; bot_quota_mode normal; mp_autoteambalance 0; mp_limitteams 0; bot_quota 10' 400)
            }
            $lastBotsOut = Send-NetConCommand $stream 'dtr_bots' 700
            if ($lastBotsOut -match 'safe replay candidates=10|strict IsBot=10') { $botsReady = $true; break }
            Start-Sleep -Milliseconds 500
        }
        if (-not $botsReady) { throw "Dedicated server did not reach 10 ready bots in 30s. Last dtr_bots: $lastBotsOut" }
        [void](Send-NetConCommand $stream 'mp_warmup_end; sv_reliableavatardata 1' 1200)
        Start-Sleep -Milliseconds 800

        if (-not $NoGroundProbe) {
            Invoke-GroundProbeAndRebakeOnNetCon -Process $proc -Stream $stream -Jobs @($jobs.ToArray()) -MapName $sharedMap -DtrMapName $liveServerMap
        }
        if (-not [string]::IsNullOrWhiteSpace($liveServerMap) -and $liveServerMap -ne $sharedMap) {
            foreach ($job in $jobs) {
                Sync-DtrMapNameToLiveServer $job.stagedDtr $liveServerMap
            }
        }

        for ($idx = 0; $idx -lt $jobs.Count; $idx++) {
            $job = $jobs[$idx]
            $rRound = [int]$job.round
            $isLast = ($idx -eq ($jobs.Count - 1))
            Write-Output "Batch ($($idx + 1)/$($jobs.Count)): recording round $rRound (est=$($job.durationSec)s)..."
            Invoke-RecordRoundOnNetCon `
                -Process $proc `
                -Stream $stream `
                -StagedDir $job.stagedDir `
                -StagedDtr $job.stagedDtr `
                -RoundNum $rRound `
                -DurationSec $job.durationSec `
                -ExpectedKills $job.dirMeta.kills.Count `
                -FinalOut $job.finalOut `
                -Prefix "cs2rec_b${idx}" `
                -ClearAfter $isLast `
                -TempDemoFiles $tempDemoFiles
        }

        try {
            $quitBytes = [Text.Encoding]::UTF8.GetBytes("quit`r`n")
            $stream.Write($quitBytes, 0, $quitBytes.Length); $stream.Flush()
        } catch {}
        $exitDeadline = (Get-Date).AddSeconds(6)
        while ((Get-Date) -lt $exitDeadline -and -not $proc.HasExited) {
            Start-Sleep -Milliseconds 200
        }
    } finally {
        if ($client) { try { $client.Close(); $client.Dispose() } catch {} }
        if ($proc -and -not $proc.HasExited) {
            Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
            Start-Sleep -Milliseconds 800
        }
        foreach ($rem in @(Get-Process -Name 'cs2' -ErrorAction SilentlyContinue)) {
            Stop-Process -Id $rem.Id -Force -ErrorAction SilentlyContinue
        }
        foreach ($tmpDem in $tempDemoFiles) {
            Remove-Item -LiteralPath $tmpDem -Force -ErrorAction SilentlyContinue
        }
        Disable-MetamodGameInfo
    }
}

switch ($Action) {
    'status'         { Show-EnvStatus }
    'install'        { Install-Cs2ReplayPlugins }
    'update-plugins' { Install-Cs2ReplayPlugins -Latest; Build-HighlightDirector; Disable-MetamodGameInfo; Show-EnvStatus }
    'enable'         { Assert-Cs2NotRunning; Enable-MetamodGameInfo }
    'disable'        { Assert-Cs2NotRunning; Disable-MetamodGameInfo }
    'launch'         { Invoke-LaunchListenReplay }
    'smoke-test'     { Invoke-SmokeTest }
    'build-director' { Build-HighlightDirector }
    'record-demo'    { Invoke-RecordDemo }
    'record-batch'   { Invoke-RecordDemoBatch }
}
