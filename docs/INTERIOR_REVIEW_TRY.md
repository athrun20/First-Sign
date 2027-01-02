# Trying the indoor scan prompt

Step 1 of indoor scans: a findings list and AI prompt for photos taken **inside** a house (ceilings, walls, floors, basements, attics, plumbing). The app doesn't use it yet. This page shows how to try it on real photos so you can judge whether the AI's indoor findings are good enough before the indoor photo flow is built.

The prompt and findings list are in `lib/services/interior_review_prompt.dart`.

## Before you start

- **Privacy:** indoor photos show people, belongings and papers. On Gemini's free tier, Google may use the photos to improve its products and its staff may read them. Use photos of your own home, or photos you have permission to use, and crop out people and documents. Claude doesn't train on the photos, but each scan is paid.
- **Keys:** the tool reads `GEMINI_API_KEY` or `ANTHROPIC_API_KEY` from `formspree.env.json`, the same file the app uses, or from environment variables of the same names.
- **Photo types:** JPG, PNG or WebP. iPhone HEIC photos need converting first (Windows Photos can save as JPG).

## Run it

From the project folder in PowerShell, after `flutter pub get`:

```powershell
dart run tool/try_interior_review.dart interior_test_set
```

Options:

- `--provider gemini` or `--provider claude` picks the service (default: whichever key is set, Gemini first).
- `--model <name>` picks a model.
- `--env <file>` reads keys from another file.
- `--pace <seconds>` waits this long between rooms (default 15), to stay under the free tier's requests a minute.
- `--redo` reviews rooms again even when they already have a saved result.

Each room's answer is saved as `interior_review_result.json` in its folder, and the next run skips rooms that already have one, so a run that stops partway can be finished later without redoing anything. Every run also writes `interior_review_results.csv` in the test set folder: one row per room with its findings, whether any is a safety finding, and what it missed or added against the manifest.

When Gemini says its free requests for the day are used up, the tool stops instead of trying the remaining rooms. The daily limit resets at midnight Pacific time (3 AM Eastern); run the same command again after that.

When Gemini or Claude is busy (errors 429, 500, 502, 503 or 504) or the connection drops, the tool waits and tries again, up to five tries over about two minutes. If a Gemini model is still busy after that, it moves on to the next Gemini model, unless you picked one with `--model`.

For each scan, the tool prints the AI's note on every photo, then each finding with its severity, confidence, likely cause and cost range. Findings that would start the planned water-damage safety mode are marked `[SAFETY]`.

## Build a test set

Put the photos in a folder named `interior_test_set` (or `room_test_set`) in the project folder. Git ignores both, and the saved results, so the photos stay on your computer.

Make one folder per scan, the way a homeowner would send them (1 to 8 photos each):

```
interior_test_set/
  bathroom_ceiling_stain/
    manifest.json
    01_wide.jpg
    02_closeup.jpg
  clean_bedroom/
    manifest.json
    01_wide.jpg
```

`manifest.json` gives each photo's label and the findings you expect, using titles from the findings list exactly:

```json
{
  "description": "Stain on the ceiling under the upstairs bathroom",
  "photos": [
    { "file": "01_wide.jpg", "label": "Hallway ceiling" },
    { "file": "02_closeup.jpg", "label": "Stain close-up" }
  ],
  "expected": ["Ceiling Water Stain"]
}
```

Use `"expected": []` for a room with nothing wrong. A folder without a manifest still works: the tool sends every photo in it and prints what it finds.

With manifests, the tool says for each scan which expected findings it **matched**, which it **missed**, and which it found that you didn't expect (**extra**), then totals them.

## What a good test set holds

Aim for 30 to 50 scans:

- About a third clean rooms with nothing wrong, including textured ceilings, dim rooms and lamp glare. These show the false-alarm rate.
- Ceiling and wall stains, old and fresh.
- A few each of warped flooring, swollen baseboards, basement seepage, window condensation, drywall cracks and nail pops.
- Any real sagging ceiling, plumbing leak or possible mold you can photograph safely. Don't stand under a sagging ceiling to take the photo.

## What to look for

- **Extra findings on clean rooms** are the biggest risk, since they would send homeowners to contractors for nothing.
- **Missed stains** usually mean the photo was too dark or far away. Check whether the AI asked for a closer photo.
- **Likely cause** should make sense for the room (a top-floor ceiling stain points to the roof, a stain under a bathroom to plumbing).

When the results look good, step 2 is turning this test set into a repeatable check, and step 3 is the indoor scan switch in the app.
