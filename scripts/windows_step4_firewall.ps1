# Requires: Run in Administrator PowerShell
# Step 4: Verify Clash Verge authenticated listeners (17898/17899 on 127.0.0.1 only)
# and block the proxy core executable from outbound traffic on campus Ethernet.

param(
    [string]$Campus = "以太网 3",
    [int[]]$Ports = @(7897, 17898, 17899)
)

$ErrorActionPreference = "Stop"

if (-not ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    Write-Error "Please run this script in an Administrator PowerShell window."
    exit 1
}

Write-Host "=== 1. Checking Clash/Mihomo listening sockets ===" -ForegroundColor Cyan
$listeners = Get-NetTCPConnection -State Listen -ErrorAction SilentlyContinue |
    Where-Object { $_.LocalPort -in $Ports }

if (-not $listeners) {
    Write-Error "No listening sockets found on ports $($Ports -join ', ')."
    exit 1
}

$listeners | ForEach-Object {
    $p = Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue
    [PSCustomObject]@{
        LocalAddress = $_.LocalAddress
        LocalPort    = $_.LocalPort
        PID          = $_.OwningProcess
        ProcessName  = $p.ProcessName
        Path         = $p.Path
    }
} | Format-Table -AutoSize

$nonLoopback = $listeners | Where-Object { $_.LocalAddress -notin @("127.0.0.1", "::1") -and $_.LocalPort -in @(17898, 17899) }
if ($nonLoopback) {
    Write-Error "SECURITY STOP: Dedicated listener 17898/17899 is NOT bound exclusively to 127.0.0.1! Fix Clash config immediately."
    exit 1
}

$s1Listener = $listeners | Where-Object { $_.LocalPort -eq 17898 } | Select-Object -First 1
if (-not $s1Listener) {
    Write-Error "Port 17898 is not listening yet. Please apply Clash Verge listener merge first."
    exit 1
}

$engine = (Get-Process -Id $s1Listener.OwningProcess).Path
if (-not $engine) {
    Write-Error "Could not resolve executable path for PID $($s1Listener.OwningProcess)."
    exit 1
}

Write-Host "`n=== 2. Creating outbound firewall block for proxy core on '$Campus' ===" -ForegroundColor Cyan
Write-Host "Proxy core binary: $engine"
$ruleName = "ResearchMobile-Block-Core-Campus"
Remove-NetFirewallRule -Name $ruleName -ErrorAction SilentlyContinue
New-NetFirewallRule -Name $ruleName `
    -DisplayName "Research mobile: block proxy core on campus Ethernet" `
    -Program $engine -InterfaceAlias $Campus -Direction Outbound -Action Block -Profile Any | Out-Null

Get-NetFirewallRule -Name $ruleName | Select-Object Name, DisplayName, Enabled, Direction, Action | Format-List

Write-Host "`n=== 3. Testing unauthenticated & wrong-password rejection on 127.0.0.1:17898 ===" -ForegroundColor Cyan
$codeNoAuth = & curl.exe --noproxy "not-a-real-host.invalid" --proxy http://127.0.0.1:17898 --max-time 8 -s -o NUL -w "%{http_code}" https://example.com
$codeBadAuth = & curl.exe --noproxy "not-a-real-host.invalid" --proxy http://127.0.0.1:17898 --proxy-user "dummy:invalid" --max-time 8 -s -o NUL -w "%{http_code}" https://example.com
Write-Host "No-auth HTTP code : $codeNoAuth (expect 407 or 000)"
Write-Host "Bad-auth HTTP code: $codeBadAuth (expect 407 or 000)"

if ($codeNoAuth -eq "200" -or $codeBadAuth -eq "200") {
    Write-Error "SECURITY STOP: Proxy listener 17898 accepted unauthenticated or wrong-password request! Check skip-auth-prefixes in Clash Verge."
    exit 1
}
Write-Host "Step 4 verification passed!" -ForegroundColor Green
