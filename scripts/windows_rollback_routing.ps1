# Requires: Run in Administrator PowerShell
# Rollback Step 2 Windows routing changes.

param(
    [string]$Campus = "以太网",
    [Parameter(Mandatory=$true)][string]$Server1
)

$ErrorActionPreference = "Continue"

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Error "Please run this script in an Administrator PowerShell window."
    exit 1
}

Remove-NetRoute -DestinationPrefix "$Server1/32" -InterfaceAlias $Campus -Confirm:$false -ErrorAction SilentlyContinue
Set-NetIPInterface -InterfaceAlias $Campus -AddressFamily IPv4 -IgnoreDefaultRoutes Disabled
Set-NetIPInterface -InterfaceAlias $Campus -AddressFamily IPv6 -IgnoreDefaultRoutes Disabled -ErrorAction SilentlyContinue
Write-Host "Rolled back host route for $Server1/32 and re-enabled default routes on $Campus." -ForegroundColor Green
Write-Host "If needed, run 'ipconfig /renew' or replug Ethernet to restore DHCP default gateway." -ForegroundColor Yellow
