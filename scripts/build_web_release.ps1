# Build the public First Sign website into build\web.
#
#   .\scripts\build_web_release.ps1
#
# Anyone can read the files of a public website, so this passes on only the
# settings that are safe to publish (server addresses, never keys), checks
# both servers, and then searches the finished files for keys. Don't upload a
# folder made by a plain "flutter build web --dart-define-from-file=...":
# that one can contain your keys.
#
# Docs: docs/WEB_RELEASE.md

param(
  [switch]$SkipServerCheck
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Set-Location $root

function Stop-Build([string]$Message) {
  Write-Host ""
  Write-Host $Message -ForegroundColor Red
  Write-Host "Nothing to upload yet." -ForegroundColor Red
  exit 1
}

$out = Join-Path $root "build/web"
# A stopped build must not leave an older folder behind to upload by mistake.
if (Test-Path $out) { Remove-Item $out -Recurse -Force }

$envFile = Join-Path $root "formspree.env.json"
if (-not (Test-Path $envFile)) { Stop-Build "Missing formspree.env.json." }
$config = Get-Content $envFile -Raw -Encoding UTF8 | ConvertFrom-Json

function Get-Setting([string]$Name) {
  $p = $config.PSObject.Properties[$Name]
  if ($null -eq $p -or $null -eq $p.Value) { return "" }
  return "$($p.Value)".Trim()
}

$leadUrl = Get-Setting "LEAD_ROUTER_URL"
$reviewUrl = Get-Setting "AI_PHOTO_REVIEW_URL"
$isAddress = '^https://[^\s<>?#@]+$'
if ($leadUrl -notmatch $isAddress) {
  Stop-Build "LEAD_ROUTER_URL in formspree.env.json must be your lead server's https address."
}
if ($reviewUrl -notmatch $isAddress) {
  Stop-Build ("AI_PHOTO_REVIEW_URL in formspree.env.json must be your review server's https address, " +
    "ending in /review. The website can't use GEMINI_API_KEY directly, because visitors could copy it. " +
    "See docs/WEB_RELEASE.md, step 1.")
}
$reviewBase = $reviewUrl.TrimEnd("/")
if ($reviewBase -notmatch '/review$') { $reviewBase = "$reviewBase/review" }

# The only settings that go into the website.
$public = [ordered]@{
  LEAD_ROUTER_URL          = $leadUrl
  AI_PHOTO_REVIEW_URL      = $reviewBase
  AI_PHOTO_REVIEW_PROVIDER = "gemini"
  # Not needed with the lead server; blank keeps the default inbox out.
  QUOTE_TEAM_EMAIL         = ""
}

# --- Is this the version on GitHub? ---
$changed = @(git status --porcelain --untracked-files=no)
if ($changed.Count -gt 0) {
  Write-Host ""
  Write-Host "These files have changes that aren't on GitHub. They would go into the website:" -ForegroundColor Yellow
  $changed | ForEach-Object { Write-Host "  $_" }
  if ((Read-Host "Build with these changes? (y/n)") -ne "y") { Stop-Build "Stopped." }
}

# --- Are both servers ready? No photo or quote is sent. ---
if (-not $SkipServerCheck) {
  Write-Host "Checking the lead server..."
  try {
    $health = Invoke-RestMethod -Uri ($leadUrl.TrimEnd("/") -replace '/leads$', '') -TimeoutSec 30
  } catch {
    Stop-Build "The lead server didn't answer: $($_.Exception.Message)"
  }
  if ($null -eq $health.PSObject.Properties["missing_setup"]) {
    Stop-Build "LEAD_ROUTER_URL answered, but it isn't the First Sign lead server."
  }
  if (@($health.missing_setup).Count -gt 0) {
    Stop-Build "The lead server is missing: $(@($health.missing_setup) -join ', ')"
  }

  Write-Host "Checking the review server..."
  # A ready server refuses this empty check with 400, before it reaches Google.
  $status = 0
  try {
    $null = Invoke-WebRequest -Uri $reviewBase -Method Post -Body "{}" `
      -ContentType "application/json" -UseBasicParsing -TimeoutSec 30
    $status = 200
  } catch {
    if ($_.Exception.Response) { $status = [int]$_.Exception.Response.StatusCode }
  }
  if ($status -eq 401) {
    Stop-Build "The review server has no GEMINI_API_KEY secret. See docs/WEB_RELEASE.md, step 1."
  }
  if ($status -ne 400) {
    Stop-Build "AI_PHOTO_REVIEW_URL isn't running the First Sign review server (answer: $status). See docs/WEB_RELEASE.md, step 1."
  }
  $limit = $null
  try {
    $limit = Invoke-RestMethod -Uri ($reviewBase -replace '/review$', '') -TimeoutSec 30
  } catch { }
  if ($null -eq $limit -or $null -eq $limit.PSObject.Properties["visitor_limit"]) {
    Write-Host "The review server is an older version with no daily limit per visitor. Paste in the new server\gemini-review-worker.js." -ForegroundColor Yellow
  } elseif (-not $limit.visitor_limit_saved) {
    Write-Host "The review server's daily limit isn't saved yet. Add the LIMITS binding (docs/AI_PHOTO_REVIEW_SETUP.md)." -ForegroundColor Yellow
  }
  Write-Host "Both servers are ready." -ForegroundColor Green
}

# --- Build ---
$defines = Join-Path ([System.IO.Path]::GetTempPath()) "first_sign_web_$([guid]::NewGuid().ToString('N')).json"
try {
  # No BOM: Flutter can't read a settings file that starts with one.
  [System.IO.File]::WriteAllText($defines, ($public | ConvertTo-Json),
    (New-Object System.Text.UTF8Encoding($false)))
  flutter build web --release "--dart-define-from-file=$defines"
  if ($LASTEXITCODE -ne 0) { Stop-Build "The build failed. The reason is above." }
} finally {
  Remove-Item $defines -ErrorAction SilentlyContinue
}

# Sample photos used only by tests. The app never loads them.
$samples = Join-Path $out "assets/assets/calibration"
if (Test-Path $samples) { Remove-Item $samples -Recurse -Force }

# --- Search the finished files for keys ---
$secrets = @()
foreach ($p in $config.PSObject.Properties) {
  $value = "$($p.Value)".Trim()
  if ($p.Name -match 'KEY|TOKEN|SECRET|PASSWORD' -and $value.Length -ge 8) {
    $secrets += [pscustomobject]@{ Name = $p.Name; Value = $value }
  }
}
$leaks = @()
$files = @(Get-ChildItem $out -Recurse -File)
foreach ($f in $files | Where-Object { $_.Extension -in ".js", ".json", ".html", ".mjs", ".txt", ".map", "" }) {
  $text = [System.IO.File]::ReadAllText($f.FullName)
  foreach ($s in $secrets) {
    if ($text.Contains($s.Value)) { $leaks += "$($s.Name) in $($f.Name)" }
  }
  if ($text -cmatch 'AIza[0-9A-Za-z_\-]{35}|sk-ant-[0-9A-Za-z_\-]{20}') {
    $leaks += "something that looks like an API key in $($f.Name)"
  }
}
if ($leaks.Count -gt 0) {
  Remove-Item $out -Recurse -Force
  Stop-Build ("Deleted the build, because it contained: " + (($leaks | Select-Object -Unique) -join "; "))
}

# Cloudflare's drag and drop takes 1,000 files of up to 25 MiB each.
$big = @($files | Where-Object { $_.Length -gt 25MB })
if ($files.Count -gt 1000 -or $big.Count -gt 0) {
  Stop-Build "The website is too big for Cloudflare's drag and drop ($($files.Count) files, $($big.Count) over 25 MB)."
}

Write-Host ""
Write-Host "The website is ready, and no keys were found in it." -ForegroundColor Green
Write-Host "Upload this folder to Cloudflare Pages (docs/WEB_RELEASE.md, step 3):"
Write-Host "  $out"
