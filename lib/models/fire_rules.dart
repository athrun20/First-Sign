/// How serious the fire damage in a scan is. Anything but [none] puts the
/// report in fire mode.
enum FireLevel {
  none,

  /// Fire limited to one area, like scorched siding or smoke staining.
  limited,

  /// Roof or structure burned through, open to the sky, or collapsed.
  burnThrough;

  /// Highest score the report can show. Overrides the weighted score.
  int get scoreCap => switch (this) {
    none => 100,
    limited => 35,
    burnThrough => 15,
  };

  String get label => switch (this) {
    none => '',
    limited => 'Serious damage',
    burnThrough => 'Unsafe',
  };
}

/// Fire mode: when it starts, and the words it uses.
abstract final class FireRules {
  /// A fire or smoke finding at or above this confidence starts fire mode.
  static const int minConfidence = 70;

  static const bannerTitle =
      'Fire damage found. Stay out of the house until a fire official, '
      'building inspector or structural engineer says it is safe.';

  static const bannerSteps = [
    'Don’t turn the power, gas or water back on yourself.',
    'Keep people and pets away from hanging siding, glass and debris.',
    'Call your insurance company before you start cleanup or repairs.',
  ];

  /// Shown on a fire finding that is not certain enough for fire mode.
  static const possibleFireLine =
      'Possible fire damage. Have a pro confirm.';

  static const quoteAction = 'Get a fire restoration estimate';

  static const insuranceLine =
      'Your insurance company may send its own adjuster. Talk to them before '
      'you sign a repair contract.';

  static const confirmOwner = 'I own this house.';
  static const confirmCall =
      'I agree to a call from a fire restoration contractor about this '
      'request.';
  static const confirmNeeded =
      'We can only send a fire request once you confirm that you own the '
      'house and agree to a contractor call.';

  /// Shown when the AI photo review, the only check that looks for fire,
  /// did not make the report.
  static const notCheckedTitle = 'This scan did not check for fire damage';
  static const notCheckedBody =
      'Only the AI photo review looks for fire, and it wasn’t available for '
      'this scan. Scan again when the AI photo review is available. If there '
      'has been a fire, stay out of the house until a fire official, building '
      'inspector or structural engineer says it is safe.';

  static final _fireWord = RegExp(
    r'\b(?:fire(?!\s*(?:place|pit|hydrant|escape|alarm|wood))|flames?|'
    r'burn(?:ed|t|s|ing)?|char(?:red|ring)|soot\w*|smoke(?!\s*detector)|'
    r'scorch\w*)\b',
  );
  static final _burnedWord = RegExp(
    r'\b(?:flames?|burn\w*|char(?:red|ring)|melt\w*|scorch\w*)\b',
  );

  static const _structure =
      r'(?:roof\w*|walls?|floors?|stor(?:y|ey|ies)|attic|ceilings?|framing|'
      'rafters?|joists?|studs?|truss(?:es)?|beams?|timbers?|structure|house|'
      'home|building)';
  static const _framing =
      '(?:framing|rafters?|joists?|studs?|truss(?:es)?|beams?|timbers?|'
      'structure)';
  static final _structureWord = RegExp('\\b$_structure\\b');

  /// Wording that only fire explains.
  static final _burnedThrough = RegExp(
    r'\b(?:burn(?:ed|t)?[\s-]*(?:completely |entirely |partly |partially )?'
    r'(?:through|away|open|out)|gutted)\b',
  );
  static final _charredFraming = RegExp(
    '\\bchar(?:red|ring)\\W+(?:\\w+\\W+){0,3}$_framing\\b|'
    '\\b$_framing\\W+(?:\\w+\\W+){0,3}char(?:red|ring)\\b',
  );

  /// Wording a storm or a fallen tree could explain too, so it only counts
  /// when the scan also describes fire.
  static final _openToSky = RegExp(
    r'\bopen[\s-]+to[\s-]+(?:the[\s-]+)?sky\b|'
    r'\bsky (?:is )?(?:visible|showing) through\b|'
    r'\broof (?:is |was )?(?:\w+ly )?(?:gone|destroyed)\b',
  );
  static final _collapse = RegExp(
    '\\bcollaps(?:e|ed|ing)\\W+(?!gutter|fence|shed|downspout|awning|deck)'
    '(?:\\w+\\W+){0,3}$_structure\\b|'
    // "Wall and a collapsed gutter" is two things.
    '\\b$_structure\\W+(?:(?!and\\b)\\w+\\W+){0,4}collaps(?:e|ed|ing)\\b',
  );

  static final _negation = RegExp(
    r"\b(?:no|not|nothing|never|without|nor)\b|n['’]t\b|"
    r'\b(?:possibl[ey]|potential(?:ly)?|may|might|could|risk|if)\b',
  );

  /// True when [text] says something burned (and not that nothing did).
  static bool mentionsFire(String text) => _clauses(text).any(
    (c) => _fireWord.allMatches(c).any((m) => !_ruledOut(c, m)),
  );

  /// Smoke or soot with nothing burned, for wording only.
  static bool isSmokeOnly(String text) {
    bool says(RegExp re) => _clauses(
      text,
    ).any((c) => re.allMatches(c).any((m) => !_ruledOut(c, m)));
    return says(RegExp(r'\b(?:smoke|soot\w*)\b')) && !says(_burnedWord);
  }

  /// True when [text] describes a burned-through roof, charred framing, an
  /// upper floor open to the sky, or collapse. [fireSeen] says fire shows
  /// elsewhere in the same scan.
  static bool describesBurnThrough(String text, {bool fireSeen = false}) {
    final fire = fireSeen || mentionsFire(text);
    if (!fire) return false;
    for (final clause in _clauses(text)) {
      if (!_structureWord.hasMatch(clause)) continue;
      for (final re in [
        _burnedThrough,
        _charredFraming,
        _openToSky,
        _collapse,
      ]) {
        if (re.allMatches(clause).any((m) => !_ruledOut(clause, m))) {
          return true;
        }
      }
    }
    return false;
  }

  /// The parts of the house [text] names: "roof and upper floor". Empty when
  /// it names none.
  static String areasIn(String text) {
    final t = text.toLowerCase();
    final siding = t.contains('siding');
    final found = [
      if (RegExp(r'\broof').hasMatch(t)) 'roof',
      if (RegExp(
        r'\b(?:upper|second|top)[\s-]+(?:floor|stor(?:y|ey)|level)',
      ).hasMatch(t))
        'upper floor',
      if (t.contains('attic')) 'attic',
      if (siding) 'siding',
      if (!siding && RegExp(r'\bwalls?\b').hasMatch(t)) 'walls',
      if (t.contains('garage')) 'garage',
      if (t.contains('porch')) 'porch',
      if (t.contains('window')) 'window area',
    ].take(3).toList();
    return switch (found.length) {
      0 => '',
      1 => found[0],
      _ => '${found.take(found.length - 1).join(', ')} and ${found.last}',
    };
  }

  static Iterable<String> _clauses(String text) =>
      text.toLowerCase().split(RegExp(r'[.;!?\n]+'));

  /// "No burn-through", "the roof has not collapsed", "could collapse".
  static bool _ruledOut(String clause, RegExpMatch m) {
    if (_negation.hasMatch(m.group(0)!)) return true;
    var before = clause.substring(0, m.start);
    final but = before.lastIndexOf(RegExp(r'\b(?:but|yet|while)\b'));
    if (but >= 0) before = before.substring(but);
    // "No shingles left, roof burned through": the roof starts a new
    // statement. "No fire, soot or burn-through" is one list.
    final cut = before.lastIndexOf(RegExp(r',|\band\b'));
    if (cut >= 0 && _structureWord.hasMatch('${before.substring(cut)} ${m.group(0)}')) {
      before = before.substring(cut);
    }
    final words = before.trim().split(RegExp(r'\s+'));
    final near = words.skip(words.length > 6 ? words.length - 6 : 0).join(' ');
    return _negation.hasMatch(near);
  }
}
