# Step 6a: Securely provision ~/.config/research-mobile/proxy.env (0600) on S1
# directly from local user-private credentials.env without printing secrets.

param(
    [Parameter(Mandatory=$true)][string]$HostIp,
    [Parameter(Mandatory=$true)][string]$RemoteUser,
    [ValidateSet("S1","S2")][string]$Slot = "S1",
    [int]$LocalProxyPort = 17897
)

$ErrorActionPreference = "Stop"

$credFile = Join-Path $HOME ".research-mobile\credentials.env"
if (-not (Test-Path $credFile)) {
    Write-Error "Credentials file not found: $credFile"
    exit 1
}

$creds = @{}
Get-Content $credFile | ForEach-Object {
    if ($_ -match '^([^=]+)=(.*)$') { $creds[$matches[1]] = $matches[2] }
}

$user = $creds["${Slot}_USER"]
$pass = $creds["${Slot}_PASS"]
if (-not $user -or -not ($pass -match '^[A-Za-z0-9]{24,}$')) {
    Write-Error "Invalid ${Slot} credential format in $credFile"
    exit 1
}

$envContent = @"
export http_proxy='http://${user}:${pass}@127.0.0.1:${LocalProxyPort}'
export https_proxy="`$http_proxy"
export HTTP_PROXY="`$http_proxy"
export HTTPS_PROXY="`$https_proxy"
unset all_proxy ALL_PROXY
export no_proxy="localhost,127.0.0.1,::1,172.16.0.0/12,10.0.0.0/8,192.168.0.0/16"
export NO_PROXY="`$no_proxy"
"@ -replace "`r`n", "`n"

$remoteCmd = "umask 077 && install -d -m 0700 ~/.config/research-mobile && cat > ~/.config/research-mobile/proxy.env && chmod 0600 ~/.config/research-mobile/proxy.env && stat -c '%A %a %U %G %n' ~/.config/research-mobile ~/.config/research-mobile/proxy.env"

$envContent | ssh -o BatchMode=yes -o ClearAllForwardings=yes "${RemoteUser}@${HostIp}" $remoteCmd
if ($LASTEXITCODE -ne 0) {
    Write-Error "Failed to write proxy.env on S1."
    exit 1
}
Write-Host "Successfully provisioned ~/.config/research-mobile/proxy.env on S1 (0600)." -ForegroundColor Green
