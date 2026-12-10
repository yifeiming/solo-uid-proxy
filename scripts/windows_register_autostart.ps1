# Register (or remove) a Windows Scheduled Task that runs tunnel_keeper.ps1
# completely invisibly (zero black console window via wscript.exe + launch_hidden.vbs)
# at user logon AND with a 5-minute silent watchdog for sleep/wake self-healing.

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
    Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
    Get-CimInstance Win32_Process | Where-Object {
        $_.ProcessId -ne $PID -and $_.CommandLine -like "*tunnel_keeper.ps1*" -and $_.CommandLine -like "*-TaskTag*$TaskTag*"
    } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
    Write-Host "Removed Scheduled Task: $taskName" -ForegroundColor Yellow
    exit 0
}

if (-not $HostIp -or -not $RemoteUser -or -not $RemoteSocket) {
    Write-Error "HostIp, RemoteUser, and RemoteSocket are required when installing."
    exit 1
}

$keeperPath = Join-Path $PSScriptRoot "tunnel_keeper.ps1"
$vbsPath = Join-Path $PSScriptRoot "launch_hidden.vbs"
if (-not (Test-Path $keeperPath) -or -not (Test-Path $vbsPath)) {
    Write-Error "Required scripts not found in: $PSScriptRoot"
    exit 1
}

# Stop any previously visible tunnel_keeper instance for this tag before re-registering
Stop-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
Get-CimInstance Win32_Process | Where-Object {
    $_.ProcessId -ne $PID -and $_.CommandLine -like "*tunnel_keeper.ps1*" -and $_.CommandLine -like "*-TaskTag*$TaskTag*"
} | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }

$argList = "//B //Nologo `"$vbsPath`" -File `"$keeperPath`" " +
    "-TaskTag `"$TaskTag`" -HostIp `"$HostIp`" -RemoteUser `"$RemoteUser`" " +
    "-SshPort $SshPort -RemoteSocket `"$RemoteSocket`" -WindowsListenerPort $WindowsListenerPort"

$action = New-ScheduledTaskAction -Execute "wscript.exe" -Argument $argList
$triggerLogon = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME
$triggerWatchdog = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) `
    -RepetitionInterval (New-TimeSpan -Minutes 5) `
    -RepetitionDuration (New-TimeSpan -Days 3650)

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -MultipleInstances IgnoreNew `
    -StartWhenAvailable

Register-ScheduledTask -TaskName $taskName -Action $action `
    -Trigger @($triggerLogon, $triggerWatchdog) -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName $taskName
Write-Host "Registered and started HIDDEN Scheduled Task: $taskName (zero console window + 5-min watchdog)" -ForegroundColor Green
