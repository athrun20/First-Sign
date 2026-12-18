import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/screens/analysis_report_screen.dart';

void main() {
  // What Gemini returned for a close-up of a torn fascia wrap with rotted wood
  // behind it: the right title, placed at a "roof corner".
  const fascia = AnalysisIssue(
    title: 'Fascia / Soffit Moisture Risk',
    location: 'Roof corner at eave overhang and fascia trim',
    severity: 'High',
    cost: r'$500 – $1,500',
    confidence: 95,
    insight:
        'The aluminum cladding and fascia trim at the roof corner are broken '
        'away, revealing rotted, water-stained fascia wood framing.',
    fromAiReview: true,
  );

  const siding = AnalysisIssue(
    title: 'Cracked / Damaged Siding',
    location: 'Exterior wall below the left roof edge',
    severity: 'Medium',
    cost: r'$250 – $650',
    confidence: 90,
    insight: 'A strip of trim hangs loose below the gutter.',
    fromAiReview: true,
  );

  AnalysisReport report(int score, List<AnalysisIssue> issues) =>
      AnalysisReport(
        overallScore: score,
        conditionLabel: 'Screening',
        issues: issues,
        estimatedRepairRange: 'TBD',
        analysisSource: 'Gemini',
        photoCount: 1,
      );

  group('fascia finding placed at a roof corner', () {
    test('is treated as fascia, not roof covering', () {
      expect(fascia.isFasciaSoffitFinding, isTrue);
      expect(fascia.forensicAffectedMaterial, 'Wood trim / fascia');
      expect(fascia.surfaceZoneLabel, 'Fascia / soffit');
    });

    test('gets fascia repair steps, not shingle steps', () {
      final steps = fascia.surfaceRepairSteps.join(' ').toLowerCase();
      expect(steps, contains('rot'));
      expect(steps, isNot(contains('shingle')));
      expect(steps, isNot(contains('ridges')));
    });

    test('highlights the eave band, not the roof band', () {
      expect(
        fascia.zoneFallbackHighlight,
        const Rect.fromLTWH(0.12, 0.20, 0.76, 0.08),
      );
    });

    test('a real roof finding still reads as roof', () {
      const roof = AnalysisIssue(
        title: 'Missing / Damaged Shingles',
        location: 'Main roof slope',
        severity: 'Medium',
        cost: 'TBD',
        confidence: 85,
        insight: 'Two tabs missing near the ridge.',
        fromAiReview: true,
      );
      expect(roof.isFasciaSoffitFinding, isFalse);
      expect(roof.forensicAffectedMaterial, 'Asphalt shingle');
      expect(roof.surfaceRepairSteps.join(' '), contains('shingles'));
    });

    test('paint on fascia stays a paint finding', () {
      const paint = AnalysisIssue(
        title: 'Peeling Paint on Fascia',
        location: 'Front eave',
        severity: 'Low',
        cost: 'TBD',
        confidence: 80,
        insight: 'Paint lifting along the fascia board.',
      );
      expect(paint.isFasciaSoffitFinding, isFalse);
    });
  });

  group('header label', () {
    test('a fix-soon High finding reads Needs Attention, not Stable', () {
      final r = report(70, const [fascia, siding]);
      expect(reportHealthLabel(70), 'Stable');
      expect(reportHasActionableHigh(r), isTrue);
      expect(reportHealthLabelFor(r), 'Needs Attention');
    });

    test('without a High finding the score band decides', () {
      expect(reportHealthLabelFor(report(75, const [siding])), 'Stable');
      expect(reportHealthLabelFor(report(85, const [])), 'Good');
    });

    test('a High that only asks for a closer photo keeps the score band', () {
      final closer = fascia.copyWith(needsCloserPhoto: true);
      expect(reportHealthLabelFor(report(76, [closer])), 'Stable');
    });
  });
}
