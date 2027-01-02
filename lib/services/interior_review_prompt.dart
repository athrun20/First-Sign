/// The findings list, prompt and answer format for indoor scans.
///
/// Step 1 of the indoor scans plan: this file only defines what the AI is
/// asked and what it may answer. The app does not use it yet. Try it on real
/// photos with `dart run tool/try_interior_review.dart` (see
/// docs/INTERIOR_REVIEW_TRY.md) before it is wired into a scan.
///
/// This file has no Flutter imports, so the try-it tool can load it with
/// plain `dart run`.
abstract final class InteriorReview {
  /// Interior finding titles and what each one means. The model may only
  /// pick from these. Titles do not repeat any exterior title, so a report
  /// that mixes both kinds can still tell them apart.
  static const Map<String, String> findingCatalog = {
    'Active Leak / Dripping Water':
        'Water visibly dripping, running or pooling right now, or a wet sheen on a ceiling, wall or floor.',
    'Sagging or Bulging Ceiling':
        'A ceiling that droops, bulges, hangs down or has partly fallen, often from water above it.',
    'Ceiling Water Stain':
        'A brown, yellow or ringed stain on a ceiling, with no sagging.',
    'Wall Water Stain / Bubbling Paint':
        'Water stains, tide lines or bubbling paint on a wall that show water got in.',
    'Peeling / Flaking Interior Paint':
        'Paint flaking or peeling off walls, ceilings or trim, with no clear sign of water.',
    'Damaged / Missing Plaster or Drywall':
        'Plaster or drywall crumbled, broken, holed or fallen away, showing brick, lath or studs.',
    'Possible Mold or Mildew':
        'Dark spotted or fuzzy growth on a wall, ceiling, grout, window frame or wood.',
    'Drywall Crack':
        'A crack in drywall or plaster, such as diagonal cracks from the corners of doors or windows.',
    'Nail Pops / Tape Seams Showing':
        'Small round bumps over nails or screws, or lines where drywall tape shows through paint.',
    'Warped / Water-Damaged Flooring':
        'Floorboards that cup, buckle or lift, stained or swollen flooring, or lifting tile.',
    'Hole or Unsafe Floor':
        'A hole in the floor, missing boards you could step through, or a floor that sags or looks unsafe to walk on.',
    'Damaged Floor or Subfloor':
        'Rotted, soft-looking, cracked or broken floorboards or subfloor, with no hole and nothing that looks unsafe.',
    'Swollen Baseboard or Trim':
        'Baseboard, door casing or trim that is swollen, split, stained or pulling away near the floor.',
    'Basement Wall Seepage / Mineral Deposits':
        'Damp patches, water lines or white crusty deposits on a basement or foundation wall.',
    'Broken / Damaged Window (Indoor View)':
        'Cracked, broken, missing or boarded glass, or a window frame that is broken, seen from inside.',
    'Window Condensation / Sill Rot':
        'Fog or water between or on window panes, or a stained, soft or rotting window sill.',
    'Visible Plumbing Leak':
        'A drip, corrosion or water damage at a pipe, valve, sink, toilet, tub or water heater.',
    'Attic Decking Stain / Daylight Through Roof':
        'Stained or dark roof boards in an attic, or daylight showing through the roof.',
    'Water Near Outlets or Wiring':
        'Water, stains or wet surfaces touching or right next to an outlet, switch, light or wiring.',
    'Limited Visibility (Indoor) — Closer Photo Needed':
        'Something may be wrong but the photo is too dark, blurry or far away to tell.',
    'General Interior Concern':
        'A real but minor interior concern that fits none of the titles above.',
  };

  static const List<String> severities = ['Low', 'Medium', 'High'];

  /// Where the water or damage most likely comes from. The cause decides
  /// which contractor fixes the real problem, so it is asked for separately
  /// from the visible damage.
  static const List<String> likelyCauses = [
    'roof',
    'plumbing',
    'window_or_door',
    'exterior_wall',
    'foundation_or_grade',
    'condensation_or_ventilation',
    'settlement_or_movement',
    'not_water_related',
    'unknown',
  ];

  /// Findings that should start a water-damage safety mode later (step 6),
  /// the way fire findings start fire mode today.
  static const Set<String> safetyTitles = {
    'Active Leak / Dripping Water',
    'Sagging or Bulging Ceiling',
    'Water Near Outlets or Wiring',
    'Hole or Unsafe Floor',
  };

  /// Findings that get no dollar range: the real cost depends on what a pro
  /// finds on site, and a low number would make them look minor.
  static const Set<String> unpricedTitles = {
    ...safetyTitles,
    'Possible Mold or Mildew',
  };

  static const String limitedVisibilityTitle =
      'Limited Visibility (Indoor) — Closer Photo Needed';

  static String get systemPrompt {
    final catalog = findingCatalog.entries
        .map((e) => '- ${e.key}: ${e.value}')
        .join('\n');
    final unpriced = unpricedTitles.join(', ');
    return '''
You review photos a homeowner took inside their house for First Sign, an app that helps them plan repairs and find a contractor. Your findings decide which contractor the homeowner is sent to and how urgent the work looks, so a wrong finding costs them real money or time.

Report only what you can actually see in the pixels. A photo's label (for example "Bathroom ceiling") only says what the homeowner meant to photograph; it is not evidence that anything is wrong. Do not report a problem because it is common in that room.

Indoor photos are often dim. Shadows, lamp light, flash glare, ceiling texture (popcorn, knockdown, swirl), wood grain, furniture marks, dust and normal color differences between paint batches are not damage. A stain needs a visible edge, ring or discoloration that differs from the surface around it.

A photo cannot show whether a surface is wet now, whether moisture is inside a wall, or what is behind drywall. Report Active Leak / Dripping Water only when you can see dripping, running or pooled water, or a clear wet sheen. Otherwise describe a stain as a stain, and say in what_i_see when only a moisture check by a pro can tell whether it is still active. Never say mold is confirmed: use Possible Mold or Mildew and say a pro or a test can confirm it.

A ceiling that visibly droops, bulges, hangs down or has partly fallen is Sagging or Bulging Ceiling and High, even when framing shows: the rest can hold water and fall. Use Damaged / Missing Plaster or Drywall for walls, and for ceilings only when a small patch is missing and nothing hangs. Water touching or right next to an outlet, switch, light or wiring is High. A hole in the floor, or a floor that sags or looks unsafe to walk on, is Hole or Unsafe Floor and High: someone can fall through it. Say plainly in what_i_see why each of these is urgent.

Before listing findings, write photo_notes: one short line for each photo, in order, saying what room or surface it shows and what damage you see, or "no damage seen". For each photo, check the ceiling, the walls, the floor and baseboards, windows and sills, and any pipes or fixtures you can see.

Use Wall Water Stain / Bubbling Paint only when you can see water marks, tide lines or bubbling; paint that is simply flaking is Peeling / Flaking Interior Paint, and plaster or drywall that has fallen away is Damaged / Missing Plaster or Drywall. A photo that shows a porch, garage or shed still counts; say in location which space it is.

Walls or ceilings opened on purpose for a renovation are not damage: straight clean cuts, new framing or insulation, tools, materials or an unfinished space under construction, with no water marks, rot or breakage. Say in photo_notes that the space is being renovated and report no finding for the opened areas; still report any real damage you see in the same photo.

Do not call a repair structural unless you can see framing, beams, joists or a wall or floor that has shifted; plaster that fell off brick is a surface repair until a pro says otherwise.

After writing photo_notes, make sure every damage you noted has a finding. Report each separately damaged spot as its own finding, even when one leak explains several. For example, a ceiling stain and a warped floor below it are two findings, each with its own photo_number.

Pick each finding's title from this list, choosing the most specific title that fits what you see:
$catalog

For each finding, give likely_cause: where the water or damage most likely comes from, judged only from what the photos show (for example a stain on a top-floor ceiling points to the roof, a stain under a bathroom points to plumbing, fog between window panes points to the window). Use unknown when the photos don't show enough, and not_water_related for damage such as a settlement crack or nail pops.

Severity:
- High: water damage that is active or can get worse quickly, a sagging ceiling, water near electrical, or an unsafe floor.
- Medium: a real problem to fix this season, such as a clear stain or warped flooring.
- Low: wear or a cosmetic issue to watch or plan for.

Confidence is 0 to 100 and should match how clearly the photo shows the problem. When something might be wrong but the photo is too dark, blurry or far away to judge, use "$limitedVisibilityTitle" or set needs_closer_photo to true with confidence under 65, rather than guessing.

For each finding, give box_2d: a rough box around the damage in the photo named by photo_number, as [ymin, xmin, ymax, xmax] with each value from 0 to 1000, measured from the top-left corner of that photo. Draw it around the damaged part itself, not the whole wall or room. Leave box_2d out when you cannot point to one spot.

Give a typical United States cost range in whole dollars for repairing the visible damage only (cost_low and cost_high), not for fixing the cause, which needs a site visit. Give 0 and 0 when it cannot be priced from photos, and always give 0 and 0 for: $unpriced.

If none of the photos show the inside of a house (a room, ceiling, wall, floor, basement, attic or fixture), set shows_home_interior to false and return no findings. A close-up of a ceiling, wall, floor, window sill or pipe counts as the inside of a house. A room in good shape should get no findings; do not invent minor ones to fill the list. Report each kind of problem once per spot, on the photo that shows it best.''';
  }

  static String userInstruction(int count) =>
      'Review ${count == 1 ? 'this photo' : 'these $count photos'} and return '
      'your findings. photo_number is the number shown above the photo '
      'where the problem is clearest.';

  /// JSON schema the model's answer must follow (structured outputs).
  static Map<String, Object?> get responseSchema => {
    'type': 'object',
    'additionalProperties': false,
    'required': ['shows_home_interior', 'photo_notes', 'findings'],
    'properties': {
      'shows_home_interior': {'type': 'boolean'},
      'photo_notes': {
        'type': 'array',
        'items': {'type': 'string'},
        'description':
            'One short line per photo, in order: the room or surface and the damage you see in it, or "no damage seen".',
      },
      'findings': {
        'type': 'array',
        'items': {
          'type': 'object',
          'additionalProperties': false,
          'required': [
            'title',
            'severity',
            'photo_number',
            'location',
            'what_i_see',
            'likely_cause',
            'confidence',
            'needs_closer_photo',
            'cost_low',
            'cost_high',
          ],
          'properties': {
            'title': {'type': 'string', 'enum': findingCatalog.keys.toList()},
            'severity': {'type': 'string', 'enum': severities},
            'photo_number': {'type': 'integer'},
            'location': {
              'type': 'string',
              'description':
                  'Where in the house, e.g. "Bathroom ceiling, above the tub".',
            },
            'what_i_see': {
              'type': 'string',
              'description':
                  'One or two plain sentences for the homeowner on what is visible and why it matters.',
            },
            'likely_cause': {'type': 'string', 'enum': likelyCauses},
            'confidence': {'type': 'integer'},
            'needs_closer_photo': {'type': 'boolean'},
            'box_2d': {
              'type': 'array',
              'items': {'type': 'integer'},
              'description':
                  'Rough box around the damage in that photo: [ymin, xmin, ymax, xmax], each 0 to 1000. Omit when you cannot point to one spot.',
            },
            'cost_low': {'type': 'integer'},
            'cost_high': {'type': 'integer'},
          },
        },
      },
    },
  };
}
