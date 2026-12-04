<#
.SYNOPSIS
    Installs the GitLab runner of the end-to-end test on the PC with the game (CLAUDE.md §11.6).

.DESCRIPTION
    - Downloads gitlab-runner (pinned version, SHA-256 checked) into -InstallDir.
    - Registers it with the authentication token of a project runner created on GitLab for GLMod
      (tag among-us-pc, protected branches only, untagged jobs refused), shell executor, Windows PowerShell.
    - Starts it at every logon **in the session of the user** (scheduled task, not a Windows service):
      the e2e job opens 4 game windows, which a service (session 0, no desktop) cannot.

    The token is read from -RunnerToken or the GLMOD_RUNNER_TOKEN environment variable; it is written to
    the config.toml of the runner only. Run again to update; -Uninstall removes the task and the folder.

.EXAMPLE
    $env:GLMOD_RUNNER_TOKEN = '<glrt-... token>'; powershell -ExecutionPolicy Bypass -File ci/install-pc-runner.ps1
#>
param(
    [string]$RunnerToken = $env:GLMOD_RUNNER_TOKEN,
    [string]$GitLabUrl = 'https://gitlab.goodloss.fr',
    [string]$InstallDir = (Join-Path $env:LOCALAPPDATA 'GLModRunner'),
    # Short path: the checkouts hold deep NuGet / build folders (Windows path length limit)
    [string]$BuildsDir = (Join-Path $env:USERPROFILE 'glr'),
    [string]$AmongUsDir = (Join-Path (Split-Path $PSScriptRoot -Parent) 'Among Us'),
    [string]$SteamAmongUsDir = '',
    [switch]$Uninstall
)
$ErrorActionPreference = 'Stop'
# The progress bar of Invoke-WebRequest makes Windows PowerShell 5.1 download very slowly
$ProgressPreference = 'SilentlyContinue'

$runnerVersion = 'v19.6.1'   # same version as the Linux runner of gitlab.goodloss.fr
$runnerSha256 = 'b2242c63e58380a630b45e302cb78f702567560f6c9bc0f0e722e8f1f59ff3cf'
$taskName = 'GLMod GitLab runner (e2e)'
$exe = Join-Path $InstallDir 'gitlab-runner.exe'
$config = Join-Path $InstallDir 'config.toml'

# gitlab-runner logs to stderr, which Windows PowerShell turns into errors under 'Stop': run it under
# 'Continue' and judge it by its exit code.
function Invoke-GitLabRunner {
    $previous = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try { & $exe @args 2>&1 | ForEach-Object { "$_" } | Out-Host; return $LASTEXITCODE }
    finally { $ErrorActionPreference = $previous }
}

if ($Uninstall) {
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    Get-Process gitlab-runner -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe } | Stop-Process -Force
    if (Test-Path $exe) { Invoke-GitLabRunner unregister --config $config --all-runners | Out-Null }
    Remove-Item $InstallDir -Recurse -Force -ErrorAction SilentlyContinue
    Write-Host 'Runner removed (delete it on GitLab too: Settings > CI/CD > Runners).'
    return
}

if (-not $RunnerToken) { throw 'No runner token: pass -RunnerToken or set GLMOD_RUNNER_TOKEN (glrt-..., created on GitLab for GLMod).' }
if (-not (Test-Path (Join-Path $AmongUsDir 'Among Us.exe'))) { throw "No game with BepInEx in $AmongUsDir (-AmongUsDir)" }
if (-not (Get-Command git -ErrorAction SilentlyContinue)) { throw 'git is needed by the shell executor' }

if (-not $SteamAmongUsDir) {
    # Steam libraries (libraryfolders.vdf), the first one holding Among Us
    $steam = (Get-ItemProperty 'HKCU:\Software\Valve\Steam' -ErrorAction SilentlyContinue).SteamPath
    $vdf = if ($steam) { Join-Path $steam 'steamapps\libraryfolders.vdf' }
    $libraries = if ($vdf -and (Test-Path $vdf)) { [regex]::Matches((Get-Content $vdf -Raw), '"path"\s+"([^"]+)"') | ForEach-Object { $_.Groups[1].Value -replace '\\\\', '\' } } else { @() }
    $SteamAmongUsDir = $libraries | ForEach-Object { Join-Path $_ 'steamapps\common\Among Us' } | Where-Object { Test-Path (Join-Path $_ 'Among Us.exe') } | Select-Object -First 1
    if (-not $SteamAmongUsDir) { throw 'Among Us not found in the Steam libraries: pass -SteamAmongUsDir' }
}
Write-Host "Dev copy (with BepInEx): $AmongUsDir"
Write-Host "Steam install:           $SteamAmongUsDir"

New-Item -ItemType Directory -Force -Path $InstallDir, $BuildsDir | Out-Null
Get-Process gitlab-runner -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $exe } | Stop-Process -Force

$download = "$exe.download"
Invoke-WebRequest "https://gitlab-runner-downloads.s3.amazonaws.com/$runnerVersion/binaries/gitlab-runner-windows-amd64.exe" -OutFile $download -UseBasicParsing
if ((Get-FileHash $download -Algorithm SHA256).Hash -ne $runnerSha256) { Remove-Item $download; throw 'gitlab-runner download: SHA-256 mismatch' }
Move-Item $download $exe -Force

if (Test-Path $config) { Invoke-GitLabRunner unregister --config $config --all-runners | Out-Null }
$code = Invoke-GitLabRunner register --non-interactive --config $config `
    --url $GitLabUrl --token $RunnerToken `
    --executor shell --shell powershell --builds-dir $BuildsDir `
    --env "GLMOD_AMONG_US_DIR=$AmongUsDir" --env "GLMOD_STEAM_AMONG_US_DIR=$SteamAmongUsDir"
if ($code -ne 0) { throw "gitlab-runner register failed ($code)" }

# At logon, in the session of the user, hidden console, never stopped by the task scheduler.
$action = New-ScheduledTaskAction -Execute 'powershell.exe' -Argument "-NoProfile -WindowStyle Hidden -Command `"& '$exe' run --config '$config' --working-directory '$InstallDir'`""
$trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 1) -MultipleInstances IgnoreNew
Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName $taskName

Write-Host "Runner installed in $InstallDir, started now and at every logon (task '$taskName')."
