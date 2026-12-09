# Step 6b: Start dedicated OpenSSH StreamLocal reverse tunnel for S1
# Maps remote /run/research-mobile-1001/proxy.sock -> Windows 127.0.0.1:17898
# Uses ClearAllForwardings=yes to avoid colliding with any legacy RemoteForward in ~/.ssh/config.

param(
    [Parameter(Mandatory=$true)][string]$HostIp,
    [Parameter(Mandatory=$true)][string]$RemoteUser,
    [int]$SshPort = 22,
    [Parameter(Mandatory=$true)][string]$RemoteSocket,
    [int]$WindowsListenerPort = 17898
)

$ErrorActionPreference = "Stop"

Write-Host "Cleaning up any stale socket (only if no listener holds it)..." -ForegroundColor Cyan
ssh -o BatchMode=yes -o ClearAllForwardings=yes -p $SshPort "${RemoteUser}@${HostIp}" `
    "if [ -S '${RemoteSocket}' ] && ! ss -lx 2>/dev/null | grep -Fq '${RemoteSocket}'; then rm -f '${RemoteSocket}'; fi"

Write-Host "Starting SSH StreamLocal reverse tunnel: ${RemoteSocket} -> 127.0.0.1:${WindowsListenerPort}" -ForegroundColor Green
Write-Host "Keep this window open while using S1 mobile proxy. Press Ctrl+C to stop." -ForegroundColor Yellow

ssh -NT -F NUL -p $SshPort `
    -o ExitOnForwardFailure=yes `
    -o ServerAliveInterval=30 `
    -o ServerAliveCountMax=3 `
    -R "${RemoteSocket}:127.0.0.1:${WindowsListenerPort}" `
    "${RemoteUser}@${HostIp}"
