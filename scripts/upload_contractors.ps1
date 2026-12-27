# Upload the shared contractor list to the First Sign lead server.
#
# 1) copy server\contractors.example.json contractors.json
# 2) edit contractors.json (real contractors; it's gitignored)
# 3) .\scripts\upload_contractors.ps1
#    or read the list back:  .\scripts\upload_contractors.ps1 -Show
#
# The server address comes from LEAD_ROUTER_URL in formspree.env.json. The
# admin password (the worker's ADMIN_TOKEN secret) is asked for each time and
# is never saved. Docs: docs/LEAD_ROUTER_SETUP.md

param(
  [string]$File = "contractors.json",
  [switch]$Show
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

$envFile = Join-Path $root "formspree.env.json"
if (-not (Test-Path $envFile)) {
  throw "Missing formspree.env.json. Copy formspree.env.example.json and set LEAD_ROUTER_URL."
}
$config = Get-Content $envFile -Raw | ConvertFrom-Json
$base = "$($config.LEAD_ROUTER_URL)".Trim().TrimEnd("/")
if ($base -match "/leads$") { $base = $base.Substring(0, $base.Length - 6) }
if ($base -notmatch "^https://" -or $base -match "<") {
  throw "Set LEAD_ROUTER_URL in formspree.env.json to your worker's https address first."
}
$url = "$base/contractors"

$secure = Read-Host "Admin password (the worker's ADMIN_TOKEN)" -AsSecureString
$token = [System.Net.NetworkCredential]::new("", $secure).Password
$headers = @{ Authorization = "Bearer $token" }

if ($Show) {
  $result = Invoke-RestMethod -Method Get -Uri $url -Headers $headers
  $result.contractors | Format-Table id, companyName, name, email, isActive,
    registrationNumber, registrationCheckedOn, insuranceValidUntil, googlePlaceId,
    @{ Label = "trades"; Expression = { $_.trades -join ", " } },
    @{ Label = "serviceAreas"; Expression = { $_.serviceAreas -join ", " } } -AutoSize
  exit 0
}

$path = Join-Path $root $File
if (-not (Test-Path $path)) {
  throw "Missing $File. Copy server\contractors.example.json to $File and edit it."
}
$body = Get-Content $path -Raw -Encoding UTF8
# Check it parses before sending.
$null = $body | ConvertFrom-Json

try {
  $result = Invoke-RestMethod -Method Put -Uri $url -Headers $headers `
    -ContentType "application/json; charset=utf-8" `
    -Body ([System.Text.Encoding]::UTF8.GetBytes($body))
  Write-Host "Saved $($result.saved) contractors ($($result.active) active)." -ForegroundColor Green
  foreach ($line in $result.area_warnings) {
    Write-Host "  Fix this area: $line" -ForegroundColor Yellow
  }
  foreach ($line in $result.no_leads_yet) {
    Write-Host "  Gets no leads yet: $line" -ForegroundColor Yellow
  }
} catch {
  $detail = $_.ErrorDetails.Message
  if ($detail) { Write-Host $detail -ForegroundColor Yellow }
  throw
}
