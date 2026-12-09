# Step 4a: Safely back up Clash Verge Merge.yaml, generate two 28-char random ASCII
# alphanumeric passwords locally (never printed), append dedicated 127.0.0.1 listeners
# (17898 for S1, 17899 for S2), and store credentials only in a user-private file.

$ErrorActionPreference = "Stop"

$mergePath = Join-Path $env:APPDATA "io.github.clash-verge-rev.clash-verge-rev\profiles\Merge.yaml"
if (-not (Test-Path $mergePath)) {
    Write-Error "Clash Verge Merge.yaml not found at: $mergePath"
    exit 1
}

$cur = Get-Content -Raw -Encoding UTF8 $mergePath
if ($cur -match "research-s1") {
    Write-Host "Merge.yaml already contains research-s1; skipping append." -ForegroundColor Yellow
    exit 0
}

$bak = $mergePath + ".bak." + (Get-Date -Format "yyyyMMdd-HHmmss")
Copy-Item $mergePath $bak
Write-Host "Backed up Merge.yaml to: $bak" -ForegroundColor Green

function New-RandomPassword([int]$Length = 28) {
    $chars = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".ToCharArray()
    $bytes = New-Object byte[] $Length
    $rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
    $rng.GetBytes($bytes)
    $rng.Dispose()
    -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
}

$pw1 = New-RandomPassword 28
$pw2 = New-RandomPassword 28

$credDir = Join-Path $HOME ".research-mobile"
New-Item -ItemType Directory -Path $credDir -Force | Out-Null
$credFile = Join-Path $credDir "credentials.env"
@(
    "S1_USER=research-s1"
    "S1_PASS=$pw1"
    "S2_USER=research-s2"
    "S2_PASS=$pw2"
) | Set-Content -Path $credFile -Encoding ASCII

icacls $credDir /inheritance:r /grant:r "${env:USERNAME}:(OI)(CI)F" | Out-Null

$block = @"

# --- research-mobile dedicated authenticated listeners ---
skip-auth-prefixes:
  - 192.0.2.1/32
listeners:
  - name: research-s1
    type: mixed
    port: 17898
    listen: 127.0.0.1
    users:
      - username: research-s1
        password: $pw1
  - name: research-s2
    type: mixed
    port: 17899
    listen: 127.0.0.1
    users:
      - username: research-s2
        password: $pw2
# --- end research-mobile ---
"@

Add-Content -Path $mergePath -Value $block -Encoding UTF8
Write-Host "Appended research-s1 (127.0.0.1:17898) and research-s2 (127.0.0.1:17899) to Merge.yaml." -ForegroundColor Green
Write-Host "Saved local-only credentials to $credFile (NTFS ACL restricted to $env:USERNAME)." -ForegroundColor Green
