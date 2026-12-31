<#
  Google Solar API coverage test for Zone 1 (standalone, not part of the app).

  Looks up each point in scripts\solar_test_points.csv (sample streets) and
  scripts\solar_test_points.local.csv (your own homes, git-ignored), asks the
  Solar API for the closest building, and prints roof size, pitch, imagery
  quality/date and a rough replacement range. Ends with a short summary to
  paste back.

  Key: saved in the git-ignored scripts\solar_api_key.local.txt (or set
  $env:GOOGLE_SOLAR_API_KEY). The script never prints it.

  Run from the repo root:
    .\scripts\solar_coverage_test.ps1
    .\scripts\solar_coverage_test.ps1 -OnlyLocal        # just your own homes
    .\scripts\solar_coverage_test.ps1 -LowPerSqFt 5 -HighPerSqFt 9

  See docs\SOLAR_API_TEST.md for setup steps.
#>
param(
  [switch]$OnlyLocal,
  [double]$LowPerSqFt = 5,
  [double]$HighPerSqFt = 9
)

$ErrorActionPreference = "Stop"
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$samplePath = Join-Path $PSScriptRoot "solar_test_points.csv"
$localPath = Join-Path $PSScriptRoot "solar_test_points.local.csv"
$resultsPath = Join-Path $PSScriptRoot "solar_test_results.local.csv"

# ---------- API key (never echoed) ----------
# Kept out of formspree.env.json on purpose: the app builds read every value in
# that file, and this key should never end up inside the app.
$keyFile = Join-Path $PSScriptRoot "solar_api_key.local.txt"
$apiKey = $env:GOOGLE_SOLAR_API_KEY
if ([string]::IsNullOrWhiteSpace($apiKey) -and (Test-Path $keyFile)) {
  $apiKey = (Get-Content $keyFile -Raw).Trim()
}
if ([string]::IsNullOrWhiteSpace($apiKey) -or $apiKey -notmatch '^AIza') {
  Write-Host ""
  Write-Host "No Solar API key found." -ForegroundColor Yellow
  Write-Host "Save it once (the file is git-ignored):" -ForegroundColor Cyan
  Write-Host "  Set-Content scripts\solar_api_key.local.txt 'AIza...your key...'"
  Write-Host "Setup steps: docs\SOLAR_API_TEST.md"
  Write-Host ""
  exit 1
}

# ---------- Your own points file (git-ignored) ----------
if (-not (Test-Path $localPath)) {
  "label,address,lat,lng" | Set-Content -Path $localPath -Encoding UTF8
  Write-Host "Created scripts\solar_test_points.local.csv for your own homes (git-ignored)." -ForegroundColor Cyan
  Write-Host "Add one line per home, e.g.:  My house,""12 Example St, Totowa, NJ 07512"",," -ForegroundColor Cyan
  Write-Host "or coordinates:               My house,,40.90510,-74.21070" -ForegroundColor Cyan
  Write-Host ""
}

$points = @()
if (-not $OnlyLocal) {
  foreach ($p in (Import-Csv $samplePath)) {
    $p | Add-Member -NotePropertyName source -NotePropertyValue "sample" -Force
    $points += $p
  }
}
foreach ($p in (Import-Csv $localPath)) {
  if ([string]::IsNullOrWhiteSpace($p.label) -and [string]::IsNullOrWhiteSpace($p.address) -and [string]::IsNullOrWhiteSpace($p.lat)) { continue }
  $p | Add-Member -NotePropertyName source -NotePropertyValue "yours" -Force
  $points += $p
}
if ($points.Count -eq 0) {
  Write-Host "No points to test. Add homes to scripts\solar_test_points.local.csv." -ForegroundColor Yellow
  exit 1
}

# ---------- Helpers ----------
function Get-ErrorInfo($err) {
  $status = $null
  $code = "ERROR"
  $msg = $err.Exception.Message
  try { $status = [int]$err.Exception.Response.StatusCode } catch { }
  if ($err.ErrorDetails -and $err.ErrorDetails.Message) {
    try {
      $body = $err.ErrorDetails.Message | ConvertFrom-Json
      if ($body.error.status) { $code = [string]$body.error.status }
      if ($body.error.message) { $msg = [string]$body.error.message }
    } catch { }
  }
  # Keep the key out of anything printed.
  $msg = $msg -replace 'key=[^&\s]+', 'key=***'
  return @{ http = $status; code = $code; message = $msg }
}

function Get-DistanceMeters([double]$lat1, [double]$lng1, [double]$lat2, [double]$lng2) {
  $r = 6371000.0
  $toRad = [Math]::PI / 180.0
  $dLat = ($lat2 - $lat1) * $toRad
  $dLng = ($lng2 - $lng1) * $toRad
  $a = [Math]::Sin($dLat / 2) * [Math]::Sin($dLat / 2) +
       [Math]::Cos($lat1 * $toRad) * [Math]::Cos($lat2 * $toRad) *
       [Math]::Sin($dLng / 2) * [Math]::Sin($dLng / 2)
  return $r * 2 * [Math]::Atan2([Math]::Sqrt($a), [Math]::Sqrt(1 - $a))
}

function Get-Median([double[]]$values) {
  if (-not $values -or $values.Count -eq 0) { return $null }
  $sorted = @($values | Sort-Object)
  $n = $sorted.Count
  if ($n % 2 -eq 1) { return [double]$sorted[[int](($n - 1) / 2)] }
  return ([double]$sorted[$n / 2 - 1] + [double]$sorted[$n / 2]) / 2
}

function Format-Pitch([double]$deg) {
  $rise = 12 * [Math]::Tan($deg * [Math]::PI / 180.0)
  return ("{0:0}/12" -f $rise)
}

function Round-Dollars([double]$v) {
  return [Math]::Round($v / 500) * 500
}

$sqftPerM2 = 10.7639

# ---------- Check the Solar API key once before the loop ----------
# Any point works: a building back, or NOT_FOUND, both mean the key and API are fine.
$geoDeniedShown = $false
try {
  $null = Invoke-RestMethod -Method Get -Uri ("https://solar.googleapis.com/v1/buildingInsights:findClosest?location.latitude=40.9051&location.longitude=-74.2107&requiredQuality=MEDIUM&key=" + $apiKey)
  Write-Host "Solar API key check: OK" -ForegroundColor Green
} catch {
  $e = Get-ErrorInfo $_
  if ($e.code -eq "NOT_FOUND") {
    Write-Host "Solar API key check: OK" -ForegroundColor Green
  } else {
    Write-Host ("Solar API key check failed: " + $e.code + " - " + $e.message) -ForegroundColor Yellow
    Write-Host "Fix: enable Solar API, add it to the key's API restrictions, make sure billing is on, wait 5 minutes." -ForegroundColor Yellow
  }
}
Write-Host ""

# ---------- Run ----------
$results = @()
$i = 0
foreach ($p in $points) {
  $i++
  $label = $p.label
  if ([string]::IsNullOrWhiteSpace($label)) { $label = "Point $i" }
  Write-Host ("[{0}/{1}] {2}" -f $i, $points.Count, $label) -ForegroundColor Gray

  $row = [ordered]@{
    label = $label; source = $p.source; status = ""; quality = ""; imagery_date = "";
    roof_sqft = ""; segments = ""; pitches = ""; main_pitch = ""; distance_m = "";
    estimate_low = ""; estimate_high = ""; note = ""
  }

  # 1) Location: coordinates if given, otherwise geocode the address.
  $lat = $null; $lng = $null
  if (-not [string]::IsNullOrWhiteSpace($p.lat) -and -not [string]::IsNullOrWhiteSpace($p.lng)) {
    $lat = [double]$p.lat; $lng = [double]$p.lng
  } elseif (-not [string]::IsNullOrWhiteSpace($p.address)) {
    $geoUrl = "https://maps.googleapis.com/maps/api/geocode/json?address=" +
      [uri]::EscapeDataString($p.address) + "&components=country:US&key=" + $apiKey
    try {
      $geo = Invoke-RestMethod -Method Get -Uri $geoUrl
    } catch {
      $e = Get-ErrorInfo $_
      $row.status = "GEOCODE_FAILED"; $row.note = $e.message
      $results += [pscustomobject]$row; continue
    }
    if ($geo.status -ne "OK") {
      $row.status = "GEOCODE_" + $geo.status
      if ($geo.status -eq "REQUEST_DENIED") {
        $row.note = "Geocoding API refused the key"
        if ($geo.error_message) { $row.note += ": " + (([string]$geo.error_message) -replace 'AIza[0-9A-Za-z_\-]+', '***') }
        if (-not $geoDeniedShown) {
          $geoDeniedShown = $true
          Write-Host ("  Google says: " + $row.note) -ForegroundColor Yellow
          Write-Host "  Fix: enable Geocoding API, add it to the key's API restrictions, wait 5 minutes, run again." -ForegroundColor Yellow
          Write-Host "  Rows with lat,lng in your own file still get checked." -ForegroundColor Yellow
        }
      }
      $results += [pscustomobject]$row; continue
    }
    $hit = $geo.results[0]
    $types = @($hit.types)
    $precise = ($types -contains "street_address") -or ($types -contains "premise") -or ($types -contains "route") -or ($types -contains "subpremise")
    $inNJ = $false
    foreach ($c in $hit.address_components) {
      if ((@($c.types) -contains "administrative_area_level_1") -and $c.short_name -eq "NJ") { $inNJ = $true }
    }
    if (-not $precise -or -not $inNJ) {
      $row.status = "ADDRESS_NOT_MATCHED"
      $row.note = "Google matched only: " + ($types -join "/")
      $results += [pscustomobject]$row; continue
    }
    $lat = [double]$hit.geometry.location.lat
    $lng = [double]$hit.geometry.location.lng
  } else {
    $row.status = "NO_LOCATION"; $row.note = "Give an address or lat,lng"
    $results += [pscustomobject]$row; continue
  }

  # 2) Solar API: closest building, any imagery quality.
  $inv = [Globalization.CultureInfo]::InvariantCulture
  $base = "https://solar.googleapis.com/v1/buildingInsights:findClosest?location.latitude=" +
    $lat.ToString($inv) + "&location.longitude=" + $lng.ToString($inv)
  $bi = $null
  $failure = $null
  foreach ($q in @("BASE", "MEDIUM")) {
    try {
      $bi = Invoke-RestMethod -Method Get -Uri ($base + "&requiredQuality=" + $q + "&key=" + $apiKey)
      $failure = $null
      break
    } catch {
      $failure = Get-ErrorInfo $_
      # Only retry with MEDIUM if BASE itself was rejected as an invalid argument.
      if ($failure.code -ne "INVALID_ARGUMENT") { break }
    }
  }
  if (-not $bi) {
    if ($failure.code -eq "NOT_FOUND") {
      $row.status = "NO_BUILDING"; $row.note = "No roof data within about 50 m"
    } else {
      $row.status = $failure.code; $row.note = $failure.message
    }
    $results += [pscustomobject]$row; continue
  }

  $sp = $bi.solarPotential
  $row.status = "COVERED"
  $row.quality = [string]$bi.imageryQuality
  if ($bi.imageryDate) {
    $row.imagery_date = "{0}-{1:00}" -f [int]$bi.imageryDate.year, [int]$bi.imageryDate.month
  }
  if ($bi.center) {
    $row.distance_m = [Math]::Round((Get-DistanceMeters $lat $lng ([double]$bi.center.latitude) ([double]$bi.center.longitude)))
  }
  $areaM2 = 0.0
  if ($sp -and $sp.wholeRoofStats -and $sp.wholeRoofStats.areaMeters2) { $areaM2 = [double]$sp.wholeRoofStats.areaMeters2 }
  $segs = @()
  if ($sp -and $sp.roofSegmentStats) { $segs = @($sp.roofSegmentStats) }
  if ($areaM2 -le 0 -and $segs.Count -gt 0) {
    foreach ($s in $segs) { $areaM2 += [double]$s.stats.areaMeters2 }
  }
  $sqft = [Math]::Round($areaM2 * $sqftPerM2)
  $row.roof_sqft = $sqft
  $row.segments = $segs.Count
  if ($segs.Count -gt 0) {
    $row.pitches = (($segs | ForEach-Object { Format-Pitch ([double]$_.pitchDegrees) }) -join " ")
    $biggest = $segs | Sort-Object { [double]$_.stats.areaMeters2 } -Descending | Select-Object -First 1
    $row.main_pitch = Format-Pitch ([double]$biggest.pitchDegrees)
  }
  if ($sqft -gt 0) {
    $row.estimate_low = Round-Dollars ($sqft * $LowPerSqFt)
    $row.estimate_high = Round-Dollars ($sqft * $HighPerSqFt)
  } else {
    $row.note = "Building found but no roof area"
  }
  $results += [pscustomobject]$row
}

# ---------- Output ----------
$results | Export-Csv -Path $resultsPath -NoTypeInformation -Encoding UTF8

Write-Host ""
$results | Format-Table label, status, quality, imagery_date, roof_sqft, segments, main_pitch, distance_m,
  @{ n = "estimate"; e = { if ($_.estimate_low -ne "") { '${0:N0}-${1:N0}' -f [double]$_.estimate_low, [double]$_.estimate_high } else { "" } } } -AutoSize

$covered = @($results | Where-Object { $_.status -eq "COVERED" -and $_.roof_sqft -ne "" -and [double]$_.roof_sqft -gt 0 })
$tested = @($results | Where-Object { $_.status -eq "COVERED" -or $_.status -eq "NO_BUILDING" })
$skipped = @($results | Where-Object { $_.status -ne "COVERED" -and $_.status -ne "NO_BUILDING" })

Write-Host "===== Paste everything from here down back to Claude =====" -ForegroundColor Green
Write-Host ("Points tested: {0}   Covered with roof data: {1}   No building found: {2}   Skipped (address or error): {3}" -f `
  $tested.Count, $covered.Count, @($results | Where-Object { $_.status -eq "NO_BUILDING" }).Count, $skipped.Count)
if ($covered.Count -gt 0) {
  $byQ = $covered | Group-Object quality | ForEach-Object { "{0} {1}" -f $_.Name, $_.Count }
  Write-Host ("Imagery quality: {0}" -f ($byQ -join ", "))
  $dates = @($covered | Where-Object { $_.imagery_date -ne "" } | ForEach-Object { $_.imagery_date } | Sort-Object)
  if ($dates.Count -gt 0) { Write-Host ("Imagery dates: {0} to {1}" -f $dates[0], $dates[-1]) }
  $areas = [double[]]@($covered | ForEach-Object { [double]$_.roof_sqft })
  Write-Host ("Roof size (sq ft): median {0:N0}, smallest {1:N0}, largest {2:N0}" -f (Get-Median $areas), ($areas | Measure-Object -Minimum).Minimum, ($areas | Measure-Object -Maximum).Maximum)
  $segCounts = [double[]]@($covered | ForEach-Object { [double]$_.segments })
  Write-Host ("Roof segments: median {0}" -f (Get-Median $segCounts))
  $mains = $covered | Where-Object { $_.main_pitch -ne "" } | Group-Object main_pitch | Sort-Object Count -Descending | ForEach-Object { "{0} x{1}" -f $_.Name, $_.Count }
  Write-Host ("Main roof pitch: {0}" -f ($mains -join ", "))
  $mine = @($covered | Where-Object { $_.source -eq "yours" })
  if ($mine.Count -gt 0) {
    $far = @($mine | Where-Object { $_.distance_m -ne "" -and [double]$_.distance_m -gt 25 }).Count
    Write-Host ("Your homes where the roof found is over 25 m away (may be a neighbor): {0} of {1}" -f $far, $mine.Count)
  }
}
foreach ($r in $results) {
  $line = "- {0} [{1}]: {2}" -f $r.label, $r.source, $r.status
  if ($r.status -eq "COVERED") {
    $line += (" | {0} {1} | {2} sq ft | {3} segments ({4}) | ~{5} m away" -f $r.quality, $r.imagery_date, $r.roof_sqft, $r.segments, $r.pitches, $r.distance_m)
  } elseif ($r.note -ne "") {
    $line += " | " + $r.note
  }
  Write-Host $line
}
Write-Host ("Estimate range uses `${0}-`${1} per sq ft of roof area." -f $LowPerSqFt, $HighPerSqFt)
Write-Host "===== End =====" -ForegroundColor Green
Write-Host ""
Write-Host "Full results saved to scripts\solar_test_results.local.csv (git-ignored)." -ForegroundColor Gray
