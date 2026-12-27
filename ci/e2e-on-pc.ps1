<#
.SYNOPSIS
    Job `e2e` of the GitLab pipeline, on the PC runner (tag among-us-pc, CLAUDE.md §11.6): runs the
    end-to-end test (GLMod.TestHarness/run-e2e.ps1) of the checked-out branch on the local game.

.DESCRIPTION
    1. Refuses to start when Among Us is running (somebody is playing on the PC): retry the job later.
    2. Checks that the Steam install has the GameVersion of the branch. The PC is a VM started for the job
       (woken by the homelab, off the rest of the time), so Steam may still have to download the game
       update: asks Steam for it and waits, 30 minutes at most. Fails at once when Steam is already ahead
       of the branch (waiting would not help).
    3. Brings the dev copy (the "Among Us" folder with BepInEx, never the Steam install) to that version by
       copying the game files from the Steam install, and lets BepInEx regenerate its interop once.
       A change of 32/64-bit needs another BepInEx build: manual case, the job stops and says so.
    4. Links the dev copy as "Among Us" in the checkout and runs the Session then the Movement scenario.
       The GLMod.dll of the dev copy is put back at the end, so the PC keeps the player's version.

    Runner environment (config.toml, set by ci/install-pc-runner.ps1):
      GLMOD_AMONG_US_DIR        dev copy of the game, with BepInEx
      GLMOD_STEAM_AMONG_US_DIR  Steam install of the game (source of the game files)
#>
$ErrorActionPreference = 'Stop'

$repo = Split-Path $PSScriptRoot -Parent
$devDir = $env:GLMOD_AMONG_US_DIR
$steamDir = $env:GLMOD_STEAM_AMONG_US_DIR
if (-not $devDir -or -not (Test-Path (Join-Path $devDir 'Among Us.exe'))) { throw "GLMOD_AMONG_US_DIR is not a game folder: '$devDir'" }
if (-not $steamDir -or -not (Test-Path (Join-Path $steamDir 'Among Us.exe'))) { throw "GLMOD_STEAM_AMONG_US_DIR is not a game folder: '$steamDir'" }

function Write-Step($text) { Write-Host "==> $text" -ForegroundColor Cyan }

# Game version (e.g. 2026.9.29) as written in globalgamemanagers; the Unity version (2022.3.44f1) has an "f".
function Get-GameVersion($dir) {
    $bytes = [IO.File]::ReadAllBytes((Join-Path $dir 'Among Us_Data\globalgamemanagers'))
    $text = [Text.Encoding]::GetEncoding(28591).GetString($bytes)
    $versions = [regex]::Matches($text, '(?<![\d.])(20\d\d\.\d{1,2}\.\d{1,2})(?![\d.f])') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
    if (@($versions).Count -ne 1) { throw "Cannot read the game version of $dir (found: $($versions -join ', '))" }
    return $versions
}

# 'x86' or 'x64' from the PE header (machine field).
function Get-Bitness($file) {
    $bytes = [IO.File]::ReadAllBytes($file)
    $pe = [BitConverter]::ToInt32($bytes, 0x3C)
    switch ([BitConverter]::ToUInt16($bytes, $pe + 4)) { 0x14c { 'x86' } 0x8664 { 'x64' } default { 'unknown' } }
}

# True when Steam has finished with the game (StateFlags 4 = fully installed, nothing to update or validate).
function Test-SteamIdle($dir) {
    $manifest = Join-Path (Split-Path (Split-Path $dir -Parent) -Parent) 'appmanifest_945360.acf'
    if (-not (Test-Path $manifest)) { return $true }   # not a Steam library: nothing to wait for
    return [regex]::Match((Get-Content $manifest -Raw), '"StateFlags"\s+"(\d+)"').Groups[1].Value -eq '4'
}

# Waits until the Steam install has the version $wanted, and returns the version it has in the end.
function Wait-SteamUpdate($dir, $wanted, $minutes) {
    $version = Get-GameVersion $dir
    if ([version]$version -ge [version]$wanted) { return $version }
    Write-Step "Steam install $version, $wanted wanted: asking Steam for the update ($minutes min at most)"
    # Validating makes Steam download a pending update now (it may otherwise plan it for later), and starts Steam when needed.
    Start-Process 'steam://validate/945360'
    $deadline = (Get-Date).AddMinutes($minutes)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 15
        # The files are being replaced: an unreadable version only means "not yet"
        try { $version = Get-GameVersion $dir } catch { continue }
        if ([version]$version -ge [version]$wanted -and (Test-SteamIdle $dir)) { break }
    }
    return $version
}

if (Get-Process -Name 'Among Us' -ErrorAction SilentlyContinue) {
    throw 'Among Us is running on the PC (somebody is playing?). Retry the e2e job once the game is closed.'
}

$props = Get-Content (Join-Path $repo 'Directory.Build.props') -Raw
$target = [regex]::Match($props, '<GameVersion>([^<]+)</GameVersion>').Groups[1].Value
$steamVersion = Wait-SteamUpdate $steamDir $target 30
$devVersion = Get-GameVersion $devDir
Write-Step "Branch targets Among Us $target; Steam install $steamVersion; dev copy $devVersion"

if ($steamVersion -ne $target) {
    throw "The Steam install has Among Us $steamVersion, the branch targets $target. Retry once Steam has it (or once the game libraries package has caught up)."
}

$gameBitness = Get-Bitness (Join-Path $steamDir 'Among Us.exe')
$doorstop = Join-Path $devDir 'winhttp.dll'
$bepInExBitness = if (Test-Path $doorstop) { Get-Bitness $doorstop } else { 'missing' }
if ($gameBitness -ne $bepInExBitness) {
    throw "Among Us $steamVersion is $gameBitness and the BepInEx of the dev copy is ${bepInExBitness}: install the $gameBitness BepInEx in $devDir by hand (CLAUDE.md §11.6), then retry."
}

if ($devVersion -ne $target) {
    Write-Step "Copying Among Us $target from the Steam install to the dev copy"
    # No /PURGE: BepInEx, its config and the plugins of the dev copy are not in the Steam install.
    robocopy $steamDir $devDir /E /R:2 /W:2 /NFL /NDL /NJH /NJS /NP | Out-Host
    if ($LASTEXITCODE -ge 8) { throw "robocopy failed ($LASTEXITCODE)" }
    $global:LASTEXITCODE = 0

    # First start on the new game: BepInEx regenerates its interop, which can take minutes, longer than
    # the startup wait of run-e2e.ps1. Started alone here, on the preprod API, until its plugins are loaded.
    Write-Step 'First start of the dev copy (BepInEx interop generation)'
    $log = Join-Path $devDir 'BepInEx\LogOutput.log'
    $startedAt = Get-Date
    $env:GLMOD_API_ENDPOINT = 'https://preprod.goodloss.fr/api'
    $game = Start-Process -FilePath (Join-Path $devDir 'Among Us.exe') -WorkingDirectory $devDir -PassThru
    try {
        $deadline = $startedAt.AddMinutes(15)
        while ($true) {
            Start-Sleep -Seconds 5
            if ($game.HasExited) { throw "The game exited during its first start (see $log)" }
            if ((Test-Path $log) -and (Get-Item $log).LastWriteTime -gt $startedAt -and (Select-String -Path $log -Pattern 'Chainloader startup complete' -Quiet)) { break }
            if ((Get-Date) -gt $deadline) { throw "BepInEx did not finish starting within 15 minutes (see $log)" }
        }
        Write-Step 'Dev copy started on the new version'
    }
    finally {
        if (-not $game.HasExited) { $game | Stop-Process -Force }
        Remove-Item Env:GLMOD_API_ENDPOINT -ErrorAction SilentlyContinue
        Start-Sleep -Seconds 3
    }
}

# run-e2e.ps1 works on "<repo>\Among Us": link the dev copy there.
$link = Join-Path $repo 'Among Us'
if (Test-Path $link) {
    if (-not ((Get-Item $link -Force).Attributes -band [IO.FileAttributes]::ReparsePoint)) { throw "$link is a real folder, not a link: refusing to replace it" }
    (Get-Item $link -Force).Delete()   # removes the link only, never the dev copy
}
New-Item -ItemType Junction -Path $link -Target $devDir | Out-Null

$installed = Join-Path $devDir 'BepInEx\plugins\GLMod.dll'
$backup = Join-Path $env:TEMP "GLMod.dll.before-e2e-$env:CI_JOB_ID"
if (Test-Path $installed) { Copy-Item $installed $backup -Force }

$failed = @()
try {
    $script = Join-Path $repo 'GLMod.TestHarness\run-e2e.ps1'
    foreach ($scenario in 'Session', 'Movement') {
        Write-Step "End-to-end scenario $scenario"
        # One argument array: splatting a one-item array returned by `if` (unrolled to a string) breaks
        # the binding of run-e2e.ps1 ("the value of the argument name is not valid").
        $runArgs = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $script, '-Scenario', $scenario)
        if ($scenario -ne 'Session') { $runArgs += '-NoBuild' }
        & powershell @runArgs
        if ($LASTEXITCODE -ne 0) { $failed += $scenario }
    }
}
finally {
    # Copy then delete: Move-Item -Force refuses to replace the GLMod.dll the run left there.
    if (Test-Path $backup) { Copy-Item $backup $installed -Force; Remove-Item $backup -Force }
    (Get-Item $link -Force).Delete()   # the link only, never the dev copy
}

if ($failed.Count -gt 0) { throw "End-to-end scenario(s) failed: $($failed -join ', ') (outputs in the job artifacts)" }
Write-Step 'End-to-end test passed'
