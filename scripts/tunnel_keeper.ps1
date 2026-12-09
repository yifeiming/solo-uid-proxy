# Persistent OpenSSH StreamLocal reverse tunnel keeper with single-instance Mutex,
# stale socket cleanup, and automatic backoff reconnect.

param(
    [Parameter(Mandatory=$true)][string]$TaskTag,
    [Parameter(Mandatory=$true)][string]$HostIp,
    [Parameter(Mandatory=$true)][string]$RemoteUser,
    [int]$SshPort = 22,
    [Parameter(Mandatory=$true)][string]$RemoteSocket,
    [Parameter(Mandatory=$true)][int]$WindowsListenerPort,
    [int]$RetrySeconds = 10
)

$ErrorActionPreference = "Continue"

# Single-instance guard per TaskTag (prevents duplicate reconnect loops)
$mutexName = "Global\ResearchMobileTunnel_$TaskTag"
$createdNew = $false
$mutex = New-Object System.Threading.Mutex($true, $mutexName, [ref]$createdNew)
if (-not $createdNew) {
    exit 0
}

$logDir = Join-Path $HOME ".research-mobile\logs"
New-Item -ItemType Directory -Path $logDir -Force | Out-Null
$logFile = Join-Path $logDir "tunnel-$TaskTag.log"

function Write-Log([string]$msg) {
    $ts = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    Add-Content -Path $logFile -Value "[$ts] $msg" -Encoding UTF8
}

Write-Log "Keeper started for ${RemoteUser}@${HostIp}:${SshPort} (${RemoteSocket} -> 127.0.0.1:${WindowsListenerPort})"

try {
    while ($true) {
        # Wait until local Windows Clash listener and remote SSH port are reachable
        $localOk = $false
        try {
            $c1 = New-Object System.Net.Sockets.TcpClient
            $ar1 = $c1.BeginConnect("127.0.0.1", $WindowsListenerPort, $null, $null)
            $localOk = $ar1.AsyncWaitHandle.WaitOne(2000, $false) -and $c1.Connected
            $c1.Close()
        } catch {}

        $remoteOk = $false
        if ($localOk) {
            try {
                $c2 = New-Object System.Net.Sockets.TcpClient
                $ar2 = $c2.BeginConnect($HostIp, $SshPort, $null, $null)
                $remoteOk = $ar2.AsyncWaitHandle.WaitOne(3000, $false) -and $c2.Connected
                $c2.Close()
            } catch {}
        }

        if (-not $localOk -or -not $remoteOk) {
            Start-Sleep -Seconds $RetrySeconds
            continue
        }

        # Clean up stale socket only if no active listener holds it
        & ssh -F NUL -o BatchMode=yes -o ConnectTimeout=5 -p $SshPort "${RemoteUser}@${HostIp}" `
            "if [ -S '${RemoteSocket}' ] && ! ss -lx 2>/dev/null | grep -Fq '${RemoteSocket}'; then rm -f '${RemoteSocket}'; fi" 2>$null

        Write-Log "Connecting SSH StreamLocal tunnel..."
        & ssh -NT -F NUL -p $SshPort `
            -o BatchMode=yes `
            -o ExitOnForwardFailure=yes `
            -o ConnectTimeout=10 `
            -o ServerAliveInterval=30 `
            -o ServerAliveCountMax=3 `
            -R "${RemoteSocket}:127.0.0.1:${WindowsListenerPort}" `
            "${RemoteUser}@${HostIp}" 2>> $logFile

        Write-Log "SSH tunnel exited (code=$LASTEXITCODE). Retrying in ${RetrySeconds}s..."
        Start-Sleep -Seconds $RetrySeconds
    }
} finally {
    $mutex.ReleaseMutex() | Out-Null
    $mutex.Dispose()
}
