# Google Solar API coverage test (Zone 1)

A standalone check, not wired into the app. It asks Google's Solar API
(`buildingInsights:findClosest`) for the roof at 18 sample residential streets
in Totowa, Wayne, Little Falls, Woodland Park, Haledon and North Haledon, plus
any homes you add, and reports:

- whether Google has a building there, and the imagery quality and date
- total roof area (sq ft, measured on the slope, not the footprint)
- number of roof segments and each segment's pitch (x/12)
- a rough replacement range (default $5–$9 per sq ft of roof area)

The sample file lists street names only, no house numbers. Each street is
turned into a point with Google's Geocoding API, and the Solar API returns the
nearest building it knows within about 50 m.

## What it costs

About 36 calls per run (one Geocoding and one Solar call per point). Google's
pricing page lists 10,000 free Solar API Building Insights calls and 10,000 free
Geocoding calls each month, so a run costs nothing. Billing still has to be on
for the project.

## 1. Get a key (about 5 minutes, once)

Use the same Google Cloud project you use for Vision, so billing is already on.

1. Open the Google Cloud Console and pick your First Sign project at the top.
2. Go to **APIs & Services → Library**, search **Solar API**, open it, press **Enable**.
3. Same place: search **Geocoding API**, open it, press **Enable**.
4. Go to **APIs & Services → Credentials → Create credentials → API key**. Copy the key (starts with `AIza`).
5. Press **Edit API key** (or open the new key). Under **API restrictions** pick
   **Restrict key**, tick **Solar API** and **Geocoding API**, and press **Save**.
   Leave **Application restrictions** at None; the key only lives on your PC.

If the project has no billing account yet, Google asks you to add one when you enable the Solar API.

## 2. Save the key on your PC

From the repo folder in PowerShell:

```powershell
Set-Content scripts\solar_api_key.local.txt 'AIza...your key...'
```

That file is git-ignored. The key is not in `formspree.env.json` on purpose,
because the app builds read every value in that file.

## 3. (Optional) Add your own homes

The first run creates `scripts\solar_test_points.local.csv` (git-ignored). Add
one line per home, using an address or coordinates:

```
label,address,lat,lng
My house,"12 Example St, Totowa, NJ 07512",,
Customer A,,40.90510,-74.21070
```

Only the label appears in the summary you paste back, never the address. To get
coordinates, right-click the roof in Google Maps and click the numbers at the top
of the menu to copy them.

## 4. Run it

```powershell
git pull
.\scripts\solar_coverage_test.ps1
```

`-OnlyLocal` tests just your own homes. `-LowPerSqFt 6 -HighPerSqFt 10` changes the price range.

Copy everything between **Paste everything from here down** and **End** and
paste it back to Claude. The full table is also saved to
`scripts\solar_test_results.local.csv` (git-ignored).

## Reading the statuses

| Status | Meaning |
|---|---|
| `COVERED` | Google has roof data. Quality `HIGH` and `MEDIUM` come from aerial photos; `BASE` comes from satellite images and is rougher. |
| `NO_BUILDING` | Google has no roof data within about 50 m of the point. This is a real coverage gap. |
| `ADDRESS_NOT_MATCHED` | Google couldn't place the street or address precisely, so the Solar API wasn't asked. Not a coverage result. |
| `GEOCODE_REQUEST_DENIED` | Geocoding API isn't enabled on the key. |
| `PERMISSION_DENIED` | Solar API isn't enabled, billing is off, or the key restriction is missing Solar API. |

For your own homes, a distance over 25 m means the roof found may be a
neighbor's, so check that row in Google Maps before trusting its size. Sample
streets start from the middle of the street, so their distances are always larger.

## Google's terms on using it for roofing

Google Maps Platform Service Specific Terms, section 20.1 (Solar API), says the
API may be used **only** to check whether an energy system can be installed, to
design or install one, or to prepare a design, proposal or marketing for an
energy system a user asked about. Roof replacement estimates are not on that
list. This test is for checking coverage and accuracy; building roof pricing on
the Solar API would need Google's written OK first. The Solar API policies page
also requires the text "Source: Includes solar data from Google" next to any
results shown, and allows caching results for 30 days at most (section 20.2).
