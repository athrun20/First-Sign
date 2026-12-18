import 'package:flutter_test/flutter_test.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/services/ai_photo_review_service.dart';
import 'package:pillar_ai/services/finding_retake_service.dart';

// Findings as the AI review returned them for a fire-damaged house front and
// a broken stairwell window filed in the "Roof & eaves" photo slot.
const _window = AnalysisIssue(
  title: 'Broken / Damaged Window Glass',
  location: 'Tall stairwell window opening on side wall',
  severity: 'High',
  cost: r'$500 – $2,000',
  confidence: 95,
  insight:
      'The window glass and pane are completely missing, exposing the '
      'interior staircase to rain and outside weather.',
  sourcePhotoLabel: 'Roof & eaves',
  fromAiReview: true,
);

const _tornSiding = AnalysisIssue(
  title: 'Cracked / Damaged Siding',
  location: 'Upper front exterior wall',
  severity: 'High',
  cost: r'$2,000 – $8,000',
  confidence: 95,
  insight:
      'The exterior vinyl siding is torn, warped, and hanging off the wall, '
      'leaving the wall structure exposed.',
  sourcePhotoLabel: 'Front of home',
  fromAiReview: true,
);

void main() {
  group('window finding', () {
    test('material is the window, not the wall it sits in', () {
      expect(_window.forensicAffectedMaterial, 'Window assembly');
      expect(_window.forensicDamageType, 'Broken / damaged glazing');
    });

    test('caption drops the Roof & eaves slot name', () {
      final caption = FindingRetakeService.evidenceCaption(
        issue: _window,
        photoLabel: 'Roof & eaves',
        photoSupportsFinding: true,
      );
      expect(caption.toLowerCase(), isNot(contains('roof & eaves')));
      expect(caption.toLowerCase(), contains('window'));
    });
  });

  group('torn siding', () {
    test('damage type and steps follow the AI description', () {
      expect(_tornSiding.isTornSidingFinding, isTrue);
      expect(_tornSiding.forensicDamageType, 'Torn, loose or missing siding');
      final steps = _tornSiding.surfaceRepairSteps.join(' ').toLowerCase();
      expect(steps, isNot(contains('crack')));
      expect(steps, contains('hanging siding'));
    });

    test('material comes from the AI description', () {
      expect(_tornSiding.forensicAffectedMaterial, 'Vinyl siding');
    });

    test('a crack the AI describes keeps the crack steps', () {
      const cracked = AnalysisIssue(
        title: 'Cracked / Damaged Siding',
        location: 'Left wall',
        severity: 'Medium',
        cost: 'TBD',
        confidence: 88,
        insight: 'Two siding boards have long cracks near the corner.',
        fromAiReview: true,
      );
      expect(cracked.isTornSidingFinding, isFalse);
      expect(cracked.forensicDamageType, 'Crack line');
      expect(cracked.surfaceRepairSteps.join(' '), contains('crack'));
    });
  });

  group('timing', () {
    test('priority line matches the timeline bucket', () {
      expect(_window.timeframe, FindingTimeframe.today);
      expect(_window.surfaceTimeline, 'Address now');

      const lessSure = AnalysisIssue(
        title: 'Cracked / Damaged Siding',
        location: 'Rear wall',
        severity: 'High',
        cost: 'TBD',
        confidence: 80,
        insight: 'A split board.',
      );
      expect(lessSure.timeframe, FindingTimeframe.within30Days);
      expect(lessSure.surfaceTimeline, 'Address within 1–2 weeks');

      const closer = AnalysisIssue(
        title: 'Broken / Damaged Window Glass',
        location: 'Rear window',
        severity: 'High',
        cost: 'TBD',
        confidence: 60,
        insight: 'Possibly cracked pane.',
        needsCloserPhoto: true,
      );
      expect(closer.timeframe, FindingTimeframe.today);
      expect(closer.surfaceTimeline, 'Check now with a closer photo');

      const medium = AnalysisIssue(
        title: 'Peeling / Failing Exterior Paint',
        location: 'Front trim',
        severity: 'Medium',
        cost: 'TBD',
        confidence: 85,
        insight: 'Paint flaking.',
      );
      expect(medium.timeframe, FindingTimeframe.within6Months);
      expect(medium.surfaceTimeline, 'Plan within 6 months');
    });
  });

  group('fire damage', () {
    test('catalog and prompt offer a fire title', () {
      expect(
        AiPhotoReviewService.findingCatalog,
        contains('Fire / Smoke Damage'),
      );
      expect(AiPhotoReviewService.systemPrompt, contains('Fire / Smoke Damage'));
    });

    test('fire finding gets fire wording and steps', () {
      const fire = AnalysisIssue(
        title: 'Fire / Smoke Damage',
        location: 'Roof and upper floor',
        severity: 'High',
        cost: 'TBD',
        confidence: 95,
        insight:
            'The roof and upper floor are burned through, with charred '
            'framing open to the sky.',
        fromAiReview: true,
      );
      expect(fire.forensicDamageType, 'Fire / smoke damage');
      expect(fire.forensicAffectedMaterial, 'Fire-damaged materials');
      final steps = fire.surfaceRepairSteps.join(' ').toLowerCase();
      expect(steps, contains('insurer'));
      expect(steps, isNot(contains('shingle')));
    });
  });
}
