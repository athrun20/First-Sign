import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pillar_ai/legal/cost_copy.dart';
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

const _metalRoofWords =
    'Faint lighter streaks on the dark metal roof panels near the ridge.';

AnalysisIssue _aiRoofWear({String insight = _metalRoofWords}) =>
    AnalysisIssue(
      title: 'Roof Surface Wear',
      location: 'Main side roof slope',
      severity: 'Low',
      cost: 'TBD',
      confidence: 80,
      insight: insight,
      sourcePhotoLabel: 'Roof & eaves',
      fromAiReview: true,
    );

void main() {
  group("AI findings show the model's own words", () {
    test('no stock shingle cues on an AI roof finding', () {
      final issue = _aiRoofWear();
      expect(issue.forensicVisualCues, isEmpty);
      expect(issue.forensicAiReasoning, startsWith(_metalRoofWords));
      expect(
        issue.forensicAiReasoning.toLowerCase(),
        isNot(contains('shingle')),
      );
    });

    test('older findings keep their stock cues', () {
      const issue = AnalysisIssue(
        title: 'Roof Surface Wear',
        location: 'Roof field',
        severity: 'Low',
        cost: 'TBD',
        confidence: 80,
        insight: 'Surface wear cues.',
      );
      expect(issue.forensicVisualCues, isNotEmpty);
      expect(issue.forensicAiReasoning, contains('What stood out'));
    });

    test('an AI finding with no description falls back to stock cues', () {
      final issue = _aiRoofWear(insight: '  ');
      expect(issue.forensicVisualCues, isNotEmpty);
    });

    test('the AI flag survives saving and loading a report', () {
      final again = AnalysisIssue.fromJson(_aiRoofWear().toJson());
      expect(again.fromAiReview, isTrue);
      const old = AnalysisIssue(
        title: 'x',
        location: 'y',
        severity: 'Low',
        cost: 'TBD',
        confidence: 70,
        insight: 'z',
      );
      expect(old.toJson().containsKey('fromAiReview'), isFalse);
      expect(AnalysisIssue.fromJson(old.toJson()).fromAiReview, isFalse);
    });
  });

  group('roof titles', () {
    test('weathering reads as wear, not damage', () {
      expect(_aiRoofWear().homeownerTitle, 'Roof surface wear');
    });

    test('possible impact still reads as possible damage', () {
      final issue = _aiRoofWear().copyWith(
        title: 'Roof Surface Wear / Possible Impact',
      );
      expect(issue.homeownerTitle, 'Possible roof surface damage');
    });
  });

  group('missing price wording', () {
    test('a clear AI finding with no price is not called weak evidence', () {
      final issue = _aiRoofWear();
      expect(issue.planningCostLabel, CostCopy.notPriced);
      expect(issue.shortPlanningRange, CostCopy.notPriced);
      expect(issue.planningCostLabel, isNot(contains('weak')));
    });

    test('an unclear AI finding is still withheld as weak evidence', () {
      final issue = _aiRoofWear().copyWith(
        confidence: 55,
        needsCloserPhoto: true,
      );
      expect(issue.planningCostLabel, CostCopy.withheld);
    });

    test('older findings keep the withheld line', () {
      const issue = AnalysisIssue(
        title: 'Possible surface wear',
        location: 'Wall',
        severity: 'Low',
        cost: 'TBD',
        confidence: 80,
        insight: 'x',
      );
      expect(issue.planningCostLabel, CostCopy.withheld);
    });
  });

  group('Gemini answers', () {
    final service = AiPhotoReviewService(
      geminiApiKey: 'test-key',
      provider: 'gemini',
    );

    test('findings are marked as written by the AI', () {
      final report = service.parseResponse(
        _geminiReply({
          'shows_home_exterior': true,
          'findings': [
            {
              'title': 'Roof Surface Wear',
              'severity': 'Low',
              'photo_number': 1,
              'location': 'Main side roof slope',
              'what_i_see': _metalRoofWords,
              'confidence': 80,
              'needs_closer_photo': false,
              'cost_low': 0,
              'cost_high': 0,
            },
          ],
        }),
        photos: const [],
        photoCount: 1,
      );
      final issue = report.issues.single;
      expect(issue.fromAiReview, isTrue);
      expect(issue.insight, _metalRoofWords);
      expect(issue.forensicVisualCues, isEmpty);
      expect(issue.homeownerTitle, 'Roof surface wear');
    });

    test('the instructions cover roofs that are not shingles', () {
      final prompt = AiPhotoReviewService.systemPrompt;
      expect(prompt, contains('only for shingle roofs'));
      expect(prompt, contains('looks new or evenly colored gets no roof finding'));
      // The review server only accepts requests that open with this text.
      expect(
        prompt,
        startsWith(
          'You review photos a homeowner took of the outside of their house for First Sign',
        ),
      );
    });
  });
}
