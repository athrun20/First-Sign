import '../models/analysis_models.dart';
import '../models/contractor_models.dart';

/// Pure, local-first contractor ↔ report matching.
///
/// ## Matching rules (invite-only network)
///
/// 1. **Active only** — inactive contractors never match.
/// 2. **Trade overlap** — contractor trades must intersect the trades inferred
///    from the report's top findings (title + location). Mapping examples:
///    roof/shingle → `roofing`, siding → `siding`, gutter → `gutters`,
///    foundation → `foundation`, paint/peel → `paint`, window/seal → `windows`.
///    A contractor tagged `general` matches any non-empty finding set.
/// 3. **Service area** — empty `serviceAreas` = national/fallback (passes any
///    property). Otherwise at least one area token must overlap the property
///    address / city / zip string (case-insensitive substring either way).
///    Fire-mode reports need only `restoration`, and `general` doesn't cover it.
/// 4. **No force-send** — if nothing qualifies, return an empty list.
/// 5. **Ranking** — more / higher-severity trade hits score higher; specific
///    area beats national fallback; name is a stable tie-breaker.
///
/// Not wired into quote email or UI yet — call from a future router only.
abstract final class ContractorMatching {
  /// Default number of priority findings used for trade inference.
  static const int defaultTopFindingLimit = 5;

  /// Match [contractors] to a report + optional property address.
  ///
  /// [propertyAddress] should include city and/or ZIP when available
  /// (e.g. quote form address). Empty address still allows national/fallback
  /// contractors and anyone whose area list is empty; specific areas require
  /// a non-empty address to match.
  static List<ContractorMatch> matchContractors({
    required List<Contractor> contractors,
    required AnalysisReport report,
    String propertyAddress = '',
    int topFindingLimit = defaultTopFindingLimit,
  }) {
    final needed = tradesFromReport(report, topFindingLimit: topFindingLimit);
    // No findings → nothing to route (do not blast the network).
    if (needed.isEmpty) return const [];

    final address = propertyAddress.trim();
    final matches = <ContractorMatch>[];

    for (final c in contractors) {
      if (!c.isActive) continue;

      final tradeHit = _tradeOverlap(c.tradeSet, needed);
      if (tradeHit.isEmpty) continue;

      final area = _areaFit(c, address);
      if (!area.ok) continue;

      matches.add(
        ContractorMatch(
          contractor: c,
          score: _score(
            matchedTrades: tradeHit,
            needed: needed,
            areaSpecific: area.specific,
            areaFallback: area.fallback,
          ),
          matchedTrades: tradeHit,
          areaSpecificMatch: area.specific,
          areaFallback: area.fallback,
        ),
      );
    }

    matches.sort((a, b) {
      final byScore = b.score.compareTo(a.score);
      if (byScore != 0) return byScore;
      // Prefer specific-area over national when scores tie.
      if (a.areaSpecificMatch != b.areaSpecificMatch) {
        return a.areaSpecificMatch ? -1 : 1;
      }
      return a.contractor.displayName.toLowerCase().compareTo(
        b.contractor.displayName.toLowerCase(),
      );
    });

    return matches;
  }

  /// Infer trade tags from a report's highest-priority findings.
  static Set<String> tradesFromReport(
    AnalysisReport report, {
    int topFindingLimit = defaultTopFindingLimit,
  }) {
    // A fire lead goes to fire and water restoration, not to roofers.
    if (report.isFireMode) return {ContractorTrade.restoration};
    final issues = report.issuesByPriority;
    if (issues.isEmpty) return {};

    final limit = topFindingLimit <= 0
        ? issues.length
        : topFindingLimit.clamp(1, issues.length);
    final out = <String>{};
    for (final issue in issues.take(limit)) {
      final trade = tradeFromFinding(issue);
      if (trade != null) out.add(trade);
    }
    return out;
  }

  /// Map one finding to a primary trade tag, or null if unknown.
  ///
  /// The finding title names the system that needs work, so it is read
  /// first; the location comes next, and the insight text is only a last
  /// resort, because insights often mention *other* systems ("water from the
  /// roof can soak the foundation"). Words are matched whole, so
  /// "weatherproof" is not "roof" and "leave" is not "eave". Within one piece
  /// of text, specific trades (windows, fascia, gutters) are checked before
  /// broad ones (roofing), so "Window Seal / Flashing Concern" goes to
  /// windows rather than roofing.
  static String? tradeFromFinding(AnalysisIssue issue) {
    // Downspout water dumping at the foundation is fixed at the gutters /
    // downspouts, not by a foundation contractor.
    if (issue.isGroundDrainageFinding) return ContractorTrade.gutters;
    for (final text in [issue.title, issue.location, issue.insight]) {
      final trade = _tradeFromText(text.toLowerCase());
      if (trade != null) return trade;
    }
    return null;
  }

  /// Ordered trade rules: specific systems before broad ones.
  static final List<(String, RegExp)> _tradeRules = [
    (
      ContractorTrade.windows,
      _words(['window', 'glazing', 'glass', 'caulk', 'sash']),
    ),
    (ContractorTrade.fascia, _words(['fascia', 'soffit', 'trim rot'])),
    (
      ContractorTrade.gutters,
      _words(['gutter', 'downspout', 'drainage', 'eave', 'overflow']),
    ),
    (
      ContractorTrade.roofing,
      _words([
        'roof',
        'roofing',
        'roofline',
        'shingle',
        'ridge',
        'underlayment',
        'flashing',
        'chimney',
      ]),
    ),
    (
      ContractorTrade.foundation,
      _words(['foundation', 'settlement', 'grade line', 'masonry crack']),
    ),
    (
      ContractorTrade.paint,
      _words(['paint', 'peel', 'peeling', 'coating', 'blister', 'blistering']),
    ),
    (
      ContractorTrade.siding,
      _words([
        'siding',
        'cladding',
        'vinyl',
        'fiber cement',
        'mismatched',
        'wiring',
        'cable clutter',
      ]),
    ),
  ];

  static final RegExp _crackWord = _words(['crack', 'cracked', 'cracking']);
  static final RegExp _baseWord = _words(['base', 'masonry', 'concrete']);
  static final RegExp _wallWord = _words(['wall']);
  static final RegExp _exteriorWord = _words(['exterior']);

  /// Whole-word matcher for any of [words] (a trailing "s" or "es" is allowed).
  static RegExp _words(List<String> words) {
    final alts = words.map(RegExp.escape).join('|');
    return RegExp('\\b(?:$alts)(?:e?s)?\\b');
  }

  static String? _tradeFromText(String key) {
    if (key.trim().isEmpty) return null;
    for (final (trade, re) in _tradeRules) {
      if (re.hasMatch(key)) return trade;
    }
    if (_crackWord.hasMatch(key) && _baseWord.hasMatch(key)) {
      return ContractorTrade.foundation;
    }
    // Soft wall/exterior without a clearer system → siding bucket.
    if (_wallWord.hasMatch(key) && _exteriorWord.hasMatch(key)) {
      return ContractorTrade.siding;
    }
    return null;
  }

  /// Severity weight used when scoring trade hits (High > Medium > Low).
  static int severityWeight(String severity) {
    switch (severity) {
      case 'High':
        return 3;
      case 'Medium':
        return 2;
      default:
        return 1;
    }
  }

  // ── internals ────────────────────────────────────────────────────────────

  static Set<String> _tradeOverlap(Set<String> contractor, Set<String> needed) {
    if (contractor.isEmpty || needed.isEmpty) return {};
    final hit = contractor.intersection(needed);
    if (hit.isNotEmpty) return hit;
    // A fire job needs a restoration contractor, not a generalist.
    if (needed.contains(ContractorTrade.restoration)) return {};
    // Generalists cover any finding set when no specialty tag matched.
    if (contractor.contains(ContractorTrade.general)) {
      return {ContractorTrade.general};
    }
    return {};
  }

  static ({bool ok, bool specific, bool fallback}) _areaFit(
    Contractor c,
    String propertyAddress,
  ) {
    if (c.isOpenServiceArea) {
      return (ok: true, specific: false, fallback: true);
    }
    // Specific areas need something to match against.
    if (propertyAddress.trim().isEmpty) {
      return (ok: false, specific: false, fallback: false);
    }
    final specific = serviceAreaOverlapsAddress(
      serviceAreas: c.serviceAreas,
      propertyAddress: propertyAddress,
    );
    return (ok: specific, specific: specific, fallback: false);
  }

  /// Whole-word overlap between service areas and a property address.
  ///
  /// ZIP: 5-digit codes match as whole tokens. Otherwise every word of the
  /// area (3+ letters; state codes like "GA" are ignored) must appear as a
  /// whole word in the address. So "Atlanta" matches "Atlanta, GA 30301",
  /// but "New York" does not match "Newark" or "New Haven", and "North
  /// Austin" does not match "North Main St, Dallas".
  static bool serviceAreaOverlapsAddress({
    required List<String> serviceAreas,
    required String propertyAddress,
  }) {
    final addressNorm = _normalizeAreaText(propertyAddress);
    if (addressNorm.isEmpty) return false;

    final addressTokens = _tokens(addressNorm).toSet();
    final addressZips = addressTokens.where(_isZip).toSet();

    for (final raw in serviceAreas) {
      final area = _normalizeAreaText(raw);
      if (area.isEmpty) continue;

      final areaTokens = _tokens(area);
      if (areaTokens.any((t) => _isZip(t) && addressZips.contains(t))) {
        return true;
      }

      final words = areaTokens
          .where((t) => !_isZip(t) && !RegExp(r'^\d+$').hasMatch(t))
          .where((t) => t.length >= 3)
          .toList();
      if (words.isNotEmpty && words.every(addressTokens.contains)) {
        return true;
      }
    }
    return false;
  }

  static int _score({
    required Set<String> matchedTrades,
    required Set<String> needed,
    required bool areaSpecific,
    required bool areaFallback,
  }) {
    // Specialty overlap counts more than a lone "general" match.
    var score = 0;
    for (final t in matchedTrades) {
      if (t == ContractorTrade.general) {
        score += 1;
      } else {
        score += 10;
        // Slight boost when the trade was actually needed.
        if (needed.contains(t)) score += 2;
      }
    }
    if (areaSpecific) {
      score += 20;
    } else if (areaFallback) {
      score += 5;
    }
    return score;
  }

  static String _normalizeAreaText(String raw) {
    return raw
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static List<String> _tokens(String normalized) {
    if (normalized.isEmpty) return const [];
    return normalized.split(' ').where((t) => t.isNotEmpty).toList();
  }

  static bool _isZip(String token) =>
      RegExp(r'^\d{5}$').hasMatch(token) ||
      RegExp(r'^\d{5}\d{4}$').hasMatch(token);
}

/// Convenience top-level API (same as [ContractorMatching.matchContractors]).
List<ContractorMatch> matchContractors({
  required List<Contractor> contractors,
  required AnalysisReport report,
  String propertyAddress = '',
  int topFindingLimit = ContractorMatching.defaultTopFindingLimit,
}) {
  return ContractorMatching.matchContractors(
    contractors: contractors,
    report: report,
    propertyAddress: propertyAddress,
    topFindingLimit: topFindingLimit,
  );
}
