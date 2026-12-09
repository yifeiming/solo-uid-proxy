# Register (or remove) a Windows Scheduled Task that runs tunnel_keeper.ps1
# silently at user logon (runs as current user, using current user's SSH keys).

param(
    [Parameter(Mandatory=$true)][string]$TaskTag,
    [string]$HostIp,
    [string]$RemoteUser,
    [int]$SshPort = 22,
    [string]$RemoteSocket,
    [int]$WindowsListenerPort = 17898,
    [switch]$Uninstall
)

$ErrorActionPreference = "Stop"
$taskName = "ResearchMobile-Tunnel-$TaskTag"

if ($Uninstall) {
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host "Removed Scheduled Task: $taskName" -ForegroundColor Yellow
    exit 0
}

if (-not $HostIp -or -not $RemoteUser -or -not $RemoteSocket) {
    Write-Error "HostIp, RemoteUser, and RemoteSocket are required when installing."
    exit 1
}

$keeperPath = Join-Path $PSScriptRoot "tunnel_keeper.ps1"
if (-not (Test-Path $keeperPath)) {
    Write-Error "tunnel_keeper.ps1 not found at: $keeperPath"
    exit 1
}

$argList = "-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File `"$keeperPath`" " +
    "-TaskTag `"$TaskTag`" -HostIp `"$HostIp`" -RemoteUser `"$RemoteUser`" " +
    "-SshPort $SshPort -RemoteSocket `"$RemoteSocket`" -WindowsListenerPort $WindowsListenerPort"

$action = New-ScheduledTaskAction -Execute "powershell.exe" -Argument $argList
$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -MultipleInstances IgnoreNew `
    -RestartCount 3 `
    -RestartInterval (New-TimeSpan -Minutes 1)

Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName $taskName
Write-Host "Registered and started Scheduled Task: $taskName (runs hidden at logon, logs in ~/.research-mobile/logs/)" -ForegroundColor Green
