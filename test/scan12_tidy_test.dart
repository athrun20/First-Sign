import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/services/ai_photo_review_service.dart';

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

const _fire = {
  'title': 'Fire / Smoke Damage',
  'severity': 'High',
  'photo_number': 1,
  'location': 'Upper story and roof structure across front facade',
  'what_i_see': 'The roof is burned open to the sky.',
  'confidence': 95,
  'needs_closer_photo': false,
  'cost_low': 50000,
  'cost_high': 150000,
};

void main() {
  final service = AiPhotoReviewService(
    geminiApiKey: 'test-key',
    provider: 'gemini',
  );

  AnalysisReport parse(Map<String, Object?> answer) => service.parseResponse(
    _geminiReply(answer),
    photos: const [],
    photoCount: 2,
  );

  test('the per-photo notes reach the Full story', () {
    final report = parse({
      'shows_home_exterior': true,
      'photo_notes': [
        'Fire damage across the upper floor and roof.',
        'Broken window glass in the stairwell opening.',
      ],
      'findings': [_fire],
    });
    expect(report.photoNotes, hasLength(2));
    final chapter = report.storyChapters.last;
    expect(chapter.title, 'What the AI saw in each photo');
    expect(chapter.body, contains('Photo 2: Broken window glass'));
    // Saved and loaded with the report.
    final again = AnalysisReport.fromJson(report.toJson());
    expect(again.photoNotes, report.photoNotes);
  });

  test('no notes, no extra chapter', () {
    final report = parse({
      'shows_home_exterior': true,
      'findings': [_fire],
    });
    expect(report.photoNotes, isEmpty);
    expect(report.storyChapters, hasLength(4));
  });

  test('the fire line appears once in the Condition story', () {
    final report = parse({
      'shows_home_exterior': true,
      'findings': [_fire],
    });
    expect(
      report.conditionLabel,
      'Unsafe: major fire damage to the roof and upper floor.',
    );
    final story = report.conditionStory;
    expect(
      RegExp('fire restoration contractor').allMatches(story).length,
      1,
    );
    expect(RegExp('have a pro assess').allMatches(story), isEmpty);
  });

  test('the evidence detail shows the range without repeating its label', () {
    const issue = AnalysisIssue(
      title: 'Missing / Broken Roof Tiles or Panels',
      location: 'Upper roof slope',
      severity: 'High',
      cost: r'$500 – $2,500',
      confidence: 95,
      insight: 'Tiles are missing.',
      fromAiReview: true,
    );
    expect(issue.planningCostValue, r'$500 – $2,500');
    expect(issue.planningCostLabel, startsWith('Planning range'));
  });

  test('the prompt asks for the roof box on the roof surface', () {
    expect(
      AiPhotoReviewService.systemPrompt,
      contains('draw the box on the roof surface itself'),
    );
  });
}
