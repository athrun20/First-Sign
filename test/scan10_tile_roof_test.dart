import 'package:flutter_test/flutter_test.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/services/ai_photo_review_service.dart';

// The finding as Gemini returned it on the stairwell building's tile roof.
const _tileWear = AnalysisIssue(
  title: 'Roof Surface Wear',
  location: 'Upper roof slope above eaves',
  severity: 'High',
  cost: r'$500 – $2,500',
  confidence: 95,
  insight:
      'Multiple roof tiles are broken and missing from the tile roof, '
      'exposing the structural wood battens.',
  photoIndex: 4,
  sourcePhotoLabel: 'Roof & eaves',
  highlightLeft: 0.0,
  highlightTop: 0.0,
  highlightWidth: 1.0,
  highlightHeight: 0.35,
  fromAiReview: true,
);

const _fire = AnalysisIssue(
  title: 'Fire / Smoke Damage',
  location: 'Roof structure and upper story',
  severity: 'High',
  cost: 'TBD',
  confidence: 95,
  insight: 'Charred framing and a roof burned through.',
  photoIndex: 0,
  fromAiReview: true,
);

const _window = AnalysisIssue(
  title: 'Broken / Damaged Window Glass',
  location: 'Tall vertical window opening on side wall',
  severity: 'High',
  cost: r'$300 – $1,000',
  confidence: 95,
  insight: 'The window glass is completely missing.',
  photoIndex: 4,
  fromAiReview: true,
);

void main() {
  group('tile roof', () {
    test('material, damage type and steps follow the AI words', () {
      expect(_tileWear.isNonShingleRoofFinding, isTrue);
      expect(_tileWear.forensicAffectedMaterial, 'Roof tiles');
      expect(_tileWear.forensicDamageType, 'Broken or missing roof tiles');
      final steps = _tileWear.surfaceRepairSteps.join(' ').toLowerCase();
      expect(steps, contains('tiles'));
      expect(steps, isNot(contains('shingle')));
      expect(steps, isNot(contains('tabs')));
    });

    test('a shingle roof keeps shingle wording', () {
      const shingle = AnalysisIssue(
        title: 'Missing / Damaged Shingles',
        location: 'Front roof slope',
        severity: 'High',
        cost: r'$800 – $2,000',
        confidence: 92,
        insight: 'Several asphalt shingles are torn off near the ridge.',
        fromAiReview: true,
      );
      expect(shingle.isNonShingleRoofFinding, isFalse);
      expect(shingle.forensicAffectedMaterial, 'Asphalt shingle');
      expect(shingle.surfaceRepairSteps.join(' '), contains('shingles'));
    });

    test('catalog and prompt offer a tile title', () {
      expect(
        AiPhotoReviewService.findingCatalog,
        contains('Missing / Broken Roof Tiles or Panels'),
      );
      expect(
        AiPhotoReviewService.systemPrompt,
        contains('use Missing / Broken Roof Tiles or Panels'),
      );
    });
  });

  test('an AI finding shows no square-foot guess', () {
    expect(_tileWear.forensicEstimatedSize, 'Not measured from photos');
    expect(_tileWear.forensicEstimatedSize, isNot(contains('sq ft')));
  });

  group('planning range', () {
    test('names an unpriced urgent finding instead of leaving it out', () {
      final report = AiPhotoReviewService.buildReport(
        [_window, _fire, _tileWear],
        6,
        'test',
      );
      expect(
        report.estimatedRepairRange,
        r'$800 – $3,500 plus fire damage, not priced from photos',
      );
    });

    test('says so when nothing urgent has a price', () {
      final report = AiPhotoReviewService.buildReport([_fire], 6, 'test');
      expect(report.estimatedRepairRange, startsWith('Not priced from photos'));
      expect(report.estimatedRepairRange, contains('fire damage'));
    });

    test('a fully priced report is unchanged', () {
      final report = AiPhotoReviewService.buildReport(
        [_window, _tileWear],
        6,
        'test',
      );
      expect(report.estimatedRepairRange, r'$800 – $3,500');
    });
  });
}
