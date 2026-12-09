# Requires: Run in Administrator PowerShell
# Step 2: Backup Windows network baseline, add S1 host route via campus Ethernet,
# verify SSH reachability, and disable default routes on campus Ethernet.

param(
    [string]$Campus = "以太网",
    [Parameter(Mandatory=$true)][string]$CampusGW,
    [Parameter(Mandatory=$true)][string]$Server1
)

$ErrorActionPreference = "Stop"

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Error "Please run this script in an Administrator PowerShell window."
    exit 1
}

Write-Host "=== 1. Backing up current Windows network state ===" -ForegroundColor Cyan
$backup = Join-Path $HOME ("ResearchMobile-backup-" + (Get-Date -Format yyyyMMdd-HHmmss))
New-Item -ItemType Directory -Path $backup -Force | Out-Null
Get-NetIPInterface | Export-Clixml (Join-Path $backup "interfaces.xml")
Get-NetIPConfiguration | Export-Clixml (Join-Path $backup "ipconfig.xml")
Get-NetRoute | Export-Clixml (Join-Path $backup "routes.xml")
Get-DnsClientServerAddress | Export-Clixml (Join-Path $backup "dns.xml")
Get-NetFirewallProfile | Export-Clixml (Join-Path $backup "firewall-profiles.xml")
Write-Host "Backup saved to: $backup" -ForegroundColor Green

Write-Host "`n=== 2. Adding temporary (ActiveStore) host route for $Server1/32 via $Campus ($CampusGW) ===" -ForegroundColor Cyan
$existing = Get-NetRoute -DestinationPrefix "$Server1/32" -InterfaceAlias $Campus -ErrorAction SilentlyContinue
if (-not $existing) {
    New-NetRoute -DestinationPrefix "$Server1/32" -InterfaceAlias $Campus -NextHop $CampusGW -RouteMetric 5 -PolicyStore ActiveStore | Out-Null
    Write-Host "Added ActiveStore route: $Server1/32 -> $CampusGW ($Campus)" -ForegroundColor Green
} else {
    Write-Host "Route $Server1/32 via $Campus already exists." -ForegroundColor Yellow
}

Write-Host "`n=== 3. Verifying route and TCP 22 reachability to $Server1 ===" -ForegroundColor Cyan
Find-NetRoute -RemoteIPAddress $Server1 | Select-Object InterfaceAlias, DestinationPrefix, NextHop, RouteMetric | Format-Table -AutoSize
$tnc = Test-NetConnection -ComputerName $Server1 -Port 22 -InformationLevel Detailed
$tnc | Select-Object ComputerName, RemoteAddress, RemotePort, InterfaceAlias, SourceAddress, TcpTestSucceeded | Format-List

if (-not $tnc.TcpTestSucceeded -or $tnc.InterfaceAlias -ne $Campus) {
    Write-Error "Verification failed: expected TcpTestSucceeded=True via '$Campus'. Not modifying default routes."
    exit 1
}

Write-Host "`n=== 4. Disabling default routes on campus interface ($Campus) ===" -ForegroundColor Cyan
Set-NetIPInterface -InterfaceAlias $Campus -AddressFamily IPv4 -IgnoreDefaultRoutes Enabled
Set-NetIPInterface -InterfaceAlias $Campus -AddressFamily IPv6 -IgnoreDefaultRoutes Enabled -ErrorAction SilentlyContinue

$campusDefaultRoutes = Get-NetRoute -InterfaceAlias $Campus -ErrorAction SilentlyContinue |
    Where-Object { $_.DestinationPrefix -in @("0.0.0.0/0", "::/0") }
if ($campusDefaultRoutes) {
    $campusDefaultRoutes | Remove-NetRoute -Confirm:$false
    Write-Host "Removed existing default route(s) on $Campus." -ForegroundColor Green
}

Write-Host "`n=== 5. Final route check (S1 -> Campus, Public -> Mobile/Clash) ===" -ForegroundColor Cyan
Write-Host "--- Route to $Server1 ---"
Find-NetRoute -RemoteIPAddress $Server1 | Select-Object InterfaceAlias, DestinationPrefix, NextHop, RouteMetric | Format-Table -AutoSize
Write-Host "--- Route to 1.1.1.1 (local lookup only) ---"
Find-NetRoute -RemoteIPAddress "1.1.1.1" | Select-Object InterfaceAlias, DestinationPrefix, NextHop, RouteMetric | Format-Table -AutoSize
Write-Host "Step 2 complete! Note: $Server1/32 is in ActiveStore (temporary until reboot) for safe piloting." -ForegroundColor Green
