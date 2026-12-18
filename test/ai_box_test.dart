import 'dart:convert';

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/services/ai_photo_review_service.dart';

/// A Gemini generateContent reply carrying [answer] as its JSON text.
String _geminiReply(Map<String, Object?> answer) => jsonEncode({
  'candidates': [
    {
      'finishReason': 'STOP',
      'content': {
        'parts': [
          {'text': jsonEncode(answer)},
        ],
      },
    },
  ],
  'modelVersion': 'gemini-3.6-flash',
});

Map<String, Object?> _fascia({Object? box}) => {
  'title': 'Fascia / Soffit Moisture Risk',
  'severity': 'High',
  'photo_number': 1,
  'location': 'Roof eave corner at gutter transition',
  'what_i_see':
      'The fascia and soffit cladding are torn open, exposing dark, '
      'moisture-damaged wood.',
  'confidence': 95,
  'needs_closer_photo': false,
  'cost_low': 400,
  'cost_high': 1200,
  if (box != null) 'box_2d': box,
};

void main() {
  final service = AiPhotoReviewService(
    geminiApiKey: 'test-key',
    provider: 'gemini',
  );

  AnalysisIssue parse(Map<String, Object?> finding) => service
      .parseResponse(
        _geminiReply({
          'shows_home_exterior': true,
          'findings': [finding],
        }),
        photos: const [],
        photoCount: 1,
      )
      .issues
      .single;

  group('Gemini box around the damage', () {
    test('is asked for in the schema and the instructions', () {
      final items =
          ((AiPhotoReviewService.responseSchema['properties']
                      as Map)['findings']
                  as Map)['items']
              as Map;
      expect((items['properties'] as Map).containsKey('box_2d'), isTrue);
      // Optional, so a finding without one spot still comes back.
      expect(items['required'] as List, isNot(contains('box_2d')));
      expect(AiPhotoReviewService.systemPrompt, contains('box_2d'));
      expect(
        AiPhotoReviewService.systemPrompt,
        startsWith(
          'You review photos a homeowner took of the outside of their house for First Sign',
        ),
      );
    });

    test('becomes the highlight, at its own size', () {
      // [ymin, xmin, ymax, xmax] on 0–1000: the torn fascia mid-photo.
      final issue = parse(_fascia(box: [300, 250, 750, 650]));
      expect(issue.hasLocalizedHighlight, isTrue);
      expect(issue.shouldShowSurfaceHighlight, isTrue);
      final r = issue.surfaceHighlight;
      expect(r.left, closeTo(0.25, 0.001));
      expect(r.top, closeTo(0.30, 0.001));
      expect(r.width, closeTo(0.40, 0.001));
      expect(r.height, closeTo(0.45, 0.001));
      expect(
        issue.forensicConfidenceLimiters.join(' '),
        isNot(contains('Rough area only')),
      );
    });

    test('no box means no highlight and no size', () {
      final issue = parse(_fascia());
      expect(issue.hasLocalizedHighlight, isFalse);
      expect(issue.shouldShowSurfaceHighlight, isFalse);
      expect(issue.surfaceHighlight, Rect.zero);
      expect(issue.forensicEstimatedSize, startsWith('Not measured'));
      expect(
        issue.forensicConfidenceLimiters.join(' '),
        isNot(contains('marked area')),
      );
    });

    test('a malformed, inverted or tiny box is ignored', () {
      for (final bad in [
        [300, 250, 750],
        [750, 650, 300, 250],
        [300, 250, 320, 270],
        ['a', 'b', 'c', 'd'],
        'top left',
      ]) {
        expect(
          parse(_fascia(box: bad)).hasLocalizedHighlight,
          isFalse,
          reason: '$bad',
        );
      }
    });
  });

  group('fascia damage type', () {
    test('comes from the title, not a gutter in the location', () {
      final issue = parse(_fascia());
      expect(issue.forensicDamageType, 'Soft or rotting wood');
    });

    test('a non-moisture fascia review reads as trim damage', () {
      const review = AnalysisIssue(
        title: 'Eave, Fascia & Soffit Review',
        location: 'Front gutter line',
        severity: 'Medium',
        cost: 'TBD',
        confidence: 80,
        insight: 'A soffit panel hangs loose.',
        fromAiReview: true,
      );
      expect(review.forensicDamageType, 'Loose or damaged trim');
    });
  });
}
