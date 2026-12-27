// Shared AI analysis models used by the report UI and PDF export.

import 'dart:math' show min;

import 'package:flutter/material.dart';

import '../legal/cost_copy.dart';
import '../legal/privacy_copy.dart';
import 'fire_rules.dart';
import 'twin_zone.dart';

/// One normalized attention sample in image space (0–1).
class SurfaceAttentionSample {
  const SurfaceAttentionSample({
    required this.x,
    required this.y,
    this.weight = 1,
  });

  final double x;
  final double y;
  final double weight;

  factory SurfaceAttentionSample.fromJson(Map<String, dynamic> json) {
    return SurfaceAttentionSample(
      x: (json['x'] as num?)?.toDouble() ?? 0,
      y: (json['y'] as num?)?.toDouble() ?? 0,
      weight: (json['weight'] as num?)?.toDouble() ?? 1,
    );
  }

  Map<String, dynamic> toJson() => {'x': x, 'y': y, 'weight': weight};
}

enum SurfaceAttentionKind { none, pipeline, regionFallback }

/// When a finding should be handled; drives the report's Recommended Timeline
/// and each finding's priority line.
enum FindingTimeframe { today, within30Days, within6Months, within12Months }

/// Spatial attention for the Confidence tab.
///
/// [pipeline] is a real map from analysis. [regionFallback] is an honest
/// soft field concentrated on the evidence box — not a surveyed heatmap.
class SurfaceAttentionField {
  const SurfaceAttentionField({
    required this.kind,
    this.samples = const [],
    this.region = Rect.zero,
  });

  static const none = SurfaceAttentionField(kind: SurfaceAttentionKind.none);

  final SurfaceAttentionKind kind;
  final List<SurfaceAttentionSample> samples;
  final Rect region;

  bool get isEmpty =>
      kind == SurfaceAttentionKind.none || samples.isEmpty || region == Rect.zero;
  bool get isApproximate => kind == SurfaceAttentionKind.regionFallback;
  bool get isPipeline => kind == SurfaceAttentionKind.pipeline;

  /// Prefer stored pipeline samples; else a region-concentrated fallback.
  factory SurfaceAttentionField.resolve({
    List<SurfaceAttentionSample>? pipelineSamples,
    required Rect region,
    required int seed,
  }) {
    if (region == Rect.zero) return none;
    if (pipelineSamples != null && pipelineSamples.isNotEmpty) {
      return SurfaceAttentionField(
        kind: SurfaceAttentionKind.pipeline,
        samples: pipelineSamples,
        region: region,
      );
    }
    return SurfaceAttentionField(
      kind: SurfaceAttentionKind.regionFallback,
      samples: fallbackSamples(region, seed),
      region: region,
    );
  }

  /// Soft peaks inside [region] only — never a full-frame invention.
  static List<SurfaceAttentionSample> fallbackSamples(Rect region, int seed) {
    final rng = Object.hash(seed, region.left, region.top);
    var state = rng & 0x7fffffff;
    double next() {
      state = (1103515245 * state + 12345) & 0x7fffffff;
      return state / 0x7fffffff;
    }

    final n = 4 + (seed.abs() % 3);
    return [
      for (var i = 0; i < n; i++)
        SurfaceAttentionSample(
          x: (region.left + region.width * (0.22 + next() * 0.56)).clamp(
            0.0,
            1.0,
          ),
          y: (region.top + region.height * (0.24 + next() * 0.52)).clamp(
            0.0,
            1.0,
          ),
          weight: (0.52 + next() * 0.48) * (i == 0 ? 1.0 : 0.78),
        ),
    ];
  }
}

class AnalysisIssue {
  final String title;
  final String location;
  final String severity; // High | Medium | Low
  final String cost;
  final int confidence; // 0–100
  final String insight;

  /// Index into the capture photo list used for this finding.
  final int? photoIndex;

  /// e.g. "Front of home" — which guided shot supports this finding.
  final String sourcePhotoLabel;

  /// True when evidence is weak; UI should not over-claim certainty.
  final bool needsCloserPhoto;

  /// Optional Vision object-localization box (normalized 0–1 LTRB).
  /// When set, [surfaceHighlight] prefers this over generic zone estimates.
  final double? highlightLeft;
  final double? highlightTop;
  final double? highlightWidth;
  final double? highlightHeight;

  /// Optional pipeline saliency / attention samples (normalized 0–1).
  /// Null or empty → Confidence tab uses a region-concentrated fallback.
  final List<SurfaceAttentionSample>? attentionSamples;

  /// True when an AI model that looked at the photo wrote this finding, so
  /// [insight] is the model's own description of what it saw. The evidence
  /// sheet then shows those words instead of stock cues for the title.
  final bool fromAiReview;

  /// True for everything but the fire itself in a fire-mode report: the
  /// repair waits until a pro says the house is safe. Set by
  /// [AnalysisReport.withFireRules].
  final bool waitsOnSafetyCheck;

  const AnalysisIssue({
    required this.title,
    required this.location,
    required this.severity,
    required this.cost,
    required this.confidence,
    required this.insight,
    this.photoIndex,
    this.sourcePhotoLabel = '',
    this.needsCloserPhoto = false,
    this.highlightLeft,
    this.highlightTop,
    this.highlightWidth,
    this.highlightHeight,
    this.attentionSamples,
    this.fromAiReview = false,
    this.waitsOnSafetyCheck = false,
  });

  /// True when a usable Vision (or refined) box is stored.
  bool get hasLocalizedHighlight {
    final l = highlightLeft;
    final t = highlightTop;
    final w = highlightWidth;
    final h = highlightHeight;
    if (l == null || t == null || w == null || h == null) return false;
    if (w < 0.06 || h < 0.06) return false;
    if (l < -0.05 || t < -0.05 || l + w > 1.05 || t + h > 1.05) return false;
    return true;
  }

  /// True when a highlight should be drawn (localized or strong zone fallback).
  ///
  /// Weak / closer-photo findings without Vision boxes skip the overlay so
  /// surface evidence does not invent a generic zone estimate. Zone estimates
  /// are reserved for High-severity, high-confidence calls only.
  bool get shouldShowSurfaceHighlight {
    if (hasLocalizedHighlight) return true;
    // The AI review says where it saw a problem; when it gives no box, the
    // app does not guess a fixed zone that can land on the wrong spot.
    if (fromAiReview) return false;
    if (needsCloserPhoto) return false;
    if (severity != 'High') return false;
    if (confidence < 86) return false;
    return true;
  }

  /// Cost string with planning-range framing for UI.
  ///
  /// Weak-evidence findings withhold a dollar range so reports stay trustworthy.
  /// The planning range without its "Planning range" label, for places
  /// that already show the label.
  String get planningCostValue {
    if (CostCopy.isWithheldRange(cost)) return _noRangeLabel;
    if (waitsOnSafetyCheck) {
      return '${CostCopy.compact(cost)}. ${CostCopy.fireOtherItemsNote}';
    }
    return CostCopy.compact(cost);
  }

  String get planningCostLabel {
    if (CostCopy.isWithheldRange(cost)) return _noRangeLabel;
    // In fire mode the range is listed once, under the estimate.
    if (waitsOnSafetyCheck) return CostCopy.fireOtherItemsNote;
    return CostCopy.labeled(cost);
  }

  /// What to say when there is no dollar range. An AI finding the model was
  /// sure of, but could not price from photos, is not "weak evidence".
  String get _noRangeLabel =>
      isFirePriority ||
          (fromAiReview && !needsCloserPhoto && confidence >= 65)
      ? CostCopy.notPriced
      : CostCopy.withheld;

  String get sourcePhotoDisplay {
    if (sourcePhotoLabel.trim().isNotEmpty) return sourcePhotoLabel.trim();
    if (photoIndex != null) return 'Photo ${photoIndex! + 1}';
    return 'Capture set';
  }

  int get severityRank {
    switch (severity) {
      case 'High':
        return 3;
      case 'Medium':
        return 2;
      default:
        return 1;
    }
  }

  // ── Report storytelling (clearer narrative for UI + PDF) ─────────────────

  /// True when UI should avoid definitive high-impact wording.
  ///
  /// High + strong confidence + no closer-photo flag may keep the stored title.
  bool get shouldSoftenTitle {
    if (needsCloserPhoto) return true;
    if (severity == 'High' && confidence >= 90) return false;
    return true;
  }

  /// Homeowner-facing finding name (presentation only — does not change [title]).
  ///
  /// Softens crack/settlement/missing-shingle style claims when evidence is not
  /// extremely strong, so first impressions feel calmer and more honest.
  String get homeownerTitle {
    final t = title.trim();
    if (t.isEmpty) return 'Exterior screening note';
    final lower = t.toLowerCase();
    if (isPossibleFireOnly) return _possibleFireTitle;

    // Rewrite engine classification labels before the "already hedged" path.
    // "Roof Surface Wear / Possible Impact" contains "possible" but is not a
    // homeowner-friendly title.
    final classified = _friendlyClassificationTitle(lower);
    if (classified != null) return classified;

    // Already hedged.
    if (lower.contains('possible') ||
        lower.contains('signs of') ||
        lower.contains('likely') ||
        lower.contains('may ') ||
        lower.contains('review') ||
        lower.contains('watch') ||
        lower.contains('risk')) {
      return t;
    }

    if (!shouldSoftenTitle) return t;

    if (lower.contains('foundation') &&
        (lower.contains('crack') || lower.contains('settlement'))) {
      return 'Possible foundation settlement signs';
    }
    if (lower.contains('missing') && lower.contains('shingle')) {
      return 'Possible missing or damaged shingles';
    }
    if (lower.contains('damaged shingle') ||
        (lower.contains('shingle') && lower.contains('damaged'))) {
      return 'Possible damaged shingles';
    }
    if ((lower.contains('cracked') || lower.contains('crack')) &&
        (lower.contains('siding') || lower.contains('cladding'))) {
      return 'Possible siding cracks';
    }
    if (lower.contains('structural')) {
      return 'Possible structural concern';
    }
    if (lower.startsWith('missing') ||
        lower.startsWith('damaged') ||
        lower.contains('failure')) {
      final rest = t[0].toLowerCase() + t.substring(1);
      return 'Possible $rest';
    }
    return t;
  }

  /// Maps dense engine titles onto calm homeowner language.
  static String? _friendlyClassificationTitle(String lower) {
    if (lower.contains('limited visibility') ||
        lower.contains('closer photo needed')) {
      return 'Need a clearer close-up';
    }
    // Dents or bruises that could be hail: worth calling possible damage.
    if (lower.contains('roof') &&
        lower.contains('possible impact') &&
        !lower.contains('gutter')) {
      return 'Possible roof surface damage';
    }
    // General weathering is wear, not damage.
    if (lower.contains('roof surface wear')) {
      return 'Roof surface wear';
    }
    if (lower.contains('granule') &&
        (lower.contains('roof') || lower.contains('shingle'))) {
      return 'Possible roof granule loss';
    }
    return null;
  }

  /// Short names for the standard finding titles, for tight places such as
  /// the saved-report card. The full title stays on the report itself.
  static const _shortTitles = {
    'missing / damaged shingles': 'Damaged shingles',
    'roof surface wear / possible impact': 'Possible roof damage',
    'roof surface wear': 'Roof wear',
    'shingle granule loss & aging': 'Aging shingles',
    'missing / broken roof tiles or panels': 'Broken roof tiles or panels',
    'chimney & step-flashing check': 'Chimney and flashing check',
    'possible gutter overflow': 'Possible gutter overflow',
    'drainage check': 'Drainage check',
    'water may be dumping near foundation': 'Water near the foundation',
    'eave, fascia & soffit review': 'Eaves and fascia check',
    'fascia / soffit moisture risk': 'Fascia or soffit moisture',
    'foundation crack / settlement signs': 'Foundation cracks',
    'foundation & grade review': 'Foundation check',
    'peeling / failing exterior paint': 'Peeling paint',
    'paint film aging': 'Aging paint',
    'cracked / damaged siding': 'Damaged siding',
    'mismatched / patched siding': 'Patched siding',
    'siding condition review': 'Siding check',
    'moisture staining on cladding': 'Water stains on walls',
    'exterior wiring / surface cables': 'Loose outside wiring',
    'heavy exterior wiring / cable clutter': 'Cable clutter',
    'window seal / flashing concern': 'Window seal problem',
    'window & opening inspection': 'Window or door check',
    'broken / damaged window glass': 'Broken window glass',
    'fire / smoke damage': 'Fire damage',
    'metal corrosion / rust staining': 'Rust on metal parts',
    'vegetation encroaching on structure': 'Plants touching the house',
    'landscape clearance recommended': 'Plants close to the house',
    'limited visibility — closer photo needed': 'Closer photo needed',
    'general exterior condition scan': 'Minor exterior concern',
    'surface distress detected': 'Surface wear',
  };

  /// [homeownerTitle] in a few words. Keeps its "Possible" when it has one.
  String get shortTitle {
    final long = homeownerTitle;
    if (isPossibleFireOnly) return long;
    final short = _shortTitles[title.trim().toLowerCase()];
    if (short == null) return long;
    return long.startsWith('Possible ') && !short.startsWith('Possible ')
        ? 'Possible ${short[0].toLowerCase()}${short.substring(1)}'
        : short;
  }

  /// Compact location for cards — secondary to the title.
  String get shortLocation {
    final loc = location.trim();
    if (loc.isEmpty ||
        loc.toLowerCase() == 'general area' ||
        loc.toLowerCase() == 'capture set') {
      return sourcePhotoDisplay;
    }
    if (loc.length <= 36) return loc;
    final cut = loc.split(RegExp('[·—–.]')).first.trim();
    if (cut.isNotEmpty && cut.length <= 40) return cut;
    return '${loc.substring(0, 34).trim()}…';
  }

  /// Compact planning-range chip (directional only — not a bid).
  String get shortPlanningRange {
    if (CostCopy.isWithheldRange(cost)) return _noRangeLabel;
    final cleaned = CostCopy.stripDecorations(cost);
    return cleaned.isEmpty ? _noRangeLabel : cleaned;
  }

  /// Plain-language finding name for story sentences.
  String get storyTitle {
    if (isPossibleFireOnly) return _possibleFireTitle;
    final t = title.trim();
    return t.isEmpty ? 'Exterior concern' : t;
  }

  /// What we found — short, homeowner-friendly (screening tone).
  ///
  /// Kept brief for the findings card; full context lives in surface evidence.
  String get storyWhat {
    final name = homeownerTitle.trim().isEmpty
        ? storyTitle
        : homeownerTitle.trim();
    final loc = location.trim();
    final locBit = loc.isEmpty ||
            loc.toLowerCase() == 'general area' ||
            loc.toLowerCase() == 'capture set'
        ? ''
        : _shortLocationBit(loc);

    if (needsCloserPhoto) {
      return '$name$locBit. Needs a clearer close-up before treating this as firm.';
    }
    if (confidence >= 85) {
      return '$name$locBit. Photo cues support this screening note.';
    }
    if (confidence >= 70) {
      return '$name$locBit. Useful for planning — screening only, not a diagnosis.';
    }
    return '$name$locBit. Watch item until a closer look confirms it.';
  }

  /// Compact location phrase for [storyWhat] (no long technical strings).
  static String _shortLocationBit(String loc) {
    final l = loc.trim();
    if (l.length <= 28) return ' · $l';
    // Prefer first clause before em dash / period.
    final cut = l.split(RegExp('[·—–.]')).first.trim();
    if (cut.isNotEmpty && cut.length <= 32) return ' · $cut';
    return ' · ${l.substring(0, 26).trim()}…';
  }

  /// Ground-level downspout / outlet finding (not roof-edge gutter clogging).
  bool get isGroundDrainageFinding {
    final key = '${title.toLowerCase()} ${location.toLowerCase()}';
    // Paint / siding near eaves is not a drainage finding.
    if (_isPaintOrSidingFindingKey(key)) return false;
    if (key.contains('dumping near foundation') ||
        key.contains('near foundation') ||
        key.contains('soil at grade') ||
        key.contains('ground outlets') ||
        key.contains('water leaving near') ||
        key.contains('water may be dumping')) {
      return true;
    }
    final ground =
        key.contains('downspout') ||
        key.contains('outlet') ||
        key.contains('discharge') ||
        key.contains('at grade');
    final eaveOverflow =
        key.contains('overflow') ||
        key.contains('clog') ||
        (key.contains('gutter') && key.contains('roof edge'));
    return ground && !eaveOverflow;
  }

  /// Roof-edge gutter / overflow finding.
  ///
  /// Bare "eave" in a paint location must not classify as drainage.
  bool get isEaveGutterFinding {
    final key = '${title.toLowerCase()} ${location.toLowerCase()}';
    if (isGroundDrainageFinding) return false;
    if (_isPaintOrSidingFindingKey(key)) return false;
    return key.contains('gutter') ||
        key.contains('overflow') ||
        key.contains('clog') ||
        key.contains('roof edge') ||
        (key.contains('drainage') && !key.contains('foundation')) ||
        (key.contains('downspout') && !key.contains('paint'));
  }

  /// Fascia or soffit damage named by the finding's own title.
  ///
  /// The title decides, not the location: Gemini often places a fascia
  /// finding at a "roof corner" or "roof edge", and that location word must
  /// not turn it into a roof-covering finding. Paint on fascia stays paint.
  bool get isFasciaSoffitFinding {
    final t = title.toLowerCase();
    return (t.contains('fascia') || t.contains('soffit')) &&
        !t.contains('paint') &&
        !t.contains('peel') &&
        !t.contains('coating');
  }

  static bool _isPaintOrSidingFindingKey(String key) {
    return key.contains('paint') ||
        key.contains('peel') ||
        key.contains('coating') ||
        key.contains('mismatched') ||
        (key.contains('siding') && !key.contains('gutter')) ||
        (key.contains('cladding') && !key.contains('gutter'));
  }

  /// Why it matters / impact if delayed.
  String get storyImpact {
    final key = '${title.toLowerCase()} ${location.toLowerCase()}';
    final system = () {
      if (isGroundDrainageFinding) {
        return 'Water that leaves too close to the house can wet the foundation, stain siding, and feed damp basements.';
      }
      // Paint/siding before bare "eave" — location may say "trim & eaves".
      if (key.contains('paint') || key.contains('peel') || key.contains('coating')) {
        return 'Failed coatings leave substrate open to UV and rain, accelerating future siding repairs.';
      }
      if (isEaveGutterFinding ||
          key.contains('gutter') ||
          key.contains('downspout') ||
          key.contains('overflow') ||
          (key.contains('eave') &&
              (key.contains('gutter') ||
                  key.contains('overflow') ||
                  key.contains('clog') ||
                  key.contains('drainage')))) {
        return 'Poor drainage can wet the foundation line, stain siding, and soften fascia.';
      }
      if (key.contains('roof') ||
          key.contains('shingle') ||
          key.contains('ridge')) {
        return 'Open roofing lets water reach underlayment and decking, then ceilings and attic framing.';
      }
      if (key.contains('foundation') ||
          key.contains('grade') ||
          key.contains('settlement')) {
        return 'Moisture at the base can widen cracks and invite basement or crawlspace dampness.';
      }
      if (key.contains('window') ||
          key.contains('seal') ||
          key.contains('caulk')) {
        return 'Failed seals invite drafts and hidden water at the rough opening.';
      }
      if (key.contains('mismatched') ||
          key.contains('patched') ||
          (key.contains('patch') && key.contains('siding'))) {
        return 'Mismatched or patched cladding often marks incomplete repairs; open board edges can still admit water behind the wall.';
      }
      if (key.contains('wiring') ||
          key.contains('cable clutter') ||
          (key.contains('cable') && key.contains('exterior'))) {
        return 'Surface cable runs clutter the elevation and can snag or hide unfinished exterior work that needs clean routing.';
      }
      if (key.contains('siding') || key.contains('cladding')) {
        return 'Damaged cladding can channel water behind the wall and grow the repair area.';
      }
      if (key.contains('chimney') || key.contains('flash')) {
        return 'Flashing gaps are a common leak path and often show later as interior stains.';
      }
      if (key.contains('fascia') ||
          key.contains('soffit') ||
          key.contains('rot')) {
        return 'Soft wood at the eaves usually means an active moisture source is still feeding it.';
      }
      if (key.contains('rust') || key.contains('corrosion')) {
        return 'Active corrosion weakens metal flashings and fasteners that protect openings.';
      }
      if (key.contains('vegetation')) {
        return 'Growth against the structure holds moisture on cladding and can lift roof edges over time.';
      }
      return 'Left alone, small exterior openings tend to grow with seasons and raise later repair scope.';
    }();

    if (waitsOnSafetyCheck) {
      return 'Impact if delayed: $system The safety check still comes first.';
    }
    if (isFirePriority) {
      return 'Impact if delayed: Fire can weaken framing in ways a photo can’t show, and rain through open areas adds water damage.';
    }
    final urgency = switch (severity) {
      'High' =>
        'Acting within 1–2 weeks usually costs less than waiting for secondary damage.',
      'Medium' =>
        'Scheduling within 30–60 days helps keep wear from spreading to neighboring materials.',
      _ =>
        'Low urgency now; early fixes still protect curb appeal and avoid a larger future scope.',
    };
    return 'Impact if delayed: $system $urgency';
  }

  /// Clear recommended next step.
  String get storyRecommendation {
    if (isPossibleFireOnly) {
      return 'Recommended: ${FireRules.possibleFireLine}';
    }
    if (waitsOnSafetyCheck) return 'Recommended: $afterSafetyCheckAdvice';
    if (needsCloserPhoto) {
      return 'Recommended: retake a sharp close-up of $storyTitle in good light, then re-run screening or show a pro.';
    }
    final steps = surfaceRepairSteps;
    if (steps.isNotEmpty) {
      final first = steps.first;
      return switch (severity) {
        'High' => 'Recommended this week for $storyTitle: $first',
        'Medium' => 'Recommended soon for $storyTitle: $first',
        _ =>
          'Recommended in the next maintenance cycle for $storyTitle: $first',
      };
    }
    return switch (severity) {
      'High' =>
        'Recommended: book a qualified exterior pro soon for $storyTitle and stop any active moisture source first.',
      'Medium' =>
        'Recommended: plan a repair window this season for $storyTitle and document the area with close-ups.',
      _ =>
        'Recommended: monitor $storyTitle and bundle with other exterior work when convenient.',
    };
  }

  /// FirstSign AI next-step line for finding cards — does not repeat the title.
  String get companionNextStep {
    if (isPossibleFireOnly) return FireRules.possibleFireLine;
    if (waitsOnSafetyCheck) return afterSafetyCheckAdvice;
    if (isFirePriority) return 'Address now: ${_fireRepairSteps.first}';
    if (needsCloserPhoto) {
      return 'A closer, well-lit photo would raise confidence before treating this as firm.';
    }
    if (confidence < 70) {
      return 'Viewing conditions limit confidence. Confirm on-site before scheduling work.';
    }
    final steps = surfaceRepairSteps;
    final first = steps.isEmpty ? '' : steps.first.trim();
    if (first.isNotEmpty) {
      return switch (severity) {
        'High' =>
          timeframe == FindingTimeframe.today
              ? 'Address now: $first'
              : 'Consider addressing this soon: $first',
        'Medium' => 'Plan this with seasonal exterior work: $first',
        _ => 'Monitor and bundle when convenient: $first',
      };
    }
    return switch (severity) {
      'High' =>
        'A qualified exterior pro can confirm this from the photo evidence.',
      'Medium' =>
        'Worth planning this season. Confirm on-site before booking work.',
      _ => 'No rush. Recheck after weather or with routine maintenance.',
    };
  }

  /// Single-paragraph insight for dense places (PDF lines, history).
  String get storyInsightParagraph {
    final showCost =
        cost.trim().isNotEmpty &&
        cost.toUpperCase() != 'TBD' &&
        !cost.toLowerCase().startsWith('tbd') &&
        cost.contains('\$') &&
        !waitsOnSafetyCheck &&
        !needsCloserPhoto &&
        confidence >= 70;
    final parts = <String>[
      storyWhat,
      storyImpact,
      storyRecommendation,
      if (showCost) '${CostCopy.labeled(cost)}. ${CostCopy.inlineNote}',
      if (!showCost && (needsCloserPhoto || confidence < 70)) CostCopy.withheld,
    ];
    return parts.join(' ');
  }

  /// Every house area this finding shows under: its own, plus the foundation
  /// when its name mentions it. A downspout finding called "Water may be
  /// dumping near foundation" must not leave the foundation reading as clear.
  Set<TwinZone> get relatedZones => {
    twinZone,
    if ('$title $homeownerTitle'.toLowerCase().contains('foundation'))
      TwinZone.foundation,
  };

  /// Map finding → digital twin zone for filtering / markers.
  TwinZone get twinZone {
    final key = '${title.toLowerCase()} ${location.toLowerCase()}';
    // Paint / cladding before bare "eave"/"fascia" location words.
    if (_isPaintOrSidingFindingKey(key) &&
        !isGroundDrainageFinding &&
        !isEaveGutterFinding) {
      return TwinZone.siding;
    }
    // Drainage before roof — "roof edge / gutters" is gutters, not shingles.
    if (isGroundDrainageFinding ||
        isEaveGutterFinding ||
        key.contains('gutter') ||
        key.contains('downspout') ||
        key.contains('overflow') ||
        (key.contains('eave') &&
            (key.contains('gutter') ||
                key.contains('overflow') ||
                key.contains('clog') ||
                key.contains('drainage'))) ||
        ((key.contains('fascia') || key.contains('soffit')) &&
            !key.contains('paint') &&
            !key.contains('peel'))) {
      return TwinZone.gutters;
    }
    if (key.contains('roof') ||
        key.contains('shingle') ||
        key.contains('ridge') ||
        key.contains('chimney') ||
        key.contains('flash')) {
      return TwinZone.roof;
    }
    if (key.contains('foundation') ||
        key.contains('grade') ||
        key.contains('settlement') ||
        key.contains('base')) {
      return TwinZone.foundation;
    }
    if (key.contains('window') ||
        key.contains('seal') ||
        key.contains('caulk') ||
        key.contains('door')) {
      return TwinZone.windows;
    }
    if (key.contains('siding') ||
        key.contains('paint') ||
        key.contains('cladding') ||
        key.contains('wall') ||
        key.contains('rust') ||
        key.contains('vegetation') ||
        key.contains('mismatched') ||
        key.contains('patched') ||
        key.contains('wiring') ||
        key.contains('cable')) {
      return TwinZone.siding;
    }
    return TwinZone.siding;
  }

  AnalysisIssue copyWith({
    String? title,
    String? location,
    String? severity,
    String? cost,
    int? confidence,
    String? insight,
    int? photoIndex,
    String? sourcePhotoLabel,
    bool? needsCloserPhoto,
    double? highlightLeft,
    double? highlightTop,
    double? highlightWidth,
    double? highlightHeight,
    List<SurfaceAttentionSample>? attentionSamples,
    bool clearHighlight = false,
    bool clearAttention = false,
    bool? fromAiReview,
    bool? waitsOnSafetyCheck,
  }) {
    return AnalysisIssue(
      title: title ?? this.title,
      location: location ?? this.location,
      severity: severity ?? this.severity,
      cost: cost ?? this.cost,
      confidence: confidence ?? this.confidence,
      insight: insight ?? this.insight,
      photoIndex: photoIndex ?? this.photoIndex,
      sourcePhotoLabel: sourcePhotoLabel ?? this.sourcePhotoLabel,
      needsCloserPhoto: needsCloserPhoto ?? this.needsCloserPhoto,
      highlightLeft: clearHighlight
          ? null
          : (highlightLeft ?? this.highlightLeft),
      highlightTop: clearHighlight ? null : (highlightTop ?? this.highlightTop),
      highlightWidth: clearHighlight
          ? null
          : (highlightWidth ?? this.highlightWidth),
      highlightHeight: clearHighlight
          ? null
          : (highlightHeight ?? this.highlightHeight),
      attentionSamples: clearAttention
          ? null
          : (attentionSamples ?? this.attentionSamples),
      fromAiReview: fromAiReview ?? this.fromAiReview,
      waitsOnSafetyCheck: waitsOnSafetyCheck ?? this.waitsOnSafetyCheck,
    );
  }

  /// Attention used by the Confidence tab for [region] (or [surfaceHighlight]).
  SurfaceAttentionField attentionField({Rect? region}) {
    return SurfaceAttentionField.resolve(
      pipelineSamples: attentionSamples,
      region: region ?? surfaceHighlight,
      seed: forensicMaskSeed,
    );
  }

  /// Short zone label for the photo callout.
  String get surfaceZoneLabel {
    final key = '${title.toLowerCase()} ${location.toLowerCase()}';
    if (isGroundDrainageFinding) {
      return 'Downspout / ground outlet';
    }
    if (key.contains('paint') || key.contains('peel') || key.contains('coating')) {
      return 'Paint / coating';
    }
    if (isEaveGutterFinding ||
        key.contains('gutter') ||
        key.contains('downspout') ||
        key.contains('overflow') ||
        (key.contains('eave') &&
            (key.contains('gutter') ||
                key.contains('overflow') ||
                key.contains('clog') ||
                key.contains('drainage')))) {
      return 'Gutter / roof edge';
    }
    if (isFasciaSoffitFinding) return 'Fascia / soffit';
    if (key.contains('roof') ||
        key.contains('shingle') ||
        key.contains('ridge')) {
      return 'Roof area';
    }
    if (key.contains('fascia') ||
        key.contains('soffit') ||
        key.contains('rot')) {
      return 'Fascia / soffit';
    }
    if (key.contains('foundation') ||
        key.contains('base') ||
        key.contains('grade')) {
      return 'Foundation';
    }
    if (key.contains('window') ||
        key.contains('seal') ||
        key.contains('caulk')) {
      return 'Window / seal';
    }
    if (key.contains('wiring') || key.contains('cable clutter')) {
      return 'Wall / wiring';
    }
    if (key.contains('siding') ||
        key.contains('wall') ||
        key.contains('mismatched') ||
        key.contains('patched')) {
      return 'Siding / wall';
    }
    if (key.contains('chimney') || key.contains('flash')) {
      return 'Chimney / flashing';
    }
    if (key.contains('rust') ||
        key.contains('metal') ||
        key.contains('corrosion')) {
      return 'Metal / corrosion';
    }
    return location;
  }

  /// When this finding should be handled. The report's Recommended Timeline
  /// and the finding's priority line both read this, so they always agree.
  FindingTimeframe get timeframe {
    if (isFirePriority) return FindingTimeframe.today;
    if (isPossibleFireOnly) return FindingTimeframe.within30Days;
    switch (severity) {
      case 'High':
        if (waitsOnSafetyCheck) return FindingTimeframe.within30Days;
        return needsCloserPhoto || confidence >= 85
            ? FindingTimeframe.today
            : FindingTimeframe.within30Days;
      case 'Medium':
        return FindingTimeframe.within6Months;
      default:
        return FindingTimeframe.within12Months;
    }
  }

  /// Priority wording, matching the timeline bucket from [timeframe].
  String get surfaceTimeline {
    if (waitsOnSafetyCheck) return 'After the safety check';
    if (isFirePriority) return 'Address now';
    if (isPossibleFireOnly) return 'Have a pro confirm';
    switch (timeframe) {
      case FindingTimeframe.today:
        return needsCloserPhoto
            ? 'Check now with a closer photo'
            : 'Address now';
      case FindingTimeframe.within30Days:
        return 'Address within 1–2 weeks';
      case FindingTimeframe.within6Months:
        return 'Plan within 6 months';
      case FindingTimeframe.within12Months:
        return 'Bundle with yearly maintenance';
    }
  }

  /// Fire, smoke or burned-through damage ("Fire / Smoke Damage").
  bool get isFireDamageFinding {
    final t = title.toLowerCase();
    return t.contains('fire') || t.contains('smoke');
  }

  /// A fire or smoke finding certain enough to put the report in fire mode.
  bool get isConfirmedFire =>
      isFireDamageFinding && confidence >= FireRules.minConfidence;

  /// The AI's own words describe a burned-through roof, charred framing,
  /// open sky or collapse from fire. Stock text never counts.
  bool get describesBurnThrough =>
      fromAiReview &&
      FireRules.describesBurnThrough(
        '$location. $insight',
        fireSeen: isFireDamageFinding,
      );

  /// Fire that comes before everything else in the report.
  bool get isFirePriority => isConfirmedFire || describesBurnThrough;

  /// A fire finding too uncertain for fire mode: shown as a normal finding
  /// that asks for a pro to confirm it.
  bool get isPossibleFireOnly => isFireDamageFinding && !isFirePriority;

  static const _possibleFireTitle = 'Possible fire / smoke damage';

  /// Due today and clear enough to act on. Burn-through counts even when
  /// the AI would like a closer photo: nobody should go take one.
  bool get isActNow =>
      timeframe == FindingTimeframe.today &&
      (!needsCloserPhoto || isFirePriority);

  /// Fire-mode order: 0 fire and structural, 1 openings that let water in,
  /// 2 hazards to people, 3 everything else.
  int get fireModeRank {
    if (isFireDamageFinding || isFirePriority) return 0;
    final t = title.toLowerCase();
    if (t.contains('structural') ||
        (t.contains('foundation') &&
            (t.contains('crack') || t.contains('settlement')))) {
      return 0;
    }
    if ((t.contains('window') || t.contains('glass')) &&
        (t.contains('broken') || t.contains('damaged'))) {
      return 1;
    }
    if ((t.contains('missing') || t.contains('broken')) &&
        (t.contains('shingle') || t.contains('roof'))) {
      return 1;
    }
    final said = fromAiReview ? insight.toLowerCase() : '';
    if (isTornSidingFinding ||
        RegExp(
          r'\b(?:hanging|dangling|loose glass|could fall|may fall)\b',
        ).hasMatch(said)) {
      return 2;
    }
    return 3;
  }

  /// What to do about this item once the fire safety check is done.
  String get afterSafetyCheckAdvice {
    const once = 'once a pro says the house is safe to approach.';
    final t = title.toLowerCase();
    if ((t.contains('window') || t.contains('glass')) &&
        (t.contains('broken') || t.contains('damaged'))) {
      return 'Board up the window $once';
    }
    if (isTornSidingFinding || (fireModeRank == 2 && t.contains('siding'))) {
      return 'Have loose siding removed $once';
    }
    if (t.contains('roof') || t.contains('shingle')) {
      return 'Have open roof areas covered $once';
    }
    if (fireModeRank == 0) {
      return 'Ask the structural engineer to look at this during the safety check.';
    }
    return 'Look at this again $once';
  }

  /// Siding the AI describes as torn, loose, hanging, missing, warped or
  /// melted rather than cracked. "Cracked / Damaged Siding" is the only
  /// title for both, so the AI's own words decide which it is.
  bool get isTornSidingFinding {
    if (!fromAiReview) return false;
    if (!title.toLowerCase().contains('damaged siding')) return false;
    final s = insight.toLowerCase();
    if (s.contains('crack')) return false;
    const words = [
      'torn',
      'tear',
      'ripped',
      'hanging',
      'missing',
      'loose',
      'detached',
      'pulled off',
      'blown off',
      'fallen',
      'warp',
      'buckl',
      'melt',
    ];
    return words.any(s.contains);
  }

  /// Roof covering that is not shingles, from the title or the AI's own
  /// words: "Roof tiles", "Slate roof" or "Metal roofing". Null for shingle
  /// roofs or when nothing says.
  String? get roofTypeFromWords {
    final t = title.toLowerCase();
    if (!t.contains('roof') || isFasciaSoffitFinding) return null;
    final words = '$t ${fromAiReview ? insight.toLowerCase() : ''}';
    if (words.contains('shingle')) return null;
    if (words.contains('slate')) return 'Slate roof';
    if (words.contains('metal panel') ||
        words.contains('metal roof') ||
        words.contains('standing seam')) {
      return 'Metal roofing';
    }
    if (words.contains('tile')) return 'Roof tiles';
    return null;
  }

  /// A tile, slate or metal roof finding, which must not get shingle wording.
  bool get isNonShingleRoofFinding => roofTypeFromWords != null;

  /// Material named in the AI's own description, when it names one.
  String? get _materialFromInsight {
    if (!fromAiReview) return null;
    final s = insight.toLowerCase();
    if (s.contains('vinyl')) return 'Vinyl siding';
    if (s.contains('fiber cement') ||
        s.contains('fiber-cement') ||
        s.contains('hardie')) {
      return 'Fiber-cement cladding';
    }
    if (s.contains('stucco')) return 'Stucco / EIFS';
    if (s.contains('brick') || s.contains('masonry')) {
      return 'Masonry / brick';
    }
    if (s.contains('wood siding') ||
        s.contains('clapboard') ||
        s.contains('cedar')) {
      return 'Wood siding';
    }
    return null;
  }

  // ── Forensic Surface Evidence (premium analysis panel) ───────────────────

  /// Primary human-readable confidence (percent is secondary in UI).
  ///
  /// High Confidence · Moderate Confidence · Limited Visibility
  String get forensicConfidenceTitle {
    if (needsCloserPhoto || confidence < 65) return 'Limited Visibility';
    // Zone-only drainage estimates should not read as highly certain.
    if (!hasLocalizedHighlight &&
        (isGroundDrainageFinding || isEaveGutterFinding) &&
        confidence < 88) {
      return 'Moderate Confidence';
    }
    if (confidence < 80) return 'Moderate Confidence';
    return 'High Confidence';
  }

  /// One-line plain-English confidence framing.
  String get forensicConfidenceSubtitle {
    if (needsCloserPhoto || confidence < 65) {
      return 'The photo is hard to read — a closer shot would help.';
    }
    if (confidence < 80) {
      return 'Something shows up in the photo, but it is not crystal clear.';
    }
    if (hasLocalizedHighlight) {
      return 'Clear clues in a specific part of this photo.';
    }
    return 'Clues in this general area of the house (rough estimate only).';
  }

  /// Factors that can reduce model certainty (honest XAI).
  List<String> get forensicConfidenceLimiters {
    final out = <String>[];
    final key =
        '${title.toLowerCase()} ${location.toLowerCase()} ${insight.toLowerCase()}';
    if (needsCloserPhoto) {
      out.add('Too far away or soft focus — hard to see surface detail');
    }
    if (confidence < 80) {
      out.add('Mixed textures or something blocking the view');
    }
    if (key.contains('shadow') || key.contains('shade') || confidence < 75) {
      out.add('Shadows can look like stains or damage');
    }
    if (key.contains('tree') ||
        key.contains('vegetation') ||
        key.contains('plant') ||
        key.contains('leaf')) {
      out.add('Plants near the house can hide or look like surface damage');
    }
    // Only speak of a marked area when the photo actually shows one.
    final zoneOnly = !hasLocalizedHighlight && shouldShowSurfaceHighlight;
    if (key.contains('angle') || key.contains('oblique') || zoneOnly) {
      out.add('Camera angle — the marked area is an estimate, not a survey');
    }
    if (zoneOnly) {
      out.add('Rough area only — not a tight box around a clear object');
    }
    if (isGroundDrainageFinding &&
        (key.contains('eave') ||
            key.contains('overflow') ||
            key.contains('clog'))) {
      out.add('Ground-level photo — not proof of a clogged roof gutter');
    }
    // Nothing specific limits this one: say nothing rather than repeat the
    // report's screening notice.
    // De-dupe, cap.
    final seen = <String>{};
    return out.where(seen.add).take(4).toList();
  }

  /// Short damage taxonomy for the forensic panel.
  String get forensicDamageType {
    final key = '${title.toLowerCase()} ${location.toLowerCase()}';
    // Fascia/soffit by title: a location "at the gutter" is where, not what.
    if (isFasciaSoffitFinding) {
      return title.toLowerCase().contains('moisture')
          ? 'Soft or rotting wood'
          : 'Loose or damaged trim';
    }
    if (isFireDamageFinding) return 'Fire / smoke damage';
    if (isNonShingleRoofFinding) {
      final s = '${title.toLowerCase()} ${insight.toLowerCase()}';
      final broken = const [
        'broken',
        'missing',
        'crack',
        'slipped',
        'displaced',
        'lifted',
        'loose',
      ].any(s.contains);
      if (!broken) return 'Worn roof covering';
      return roofTypeFromWords == 'Metal roofing'
          ? 'Damaged or missing metal panels'
          : 'Broken or missing roof tiles';
    }
    // The AI said torn or hanging, not cracked: "crack" in the title is not
    // what it saw.
    if (isTornSidingFinding) return 'Torn, loose or missing siding';
    if (key.contains('missing') && key.contains('shingle')) {
      return 'Missing or lifted shingles';
    }
    if (key.contains('granule') || key.contains('aging')) {
      return 'Worn shingles / granule loss';
    }
    if (key.contains('crack') && key.contains('foundation')) {
      return 'Possible foundation crack';
    }
    if (key.contains('window') &&
        (key.contains('broken') ||
            key.contains('shatter') ||
            key.contains('glass') ||
            key.contains('damaged'))) {
      return 'Broken / damaged glazing';
    }
    if (key.contains('crack') || key.contains('fracture')) {
      return 'Crack line';
    }
    if (key.contains('peel') || key.contains('paint')) {
      return 'Peeling paint';
    }
    if (isGroundDrainageFinding) {
      return 'Water near foundation / downspout outlet';
    }
    if (key.contains('gutter') ||
        key.contains('overflow') ||
        key.contains('drainage') ||
        key.contains('downspout')) {
      return 'Gutter / drainage issue';
    }
    if (key.contains('rot') || key.contains('soft')) {
      return 'Soft or rotting wood';
    }
    if (key.contains('stain') ||
        key.contains('moisture') ||
        key.contains('mold')) {
      return 'Moisture staining';
    }
    if (key.contains('rust') || key.contains('corrosion')) {
      return 'Corrosion / oxidation';
    }
    if (key.contains('seal') || key.contains('caulk') || key.contains('gap')) {
      return 'Seal failure / open joint';
    }
    if (key.contains('warp') || key.contains('buckl')) {
      return 'Warping / deformation';
    }
    if (key.contains('siding') || key.contains('cladding')) {
      return 'Cladding surface defect';
    }
    if (key.contains('roof') || key.contains('shingle')) {
      return 'Roof surface defect';
    }
    return homeownerTitle;
  }

  /// Primary exterior material inferred from finding context.
  String get forensicAffectedMaterial {
    final key = '${title.toLowerCase()} ${location.toLowerCase()}';
    // A fascia/soffit title wins over a "roof corner" location.
    if (isFasciaSoffitFinding) return 'Wood trim / fascia';
    // A window title wins over a "side wall" location.
    final t = title.toLowerCase();
    if (t.contains('window') || t.contains('glass')) return 'Window assembly';
    if (isFireDamageFinding) {
      return _materialFromInsight ?? 'Fire-damaged materials';
    }
    // Drainage first — "roof edge / gutters" must not become "Roof covering".
    if (isGroundDrainageFinding) {
      return 'Downspout outlet / grade';
    }
    if (isEaveGutterFinding ||
        key.contains('gutter') ||
        key.contains('downspout') ||
        key.contains('overflow') ||
        key.contains('drainage')) {
      return 'Gutter / downspout';
    }
    final roofType = roofTypeFromWords;
    if (roofType != null) return roofType;
    if (key.contains('shingle') || key.contains('asphalt')) {
      return 'Asphalt shingle';
    }
    if (key.contains('metal roof') || key.contains('standing seam')) {
      return 'Metal roofing';
    }
    if (key.contains('roof')) return 'Roof covering';
    if (key.contains('vinyl')) return 'Vinyl siding';
    if (key.contains('fiber') || key.contains('cement')) {
      return 'Fiber-cement cladding';
    }
    if (key.contains('stucco')) return 'Stucco / EIFS';
    if (key.contains('brick') || key.contains('masonry')) {
      return 'Masonry / brick';
    }
    if (key.contains('wood') ||
        key.contains('trim') ||
        key.contains('fascia')) {
      return 'Wood trim / fascia';
    }
    if (key.contains('siding') ||
        key.contains('paint') ||
        key.contains('wall')) {
      return _materialFromInsight ?? 'Exterior cladding';
    }
    if (key.contains('window') || key.contains('glass')) {
      return 'Window assembly';
    }
    if (key.contains('foundation') || key.contains('concrete')) {
      return 'Concrete / foundation';
    }
    if (key.contains('flash')) return 'Metal flashing';
    return 'Exterior surface';
  }

  /// Detection quality tier for forensic panel.
  String get forensicDetectionQuality {
    if (hasLocalizedHighlight && confidence >= 88 && !needsCloserPhoto) {
      return 'High — clear spot in the photo';
    }
    if (hasLocalizedHighlight && confidence >= 75) {
      return 'Good — area marked in the photo';
    }
    if (confidence >= 80 && !needsCloserPhoto) {
      return 'Solid — general area only (estimate)';
    }
    if (needsCloserPhoto || confidence < 70) {
      return 'Limited — needs closer photos';
    }
    return 'Moderate — photo screening only';
  }

  /// Approximate damaged area using highlight size + zone scale heuristics.
  ///
  /// Screening estimate only — not a surveyed measurement.
  String get forensicEstimatedSize {
    // An AI box shows where the damage is, not how big it is: the photo's
    // real-world width is unknown, so no square-foot guess.
    if (fromAiReview) return 'Not measured from photos';
    final r = surfaceHighlight;
    if (r == Rect.zero || !shouldShowSurfaceHighlight) {
      return 'Not measured — retake for scale';
    }
    final key = '${title.toLowerCase()} ${location.toLowerCase()}';
    // Assumed real-world span of the photo FOV (feet) by system.
    final double spanFt;
    if (isFasciaSoffitFinding) {
      spanFt = 36;
    } else if (key.contains('roof') ||
        key.contains('shingle') ||
        key.contains('ridge')) {
      spanFt = 32;
    } else if (key.contains('foundation') || key.contains('grade')) {
      spanFt = 28;
    } else if (isGroundDrainageFinding) {
      spanFt = 22;
    } else if (key.contains('gutter') || key.contains('eave')) {
      spanFt = 36;
    } else if (key.contains('window')) {
      spanFt = 18;
    } else {
      spanFt = 26;
    }
    final wFt = r.width * spanFt;
    final hFt = r.height * spanFt * 0.75;
    final area = wFt * hFt;
    if (area < 0.8) {
      final wIn = (wFt * 12).clamp(2.0, 48.0);
      final hIn = (hFt * 12).clamp(2.0, 48.0);
      return '~${wIn.toStringAsFixed(0)}×${hIn.toStringAsFixed(0)} in (est.)';
    }
    if (area < 12) {
      return '~${wFt.toStringAsFixed(1)}×${hFt.toStringAsFixed(1)} ft (est.)';
    }
    return '~${area.toStringAsFixed(0)} sq ft surface (est.)';
  }

  /// Suggested next capture angle when confidence is weak.
  String get forensicRetakeAngleHint {
    final key = '${title.toLowerCase()} ${location.toLowerCase()}';
    if (isGroundDrainageFinding) {
      return 'Photograph the downspout end at ground level, plus the wet soil or splash zone after rain.';
    }
    if (isEaveGutterFinding ||
        key.contains('gutter') ||
        key.contains('eave') ||
        key.contains('fascia') ||
        key.contains('overflow')) {
      return 'Stand closer to the roof edge and shoot along the gutter so hangers and any overflow stains show.';
    }
    if (key.contains('roof') || key.contains('shingle')) {
      return 'Take a closer shot of the worn area in even daylight. Stay on the ground — no climbing.';
    }
    if (key.contains('foundation') || key.contains('crack')) {
      return 'Take a tight close-up of the crack with a coin for scale, plus a wider shot of the wall base.';
    }
    if (key.contains('window') || key.contains('seal')) {
      return 'Fill the frame with the sill and corner seals; avoid heavy backlight.';
    }
    if (key.contains('siding') || key.contains('paint')) {
      return 'Shoot a straight-on close-up of the worst board, then a wider wall shot for context.';
    }
    return 'Retake a sharp, well-lit close-up from a straight-on angle.';
  }

  /// Visual cues the AI is responding to (plain-English “why detected”).
  ///
  /// Phrased as observable photo evidence — not internal model claims.
  List<String> get forensicVisualCues {
    // An AI finding comes with the model's own description ([insight]);
    // stock cues for the title could describe things it never saw, such as
    // shingles on a metal roof.
    if (fromAiReview && insight.trim().isNotEmpty) return const [];
    final key = '${title.toLowerCase()} ${location.toLowerCase()}';
    final cues = <String>[];
    // Paint / cladding BEFORE bare "eave" matches — paint locations often say
    // "trim & eaves" and must never inherit gutter overflow chips.
    if (_isPaintOrSidingFindingKey(key) &&
        !isGroundDrainageFinding &&
        !isEaveGutterFinding) {
      if (key.contains('paint') ||
          key.contains('peel') ||
          key.contains('coating') ||
          key.contains('film')) {
        cues.addAll(const [
          'Paint that is peeling or flaking',
          'Bare wood or substrate under failed coating',
          'Blistered or lifted film on wall or trim',
          'Discolored patches where coating is wearing thin',
        ]);
      } else {
        cues.addAll(const [
          'Color that does not match nearby boards',
          'Boards that look warped or lifted at the edge',
          'Discolored patches on the wall',
          'Uneven joints or patch lines on cladding',
        ]);
      }
    } else if (isGroundDrainageFinding) {
      // Drainage first — "roof edge / gutters" must not fall into roof cues.
      cues.addAll(const [
        'Pipes or downspout ends near the ground',
        'Wet or muddy soil near the foundation',
        'Water leaving close to the house wall',
        'Splash or staining at the outlet area',
      ]);
    } else if (isEaveGutterFinding ||
        key.contains('gutter') ||
        key.contains('downspout') ||
        key.contains('overflow') ||
        (key.contains('eave') &&
            (key.contains('gutter') ||
                key.contains('overflow') ||
                key.contains('clog') ||
                key.contains('drainage'))) ||
        (key.contains('drainage') && !_isPaintOrSidingFindingKey(key))) {
      cues.addAll(const [
        'Uneven or stained spots along the gutter line',
        'Marks that may mean water spilled over the edge',
        'Gutter that looks out of line with the wall',
        'Leaves or debris near the roof edge',
      ]);
    } else if (key.contains('roof') || key.contains('shingle')) {
      cues.addAll(const [
        'Worn or uneven spots in the shingles',
        'Edges that look lifted, missing, or broken',
        'Color that does not match nearby shingles',
        'Darker patches that may mean wear or exposure',
      ]);
    } else if (key.contains('foundation') || key.contains('crack')) {
      cues.addAll(const [
        'A crack line near the base of the wall',
        'Shadow that follows a crack path',
        'Broken texture in concrete or masonry',
        'Damp-looking stains near the ground',
      ]);
    } else if (key.contains('window') ||
        key.contains('glass') ||
        key.contains('glazing') ||
        key.contains('seal')) {
      if (key.contains('broken') ||
          key.contains('shatter') ||
          key.contains('cracked glass') ||
          key.contains('damaged window')) {
        cues.addAll(const [
          'Broken or shattered glass in the opening',
          'Sharp edges or missing pane sections',
          'Damage focused on the window unit',
          'Frame or sash that may be stressed near the break',
        ]);
      } else {
        cues.addAll(const [
          'Gaps in the seal around the window',
          'Stains under the sill or at the corners',
          'Uneven gap along the frame',
          'Caulk that looks cracked or missing',
        ]);
      }
    } else if (key.contains('rust') || key.contains('corrosion')) {
      cues.addAll(const [
        'Orange or brown rust color on metal',
        'Flaking or pitted metal surface',
        'Stains running onto nearby materials',
      ]);
    } else {
      cues.addAll(const [
        'A worn or uneven spot on the surface',
        'Color that does not match nearby material',
        'Edges that look broken or out of place',
        'Wear focused in one area of the photo',
      ]);
    }
    return cues;
  }

  /// Plain-English AI reasoning for the forensic panel (grounded claims only).
  ///
  /// Short enough to scan in the evidence sheet — retake / repair details live
  /// in their own sections below.
  String get forensicAiReasoning {
    if (fromAiReview && insight.trim().isNotEmpty) {
      final said = insight.trim();
      final sentence = RegExp(r'[.!?]$').hasMatch(said) ? said : '$said.';
      final base = sentence;
      if (forensicConfidenceTitle == 'Limited Visibility' || needsCloserPhoto) {
        return '$base $forensicRetakeAngleHint';
      }
      return base;
    }
    final cues = forensicVisualCues.take(2).join(', and ').toLowerCase();
    final kind = forensicDamageType.toLowerCase();
    final material = forensicAffectedMaterial.toLowerCase();
    final region = hasLocalizedHighlight
        ? 'A marked area in the photo'
        : 'A general area in the photo (rough zone only)';
    final base =
        '$region may relate to $kind on $material. '
        'What stood out: $cues. '
        'Photo screening only — not an inspection of hidden structure.';
    if (forensicConfidenceTitle == 'Limited Visibility' || needsCloserPhoto) {
      return '$base $forensicRetakeAngleHint';
    }
    return base;
  }

  /// Stable organic mask seed for contour generation (not a crude box).
  int get forensicMaskSeed =>
      Object.hash(title, location, highlightLeft, highlightTop, photoIndex);

  /// Practical repair checklist for the surface-evidence sheet.
  ///
  /// Order matters: paint/siding/roof must not fall into drainage steps just
  /// because the location mentions "eave" or "roof edge".
  List<String> get surfaceRepairSteps {
    final t = '${title.toLowerCase()} ${location.toLowerCase()}';
    final isPaint =
        t.contains('paint') || t.contains('peel') || t.contains('coating');
    final isSidingSurface =
        t.contains('siding') ||
        t.contains('cladding') ||
        t.contains('mismatched') ||
        t.contains('patched') ||
        (t.contains('patch') && t.contains('board'));
    final isRoofSurface =
        !isFasciaSoffitFinding &&
        (t.contains('shingle') ||
            t.contains('ridge') ||
            (t.contains('roof') &&
                !t.contains('roof edge') &&
                !isEaveGutterFinding &&
                !isGroundDrainageFinding));
    final isBrokenGlass =
        (t.contains('window') || t.contains('glass') || t.contains('glazing')) &&
        (t.contains('broken') ||
            t.contains('shatter') ||
            t.contains('damaged window') ||
            t.contains('damaged glass'));

    if (isPossibleFireOnly) {
      return const [
        FireRules.possibleFireLine,
        'Keep clear of the area until someone has looked at it.',
      ];
    }
    if (waitsOnSafetyCheck) {
      return [
        afterSafetyCheckAdvice,
        'Ask the restoration contractor if this is part of the fire repair.',
      ];
    }
    if (isFirePriority) return _fireRepairSteps;

    // Broken glazing — not cladding board repairs.
    if (isBrokenGlass) {
      return const [
        'Keep people and pets away from sharp glass until the opening is secured.',
        'Temporary board or film the opening if weather is coming.',
        'Schedule glass or full sash replacement with a licensed glazier.',
        'Check the frame and seals for damage that let the pane fail.',
      ];
    }
    if (isTornSidingFinding) return _tornSidingRepairSteps;

    // Paint / coating first — location may say "eaves" without being drainage.
    if (isPaint && !isEaveGutterFinding && !isGroundDrainageFinding) {
      return const [
        'Scrape loose paint and sand to a firm feathered edge.',
        'Wash the surface; spot-prime bare wood or fiber cement.',
        'Apply two coats of exterior-grade finish matched to the elevation.',
        'Caulk butt joints and trim so moisture cannot re-enter behind the coating.',
      ];
    }
    if (isSidingSurface && !isEaveGutterFinding && !isGroundDrainageFinding) {
      if (t.contains('mismatched') ||
          t.contains('patched') ||
          (t.contains('patch') && t.contains('siding'))) {
        return const [
          'Map the full color-block / replacement board area on that elevation.',
          'Match course height, profile, and finish to the surrounding cladding where practical.',
          'Seal board edges, butt joints, and penetrations after replacement.',
          'Re-check the elevation after the next heavy rain for open seams.',
        ];
      }
      // Crack / damaged cladding — never paint-scrape steps unless paint failure
      // is the actual finding (handled above via isPaint).
      if (t.contains('crack') ||
          t.contains('damaged siding') ||
          t.contains('damaged cladding') ||
          (t.contains('damaged') && t.contains('siding'))) {
        return const [
          'Mark crack length and width on the damaged courses for a monitoring baseline.',
          'Replace cracked boards or courses; do not only caulk over open cladding gaps.',
          'Reseal butt joints, corners, and penetrations after the repair.',
          'Recheck after the next heavy rain for water behind the wall assembly.',
        ];
      }
      if (t.contains('moisture') || t.contains('stain') || t.contains('mildew')) {
        return const [
          'Soft-wash organic growth; keep pressure low on fiber cement and vinyl.',
          'Trim vegetation and redirect irrigation spray off the wall face.',
          'Check for leak paths at windows, flashing, and grade splash-back.',
          'Recheck the elevation after drying for remaining dark blotches.',
        ];
      }
      // Soft "Siding Condition Review" — inspect/monitor, not paint scrape.
      return const [
        'Walk the elevation and note buckling, open butt joints, or missing pieces.',
        'Photograph problem courses straight-on in good light for a closer retake.',
        'Keep soil and mulch below cladding; clear splash-back at the base.',
        'Schedule a cladding pro if joints stay open or boards feel soft.',
      ];
    }
    // Fascia/soffit by title before drainage and roof: Gemini often places it
    // at a "roof corner" or "roof edge", which is where, not what.
    if (isFasciaSoffitFinding) return _fasciaRepairSteps;
    // Tile, slate and metal roofs: no shingle, tab or pipe-boot steps.
    if (isNonShingleRoofFinding) {
      return roofTypeFromWords == 'Metal roofing'
          ? _metalRoofRepairSteps
          : _tileRoofRepairSteps;
    }
    if (isGroundDrainageFinding ||
        (t.contains('downspout') &&
            (t.contains('outlet') ||
                t.contains('grade') ||
                t.contains('foundation') ||
                t.contains('dumping'))) ||
        t.contains('water may be dumping')) {
      return const [
        'After rain, check where water leaves the downspout or pipe.',
        'Extend outlets 4–6 ft from the foundation where practical.',
        'Clear mud, leaves, or splash blocks that trap water at the wall.',
        'Make sure soil slopes away from the house so water does not pool.',
      ];
    }
    // Gutter overflow only when this finding is drainage — not bare "eave" paint.
    if (isEaveGutterFinding ||
        t.contains('gutter') ||
        t.contains('overflow') ||
        (t.contains('downspout') && !isPaint)) {
      return const [
        'Clear leaves and sediment from gutters, hangers, and downspout elbows.',
        'Confirm the gutter slopes toward the outlets; re-secure loose hangers.',
        'Extend downspouts 4–6 ft from the foundation where practical.',
        'Add guards or schedule seasonal cleans if overflow keeps returning.',
      ];
    }
    if (isRoofSurface || t.contains('shingle') || t.contains('ridge')) {
      return const [
        'Walk (or drone) ridges, valleys, and windward slopes; note missing tabs and soft spots.',
        'Replace damaged shingles and inspect underlayment where wet or dark.',
        'Clear debris from valleys; reseal pipe boots and step flashing as needed.',
        'If decking feels soft, stop DIY patches and book a licensed roofer.',
      ];
    }
    if (t.contains('wiring') ||
        t.contains('cable clutter') ||
        (t.contains('cable') && t.contains('exterior'))) {
      return const [
        'Do not cut or disconnect unknown exterior cables.',
        'Photograph entry points, junctions, and where runs enter the wall.',
        'Have a licensed electrician secure, consolidate, or conduit-route surface runs.',
        'After re-routing, reseal wall penetrations against water intrusion.',
      ];
    }
    if (t.contains('window') || t.contains('seal') || t.contains('caulk')) {
      return const [
        'Cut out failed caulk and clean dust/oil from the joint.',
        'Apply backer rod if the gap is deep, then exterior-grade sealant.',
        'Tool a smooth fillet; keep weep holes open at the sill.',
        'After the next rain, check for dampness at interior reveals.',
      ];
    }
    if (t.contains('foundation') || t.contains('crack') || t.contains('base')) {
      return const [
        'Measure and photo crack width/length for a monitoring baseline.',
        'Seal hairline cracks with masonry-compatible sealant or epoxy.',
        'Improve grade and downspout discharge so water flows away from the wall.',
        'Call a structural pro for wide, stepped, or rapidly growing cracks.',
      ];
    }
    if (t.contains('chimney') || t.contains('flash')) {
      return const [
        'Inspect step flashing and counter-flashing for gaps or rust.',
        'Repoint loose mortar; seal or recast a cracked crown.',
        'Confirm cricket/saddle drainage on the uphill roof side if present.',
        'Have a roofer water-test after repairs if interior stains exist.',
      ];
    }
    if (t.contains('rust') || t.contains('metal') || t.contains('corrosion')) {
      return const [
        'Wire-brush loose rust to sound metal; wipe clean.',
        'Treat remaining oxide with a rust converter if recommended.',
        'Prime and topcoat with metal-rated exterior paint.',
        'Replace heavily corroded fasteners, vents, or flashings.',
      ];
    }
    if (t.contains('fascia') || t.contains('soffit') || t.contains('rot')) {
      return _fasciaRepairSteps;
    }
    return const [
      'Document the area with clear, well-lit close-up photos.',
      'Stop active moisture sources (gutters, seals, grading) first.',
      'Repair or replace damaged material with exterior-rated products.',
      'Refinish and reseal; re-check after the next heavy rain.',
    ];
  }

  static const _tileRoofRepairSteps = [
    'Keep clear below the eaves; loose tiles can slide off.',
    'Have a roofer replace broken or missing tiles with matching ones.',
    'Check the battens and underlayment where tiles are missing for water damage.',
    'Tarp the open area if rain is coming before the repair.',
  ];

  static const _metalRoofRepairSteps = [
    'Keep clear below loose or lifted panels in wind.',
    'Have a roofer refasten or replace damaged panels and failed fasteners.',
    'Check seams, flashing and the deck under lifted panels for water.',
    'Tarp the open area if rain is coming before the repair.',
  ];

  static const _fireRepairSteps = [
    'Stay out of and away from burned areas until a pro says they are safe.',
    'Have a restoration contractor cover open roof and wall areas to keep rain out.',
    'Take photos from a safe distance and contact your insurer before cleanup or repairs.',
    'Have a fire restoration contractor or structural engineer check the framing.',
  ];

  static const _tornSidingRepairSteps = [
    'Keep people clear of loose or hanging siding that could fall in wind.',
    'Cover exposed sheathing or framing before the next rain.',
    'Replace torn, missing or warped courses rather than refastening damaged pieces.',
    'Check the wall behind for wet sheathing or insulation while it is open.',
  ];

  static const _fasciaRepairSteps = [
    'Probe soft boards with a screwdriver; mark full extent of rot.',
    'Fix the water source (gutter leak, missing drip edge) first.',
    'Replace rotten sections with primed exterior stock.',
    'Paint to match; verify ventilation openings remain clear.',
  ];

  /// Normalized highlight rect (0–1) for the surface-evidence photo overlay.
  ///
  /// Prefers Vision object localization when available. Zone estimates only
  /// when evidence is solid enough to justify a callout; otherwise empty.
  Rect get surfaceHighlight {
    if (hasLocalizedHighlight) {
      final left = highlightLeft!.clamp(0.0, 0.94);
      final top = highlightTop!.clamp(0.0, 0.94);
      if (fromAiReview) {
        // The AI's own box around the damage: keep its size, just keep it
        // inside the photo.
        return Rect.fromLTWH(
          left,
          top,
          highlightWidth!.clamp(0.04, 1.0 - left),
          highlightHeight!.clamp(0.04, 1.0 - top),
        );
      }
      return Rect.fromLTWH(
        left,
        top,
        // Prefer compact Vision boxes — avoid full-elevation blobs on phones.
        highlightWidth!.clamp(0.04, 0.58),
        highlightHeight!.clamp(0.04, 0.44),
      );
    }
    if (!shouldShowSurfaceHighlight) {
      return Rect.zero;
    }
    return zoneFallbackHighlight;
  }

  /// Generic zone estimate when no reliable Vision box is stored.
  /// Tight category bands only — last resort when evidence is solid.
  Rect get zoneFallbackHighlight {
    final key = '${title.toLowerCase()} ${location.toLowerCase()}';
    if (key.contains('chimney')) {
      return const Rect.fromLTWH(0.56, 0.04, 0.22, 0.20);
    }
    // Fascia/soffit by title before roof: "roof corner" is where, not what.
    if (isFasciaSoffitFinding) {
      return const Rect.fromLTWH(0.12, 0.20, 0.76, 0.08);
    }
    if (key.contains('roof') ||
        key.contains('ridge') ||
        key.contains('shingle')) {
      return const Rect.fromLTWH(0.22, 0.04, 0.56, 0.18);
    }
    if (key.contains('gutter') ||
        key.contains('eave') ||
        key.contains('fascia') ||
        key.contains('soffit')) {
      return const Rect.fromLTWH(0.12, 0.20, 0.76, 0.08);
    }
    if (key.contains('foundation') ||
        key.contains('base') ||
        key.contains('grade')) {
      return const Rect.fromLTWH(0.16, 0.80, 0.68, 0.12);
    }
    if (key.contains('window')) {
      return const Rect.fromLTWH(0.34, 0.34, 0.28, 0.26);
    }
    if (key.contains('siding') ||
        key.contains('wall') ||
        key.contains('paint')) {
      return const Rect.fromLTWH(0.14, 0.34, 0.30, 0.32);
    }
    // Stable pseudo-random box from title hash so each issue feels distinct.
    final h = title.hashCode.abs();
    final left = 0.16 + (h % 20) / 100;
    final top = 0.22 + ((h ~/ 20) % 18) / 100;
    return Rect.fromLTWH(left, top, 0.28, 0.24);
  }

  factory AnalysisIssue.fromJson(Map<String, dynamic> json) {
    return AnalysisIssue(
      title: json['title'] as String? ?? 'Detected issue',
      location: json['location'] as String? ?? 'Exterior surface',
      severity: json['severity'] as String? ?? 'Medium',
      cost: json['cost'] as String? ?? 'TBD',
      confidence: (json['confidence'] as num?)?.round() ?? 75,
      insight: json['insight'] as String? ?? '',
      photoIndex: (json['photoIndex'] as num?)?.round(),
      sourcePhotoLabel: json['sourcePhotoLabel'] as String? ?? '',
      needsCloserPhoto: json['needsCloserPhoto'] as bool? ?? false,
      highlightLeft: (json['highlightLeft'] as num?)?.toDouble(),
      highlightTop: (json['highlightTop'] as num?)?.toDouble(),
      highlightWidth: (json['highlightWidth'] as num?)?.toDouble(),
      highlightHeight: (json['highlightHeight'] as num?)?.toDouble(),
      attentionSamples: _attentionFromJson(json['attentionSamples']),
      fromAiReview: json['fromAiReview'] as bool? ?? false,
      waitsOnSafetyCheck: json['waitsOnSafetyCheck'] as bool? ?? false,
    );
  }

  Map<String, dynamic> toJson() => {
    'title': title,
    'location': location,
    'severity': severity,
    'cost': cost,
    'confidence': confidence,
    'insight': insight,
    'photoIndex': photoIndex,
    'sourcePhotoLabel': sourcePhotoLabel,
    'needsCloserPhoto': needsCloserPhoto,
    if (highlightLeft != null) 'highlightLeft': highlightLeft,
    if (highlightTop != null) 'highlightTop': highlightTop,
    if (highlightWidth != null) 'highlightWidth': highlightWidth,
    if (highlightHeight != null) 'highlightHeight': highlightHeight,
    if (fromAiReview) 'fromAiReview': true,
    if (waitsOnSafetyCheck) 'waitsOnSafetyCheck': true,
    if (attentionSamples != null && attentionSamples!.isNotEmpty)
      'attentionSamples': [
        for (final s in attentionSamples!) s.toJson(),
      ],
  };
}

List<SurfaceAttentionSample>? _attentionFromJson(Object? raw) {
  if (raw is! List) return null;
  final parsed = <SurfaceAttentionSample>[];
  for (final item in raw) {
    if (item is Map<String, dynamic>) {
      parsed.add(SurfaceAttentionSample.fromJson(item));
    } else if (item is Map) {
      parsed.add(
        SurfaceAttentionSample.fromJson(Map<String, dynamic>.from(item)),
      );
    }
  }
  return parsed.isEmpty ? null : parsed;
}

class AnalysisReport {
  final int overallScore;
  final String conditionLabel;
  final List<AnalysisIssue> issues;
  final String estimatedRepairRange;
  final String analysisSource; // e.g. Google Vision, Local placeholder
  final int photoCount;

  /// Set when the AI photo review was turned on but could not run, so these
  /// results come from the older on-device check. Shown on the report.
  final String aiReviewNote;

  /// The AI review's own one-line note per photo, in photo order. Shown in
  /// the Full story so a missed finding can be traced to "not seen" or
  /// "seen but not listed". Empty for other checks.
  final List<String> photoNotes;

  const AnalysisReport({
    required this.overallScore,
    required this.conditionLabel,
    required this.issues,
    required this.estimatedRepairRange,
    required this.analysisSource,
    required this.photoCount,
    this.aiReviewNote = '',
    this.photoNotes = const [],
  });

  AnalysisReport copyWith({
    int? overallScore,
    String? conditionLabel,
    List<AnalysisIssue>? issues,
    String? estimatedRepairRange,
    String? analysisSource,
    int? photoCount,
    String? aiReviewNote,
    List<String>? photoNotes,
  }) {
    return AnalysisReport(
      overallScore: overallScore ?? this.overallScore,
      conditionLabel: conditionLabel ?? this.conditionLabel,
      issues: issues ?? this.issues,
      estimatedRepairRange: estimatedRepairRange ?? this.estimatedRepairRange,
      analysisSource: analysisSource ?? this.analysisSource,
      photoCount: photoCount ?? this.photoCount,
      aiReviewNote: aiReviewNote ?? this.aiReviewNote,
      photoNotes: photoNotes ?? this.photoNotes,
    );
  }

  int get highCount => issues.where((i) => i.severity == 'High').length;
  int get mediumCount => issues.where((i) => i.severity == 'Medium').length;
  int get lowCount => issues.where((i) => i.severity == 'Low').length;

  /// The AI's own words about this scan: its findings and photo notes.
  List<String> get _aiWords => [
    for (final i in issues)
      if (i.fromAiReview) '${i.location}. ${i.insight}',
    ...photoNotes,
  ];

  /// How serious the fire damage is. One photo is enough, so Quick Scans
  /// follow the same rule.
  FireLevel get fireLevel {
    final words = _aiWords;
    final fireSeen =
        issues.any((i) => i.isFireDamageFinding) ||
        words.any(FireRules.mentionsFire);
    if (fireSeen &&
        words.any(
          (w) => FireRules.describesBurnThrough(w, fireSeen: true),
        )) {
      return FireLevel.burnThrough;
    }
    return issues.any((i) => i.isConfirmedFire)
        ? FireLevel.limited
        : FireLevel.none;
  }

  bool get isFireMode => fireLevel != FireLevel.none;

  /// The AI photo review didn't make this report, so nothing looked for
  /// fire. The report has to say so instead of looking like an all-clear.
  /// The demo's sample house is left out.
  bool get fireNotChecked =>
      photoCount > 0 &&
      !usedAiReview &&
      !isFireMode &&
      !analysisSource.toLowerCase().contains('demo');

  /// "Unsafe: major fire damage to the roof and upper floor."
  String get _fireConditionLabel {
    final level = fireLevel;
    final fire = issues.where((i) => i.isFireDamageFinding || i.isFirePriority);
    var areas = FireRules.areasIn(fire.map((i) => i.location).join('. '));
    if (areas.isEmpty) {
      areas = FireRules.areasIn(fire.map((i) => i.insight).join('. '));
    }
    final kind = level == FireLevel.burnThrough
        ? 'major fire damage'
        : FireRules.isSmokeOnly(fire.map((i) => i.insight).join('. '))
        ? 'smoke damage'
        : 'fire damage';
    return '${level.label}: $kind to the ${areas.isEmpty ? 'house' : areas}.';
  }

  /// This report with the fire rules applied: capped score, label, order,
  /// no dollar total. Returns the report unchanged when there is no fire,
  /// and applying it twice changes nothing.
  AnalysisReport withFireRules() {
    final level = fireLevel;
    if (level == FireLevel.none) return this;
    var found = issues;
    // The AI can describe a burned-open roof in its photo notes and still
    // leave it out of the findings. The fire must be on the list.
    if (!found.any((i) => i.isFireDamageFinding || i.isFirePriority)) {
      final at = photoNotes.indexWhere(
        (n) => FireRules.describesBurnThrough(n, fireSeen: true),
      );
      if (at >= 0) {
        final areas = FireRules.areasIn(photoNotes[at]);
        found = [
          AnalysisIssue(
            title: 'Fire / Smoke Damage',
            location: areas.isEmpty
                ? 'Exterior'
                : areas[0].toUpperCase() + areas.substring(1),
            severity: 'High',
            cost: 'TBD',
            // The notes carry no confidence, so use the lowest that counts.
            confidence: FireRules.minConfidence,
            insight: photoNotes[at],
            photoIndex: at,
            fromAiReview: true,
          ),
          ...found,
        ];
      }
    }
    final marked = copyWith(
      overallScore: min(overallScore, level.scoreCap),
      estimatedRepairRange: CostCopy.fireNotPriced,
      issues: [
        for (final i in found)
          i.isFirePriority
              ? i.copyWith(cost: 'TBD', waitsOnSafetyCheck: false)
              : i.copyWith(
                  cost: i.isFireDamageFinding ? 'TBD' : null,
                  waitsOnSafetyCheck: !i.isFireDamageFinding,
                ),
      ],
    );
    return marked.copyWith(
      issues: marked.issuesByPriority,
      conditionLabel: marked._fireConditionLabel,
    );
  }

  /// Fire mode's smaller priced items, listed under the estimate.
  List<({String title, String range})> get fireOtherItems => [
    if (isFireMode)
      for (final i in issuesByPriority)
        if (i.waitsOnSafetyCheck &&
            !i.needsCloserPhoto &&
            i.cost.contains(r'$'))
          (title: i.homeownerTitle, range: CostCopy.compact(i.cost)),
  ];

  /// Findings ordered for storytelling: High → Medium → Low, then confidence.
  /// In fire mode, what the finding is comes before how severe it is.
  List<AnalysisIssue> get issuesByPriority {
    final list = [...issues];
    final fire = isFireMode;
    list.sort((a, b) {
      if (fire) {
        final g = a.fireModeRank - b.fireModeRank;
        if (g != 0) return g;
        if (a.isFirePriority != b.isFirePriority) {
          return a.isFirePriority ? -1 : 1;
        }
      }
      final s = b.severityRank - a.severityRank;
      if (s != 0) return s;
      final c = b.confidence.compareTo(a.confidence);
      if (c != 0) return c;
      return a.title.compareTo(b.title);
    });
    return list;
  }

  AnalysisIssue? get topPriorityIssue =>
      issuesByPriority.isEmpty ? null : issuesByPriority.first;

  static const _fireAssessLine =
      'Have a fire restoration contractor or structural engineer assess the '
      'house before planning other repairs.';

  /// Score meaning in plain language (overall condition chapter).
  String get scoreMeaning {
    final fire = fireLevel;
    if (fire != FireLevel.none) {
      return '${fire == FireLevel.burnThrough ? 'Major fire' : 'Fire'} damage shows in these photos. $_fireAssessLine';
    }
    final s = overallScore;
    final engine = usedAiReview
        ? 'AI photo review ($aiReviewProvider)'
        : usedCloudVision
        ? 'Cloud Vision + local features'
        : 'on-device multi-feature screening';
    final coverage = photoCount <= 1
        ? 'single-photo coverage only'
        : photoCount <= 3
        ? '$photoCount-photo coverage (partial elevations)'
        : '$photoCount-photo multi-angle coverage';
    if (s >= 92) {
      return 'This $engine pass scores in the strong range with $coverage. Visible systems look serviceable from the angles provided — still not a licensed inspection.';
    }
    if (s >= 84) {
      return 'Screening looks generally sound ($engine, $coverage), with limited items worth planning — not an emergency picture from these photos.';
    }
    if (s >= 72) {
      return 'Screening condition is mixed ($engine, $coverage). Targeted repairs would improve weather protection; confirm scope on-site.';
    }
    if (s >= 58) {
      return 'Attention is warranted on this $engine pass ($coverage). One or more items should move up the priority list before the next season.';
    }
    return 'Multiple screening concerns are pulling the score down ($engine, $coverage). Focus on high-severity items first, then verify with a pro.';
  }

  /// A few words that name this report in a list: its top finding.
  String get shortTitle {
    final top = topPriorityIssue;
    if (top != null) return top.shortTitle;
    final label = conditionLabel.toLowerCase();
    if (label.contains('insufficient exterior')) {
      return 'No clear exterior photos';
    }
    if (label.contains('limited visibility')) return 'Closer photo needed';
    return 'No findings flagged';
  }

  /// One word for the result, by score, but never calmer than the findings:
  /// one High finding caps the score at 76, which still sits in "Stable".
  /// The check found no house in the photos, so the score means nothing.
  bool get showsNoHome =>
      issues.isEmpty &&
      conditionLabel.toLowerCase().contains('insufficient exterior');

  String get healthLabel {
    // Only reports saved before such scans were stopped.
    if (showsNoHome) return 'Not a house photo';
    if (issues.any((i) => i.severity == 'High' && !i.needsCloserPhoto)) {
      return 'Needs Attention';
    }
    return healthLabelForScore(overallScore);
  }

  static String healthLabelForScore(int score) => score >= 92
      ? 'Excellent'
      : score >= 80
      ? 'Good'
      : score >= 68
      ? 'Stable'
      : 'Needs Attention';

  /// Chapter 1 — overall condition narrative.
  String get conditionStory {
    if (isFireMode) {
      // The safety line opens the story. The AI model is named once, above
      // the findings, and the single-photo note is given once, here.
      final names = issuesByPriority.take(3).map((i) => i.storyTitle).toList();
      final led = names.isEmpty
          ? ''
          : ' We flagged ${issues.length} finding${issues.length == 1 ? '' : 's'}, led by ${names.length == 1 ? names.first : '${names.take(names.length - 1).join(', ')} and ${names.last}'}.';
      final basis = photoCount == 1
          ? ' Based on a single photo, so other sides of the house are not covered.'
          : photoCount > 1
          ? ' Based on $photoCount photos.'
          : '';
      // The condition line already says how bad the fire damage is.
      return '${FireRules.bannerTitle} $conditionLabel$basis $_fireAssessLine$led';
    }
    final base = conditionLabel.trim().isEmpty
        ? 'Exterior photo screening completed.'
        : conditionLabel.trim();
    final lower = base.toLowerCase();

    // Honest empty path when Vision rejected non-exterior / weak evidence photos.
    if (lower.contains('insufficient exterior')) {
      final photoBit = photoCount == 1
          ? ' Based on a single photo.'
          : photoCount > 1
          ? ' Based on $photoCount photos.'
          : '';
      return '$base$photoBit No findings were generated because the set does not clearly show home exterior surfaces (roof, siding, foundation, gutters, etc.). '
          'Upload clear elevations of the house rather than people, indoor rooms, or unrelated objects.';
    }

    if (lower.contains('no photos to assess')) return '$base.';

    // Two or three short sentences: the result, what to look at, and what it
    // is based on. Each is said once.
    final result = lower.startsWith('limited visibility')
        ? 'The photos were not clear enough for a confident result.'
        : 'Overall: $healthLabel, $overallScore out of 100.';

    final names = issuesByPriority.take(3).map((i) => i.storyTitle).toList();
    final listed = names.length < 2
        ? names.join()
        : '${names.take(names.length - 1).join(', ')} and ${names.last}';
    final found = issues.isEmpty
        ? 'We found no significant damage.'
        : issues.length == 1
        ? 'The one thing to look at: $listed.'
        : issues.length <= 3
        ? 'We found ${issues.length} things to look at: $listed.'
        : 'We found ${issues.length} things to look at, starting with $listed.';

    final checker = usedAiReview
        ? 'checked by $aiReviewProvider'
        : usedCloudVision
        ? 'checked with Google Cloud Vision'
        : 'checked on this device';
    final basis = photoCount <= 0
        ? ''
        : photoCount == 1
        ? ' This is based on one photo $checker, so other sides of the house '
              'are not covered.'
        : ' This is based on $photoCount photos $checker.';
    return '$result $found$basis';
  }

  /// True when this report came from a single-photo / Quick Scan capture.
  bool get isSinglePhotoScan => photoCount == 1;

  /// Presentation flag: a finding asked for a closer photo or is the
  /// limited-visibility screening note. Does not change analysis.
  bool get hasLimitedVisibility {
    for (final issue in issues) {
      if (issue.needsCloserPhoto) return true;
      if (issue.title.toLowerCase().contains('limited visibility')) {
        return true;
      }
      if (issue.forensicConfidenceTitle == 'Limited Visibility') return true;
    }
    return false;
  }

  /// True when an AI model (Gemini or Claude) looked at the photos and
  /// produced this report, not the on-device fallback.
  bool get usedAiReview =>
      analysisSource.toLowerCase().startsWith('ai photo review');

  /// "Gemini" or "Claude" when [usedAiReview], from the report source
  /// ("AI photo review · Gemini (model)").
  String get aiReviewProvider {
    if (!usedAiReview) return '';
    final m = RegExp(r'·\s*([^(]+?)\s*(?:\(|$)').firstMatch(analysisSource);
    return m?.group(1)?.trim() ?? 'AI';
  }

  /// One line naming what produced this report, for the report screen.
  String get checkedByLine {
    if (!usedAiReview) return '';
    final m = RegExp(r'\(([^)]+)\)\s*$').firstMatch(analysisSource);
    final model = m?.group(1)?.trim() ?? '';
    return model.isEmpty
        ? 'Checked by $aiReviewProvider AI photo review'
        : 'Checked by $aiReviewProvider AI photo review · $model';
  }

  /// The checked-by line without the model id, for homeowners.
  String get checkedByShortLine =>
      usedAiReview ? 'Checked by $aiReviewProvider AI photo review' : '';

  /// True when the report source indicates Google Cloud Vision was used.
  bool get usedCloudVision {
    final s = analysisSource.toLowerCase();
    return s.contains('vision') || s.contains('google cloud');
  }

  /// Short badge for UI / PDF when [isSinglePhotoScan].
  static const singlePhotoBadge = 'Quick Scan · single photo';

  /// Short condition line under the score (no engine jargon).
  String get calmConditionLine {
    if (isFireMode) return _fireConditionLabel;
    final lower = conditionLabel.toLowerCase();
    if (lower.contains('insufficient exterior')) {
      return 'Need clearer exterior photos';
    }
    if (issues.isEmpty) {
      return overallScore >= 90
          ? 'Strong exterior condition'
          : 'Solid exterior condition';
    }
    if (highCount > 0) return 'Needs attention this season';
    if (mediumCount >= 2) return 'Stable — plan some exterior work';
    if (mediumCount == 1) return 'Generally sound · one item to plan';
    return 'Generally sound · minor notes only';
  }

  /// Distinct house areas (twin zones) with a High or Medium finding.
  int get monitorAreaCount {
    final zones = <TwinZone>{
      for (final i in issues)
        if (i.severity != 'Low' && i.twinZone != TwinZone.none) i.twinZone,
    };
    if (zones.isNotEmpty) return zones.length;
    return issues.where((i) => i.severity != 'Low').length;
  }

  /// Findings due today that are clear enough to act on.
  int get actNowCount => issues.where((i) => i.isActNow).length;

  /// Compact "what matters" line under the score — not a second findings list.
  String get monitorContextLine {
    final urgent = actNowCount;
    if (urgent > 0) {
      return urgent == 1
          ? '1 area needs action now'
          : '$urgent areas need action now';
    }
    if (highCount + mediumCount == 0) {
      return issues.isEmpty ? 'No areas to monitor' : 'Minor notes only';
    }
    final n = monitorAreaCount;
    return n == 1 ? '1 area to monitor' : '$n areas to monitor';
  }

  /// One plain sentence for the top of the report that names what needs
  /// doing: "Act now: Broken window glass and Fire / smoke damage."
  String get heroVerdict {
    final ordered = issuesByPriority;
    if (ordered.isEmpty) return 'Nothing stood out in these photos.';
    final now = ordered.where((i) => i.isActNow).toList();
    final names = [
      for (final i in now.isNotEmpty ? now : ordered) i.homeownerTitle,
    ];
    final more = names.length - 2;
    final joined = switch (names.length) {
      1 => names[0],
      2 => '${names[0]} and ${names[1]}',
      _ => '${names[0]}, ${names[1]} and $more more',
    };
    if (now.isNotEmpty) {
      final waiting = ordered.where((i) => i.waitsOnSafetyCheck).length;
      return waiting == 0
          ? 'Act now: $joined.'
          : 'Act now: $joined. $waiting other item${waiting == 1 ? '' : 's'} '
                'can wait for the safety check.';
    }
    if (highCount + mediumCount == 0) return 'Minor notes only: $joined.';
    return 'Worth planning: $joined.';
  }

  /// Calm trust line for the Home Health hero.
  String get photoTrustLine {
    if (actNowCount > 0) return 'Act now · Based on the photos provided';
    if (highCount == 0) {
      return 'No urgent concerns detected · Based on the photos provided';
    }
    return 'Worth a closer look · Based on the photos provided';
  }

  /// Chapter 2 — highest priority focus.
  String get priorityStory {
    final top = topPriorityIssue;
    if (top == null) {
      if (conditionLabel.toLowerCase().contains('insufficient exterior')) {
        return 'Highest priority: none — capture clear exterior elevations before screening for defects.';
      }
      return photoCount == 1
          ? 'Highest priority: none — this single-angle scan did not elevate defects.'
          : 'Highest priority: none — no defects were elevated in this assessment.';
    }
    final n = issuesByPriority.where((i) => i.severity == top.severity).length;
    final confBit = 'confidence ${top.confidence}%';
    final photoBit = top.sourcePhotoDisplay.isNotEmpty
        ? ' · evidence: ${top.sourcePhotoDisplay}'
        : '';
    final closerBit = top.needsCloserPhoto
        ? ' Treat as a screening note until a closer photo is available.'
        : '';
    if (isFireMode) {
      return 'Highest priority: ${top.storyTitle} at ${top.location} ($confBit$photoBit). '
          'Get the house checked for safety before any other repair.';
    }
    if (top.severity == 'High') {
      return 'Highest priority: ${top.storyTitle} at ${top.location} ($confBit$photoBit). '
          'Start here — high-severity items protect the rest of the home when fixed first.'
          '${n > 1 ? ' You have $n high-priority items total; tackle them before cosmetic work.' : ''}'
          '$closerBit';
    }
    if (top.severity == 'Medium') {
      return 'Highest priority: ${top.storyTitle} at ${top.location} ($confBit$photoBit). '
          'No high-severity alarms, so this is your lead repair to schedule this season.$closerBit';
    }
    return 'Highest priority: ${top.storyTitle} at ${top.location} ($confBit$photoBit). '
        'Only low-severity notes — optional maintenance when convenient.$closerBit';
  }

  /// Chapter 3 — recommendations / action plan.
  String get recommendationStory {
    if (issues.isEmpty) {
      if (conditionLabel.toLowerCase().contains('insufficient exterior')) {
        return 'Recommendations: re-capture front, side, rear, and roof/eave shots of the home in daylight, then re-run screening.';
      }
      return photoCount == 1
          ? 'Recommendations: keep seasonal maintenance and add more exterior angles after storms for a fuller screening picture.'
          : 'Recommendations: keep seasonal maintenance (gutters, seals, paint touch-ups) and re-scan after storms or if something new appears.';
    }
    final ranked = issuesByPriority;
    if (isFireMode) {
      final waiting = [
        for (final i in ranked)
          if (i.waitsOnSafetyCheck)
            '${i.homeownerTitle}: ${i.afterSafetyCheckAdvice}',
      ];
      return 'Recommendations: Take photos from a safe distance and call your '
          'insurance company, then get a fire restoration estimate.'
          '${waiting.isEmpty ? '' : ' ${waiting.join(' ')}'}';
    }
    final buf = StringBuffer('Recommendations: ');
    // Concrete, finding-specific next steps for the top 1–2 items.
    // Always name the finding so paint does not read as gutter advice.
    for (var i = 0; i < ranked.length && i < 2; i++) {
      final issue = ranked[i];
      if (i > 0) buf.write(' Next: ');
      final name = issue.homeownerTitle.trim();
      final step = issue.storyRecommendation
          .replaceFirst('Recommended: ', '')
          .replaceFirst(
            RegExp(
              '^Recommended (this week|soon|in the next maintenance cycle) for .+?: ',
            ),
            '',
          )
          .replaceFirst(RegExp('^Recommended .+?: '), '')
          .trim();
      if (name.isNotEmpty) {
        buf.write('For $name — $step');
      } else {
        buf.write(step);
      }
      if (!buf.toString().trimRight().endsWith('.')) buf.write('.');
    }
    final closer = issues.where((i) => i.needsCloserPhoto).length;
    final more = issues.length > 2 ? issues.length - 2 : 0;
    if (more > 0) {
      buf.write(
        ' Then continue down the list by severity — $more other finding${more == 1 ? '' : 's'} remain.',
      );
    }
    if (closer > 0) {
      buf.write(
        ' $closer item${closer == 1 ? '' : 's'} need closer photos before treating them as firm diagnoses.',
      );
    }
    if (photoCount == 1) {
      buf.write(
        ' Because this is a single-photo scan, re-check uncovered elevations before large repairs.',
      );
    } else if (highCount == 0 && mediumCount > 0) {
      buf.write(' Bundle medium items with one contractor visit when you can.');
    }
    return buf.toString();
  }

  /// Chapter 4 — impact (risk + planning cost).
  String get impactStory {
    if (isFireMode) {
      final other = fireOtherItems;
      return 'Impact: Fire can weaken framing in ways a photo can’t show, and rain through open areas adds water damage. ${CostCopy.fireNotPriced}'
          '${other.isEmpty ? '' : ' Other items: ${other.map((o) => '${o.title}, ${o.range}').join('; ')}. ${CostCopy.fireOtherItemsNote}'}';
    }
    final range = estimatedRepairRange.trim().isEmpty
        ? 'TBD'
        : estimatedRepairRange.trim();
    if (conditionLabel.toLowerCase().contains('insufficient exterior')) {
      return 'Impact: no exterior repair scope from this set. ${CostCopy.withheld}. Capture true exterior elevations first.';
    }
    if (issues.isEmpty) {
      return photoCount == 1
          ? 'Impact: no elevated repair scope from this single angle. ${CostCopy.labeled(range)}. ${CostCopy.inlineNote} Reassess with more elevations if weather events or new symptoms appear.'
          : 'Impact: no elevated repair scope from this scan. ${CostCopy.labeled(range)}. ${CostCopy.inlineNote} Reassess if weather events or new symptoms appear.';
    }

    final systems = <String>{};
    for (final i in issuesByPriority.take(4)) {
      final t = i.title.toLowerCase();
      if (t.contains('roof') || t.contains('shingle')) {
        systems.add('roof weatherproofing');
      } else if (t.contains('gutter') || t.contains('downspout')) {
        systems.add('drainage');
      } else if (t.contains('foundation')) {
        systems.add('foundation moisture control');
      } else if (t.contains('wiring') || t.contains('cable')) {
        systems.add('exterior wiring / penetrations');
      } else if (t.contains('siding') ||
          t.contains('paint') ||
          t.contains('mismatched') ||
          t.contains('patched')) {
        systems.add('cladding / coatings');
      } else if (t.contains('window') || t.contains('seal')) {
        systems.add('openings / seals');
      } else if (t.contains('chimney') || t.contains('flash')) {
        systems.add('flashing');
      }
    }
    final systemBit = systems.isEmpty
        ? 'listed exterior systems'
        : systems.join(', ');

    final risk = highCount > 0
        ? 'Leaving high-priority defects open (especially $systemBit) raises the chance of interior water damage and a larger invoice.'
        : mediumCount > 0
        ? 'Medium issues on $systemBit rarely fail overnight, but they quietly expand repair scope over a season or two.'
        : 'Impact stays limited on $systemBit if you maintain coatings, seals, and drainage on a normal cycle.';

    final costBit = CostCopy.isWithheldRange(range)
        ? CostCopy.withheld
        : 'Combined ${CostCopy.labeled(range)}. ${CostCopy.inlineNote}';

    final coverageBit = photoCount == 1
        ? ' Single-photo confidence is limited to this angle.'
        : ' Multi-photo coverage supports a broader exterior picture.';

    return 'Impact: $risk $costBit$coverageBit';
  }

  /// Ordered story beats for UI / PDF sections.
  List<({String title, String body})> get storyChapters => [
    (title: 'Overall condition', body: conditionStory),
    (title: 'Highest priority', body: priorityStory),
    (title: 'Recommendations', body: recommendationStory),
    (title: 'Impact', body: impactStory),
    if (photoNotes.isNotEmpty)
      (title: 'What the AI saw in each photo', body: photoNotesStory),
  ];

  /// One line per photo from the AI review's own notes.
  String get photoNotesStory => [
    for (final (i, note) in photoNotes.indexed) 'Photo ${i + 1}: $note',
  ].join('\n');

  /// Screening disclaimer for UI + PDF (not a licensed inspection).
  /// Canonical text lives in [PrivacyCopy] so all surfaces stay aligned.
  static const screeningDisclaimer = PrivacyCopy.screeningDisclaimer;

  /// Short chip/badge text for report headers.
  static const screeningBadge = PrivacyCopy.screeningBadge;

  /// Twin zones that currently have at least one finding.
  Set<TwinZone> get markedTwinZones => {
    for (final i in issues) ...i.relatedZones,
  };

  factory AnalysisReport.fromJson(Map<String, dynamic> json) {
    final rawIssues = json['issues'] as List<dynamic>? ?? const [];
    return AnalysisReport(
      overallScore: (json['overallScore'] as num?)?.round() ?? 0,
      conditionLabel: json['conditionLabel'] as String? ?? '',
      issues: rawIssues
          .map((e) => AnalysisIssue.fromJson(e as Map<String, dynamic>))
          .toList(),
      estimatedRepairRange: json['estimatedRepairRange'] as String? ?? 'TBD',
      analysisSource: json['analysisSource'] as String? ?? '',
      photoCount: (json['photoCount'] as num?)?.round() ?? 0,
      aiReviewNote: json['aiReviewNote'] as String? ?? '',
      photoNotes: [
        for (final n in (json['photoNotes'] as List<dynamic>? ?? const []))
          if (n is String) n,
      ],
      // Reports saved before the fire rules get them when reopened.
    ).withFireRules();
  }

  Map<String, dynamic> toJson() => {
    'overallScore': overallScore,
    'conditionLabel': conditionLabel,
    'issues': issues.map((i) => i.toJson()).toList(),
    'estimatedRepairRange': estimatedRepairRange,
    'analysisSource': analysisSource,
    'photoCount': photoCount,
    if (aiReviewNote.isNotEmpty) 'aiReviewNote': aiReviewNote,
    if (photoNotes.isNotEmpty) 'photoNotes': photoNotes,
  };
}
