import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/models/capture_models.dart';
import 'package:pillar_ai/services/ai_photo_review_service.dart';
import 'package:pillar_ai/services/finding_retake_service.dart';

CapturePhoto _photo(String label, int index, CaptureShotId slot) =>
    CapturePhoto(
      file: XFile.fromData(
        Uint8List.fromList(const [0xFF, 0xD8, 0xFF, 0xD9]),
        name: 'photo_$index.jpg',
        mimeType: 'image/jpeg',
      ),
      label: label,
      index: index,
      slotId: slot,
    );

String _geminiReply(List<Map<String, Object?>> findings) => jsonEncode({
  'candidates': [
    {
      'finishReason': 'STOP',
      'content': {
        'parts': [
          {
            'text': jsonEncode({
              'shows_home_exterior': true,
              'findings': findings,
            }),
          },
        ],
      },
    },
  ],
  'modelVersion': 'gemini-3.6-flash',
});

Map<String, Object?> _fire({
  required int photo,
  required String location,
  List<int>? box,
}) => {
  'title': 'Fire / Smoke Damage',
  'severity': 'High',
  'photo_number': photo,
  'location': location,
  'what_i_see':
      'Severe fire damage: charred framing and a burned-away roof open to '
      'the sky.',
  'confidence': 95,
  'needs_closer_photo': false,
  'cost_low': 50000,
  'cost_high': 200000,
  'box_2d': ?box,
};

void main() {
  final service = AiPhotoReviewService(
    geminiApiKey: 'test-key',
    provider: 'gemini',
  );
  final photos = [
    _photo('Front of home', 0, CaptureShotId.front),
    _photo('Roof & eaves', 4, CaptureShotId.roof),
  ];

  AnalysisReport parse(List<Map<String, Object?>> findings) =>
      service.parseResponse(
        _geminiReply(findings),
        photos: photos,
        photoCount: 6,
      );

  test('fire on two photos stays two findings', () {
    final report = parse([
      _fire(photo: 1, location: 'Upper story wall and roof line'),
      _fire(photo: 5, location: 'Stairwell window opening'),
    ]);
    expect(report.issues, hasLength(2));
  });

  test('the photo the AI named is kept, with its box', () {
    final issue = parse([
      _fire(
        photo: 1,
        location: 'Upper story wall and roof line across front facade',
        box: [150, 100, 550, 900],
      ),
    ]).issues.single;
    final rebound = FindingRetakeService.rebindIssues(
      issues: [issue],
      photos: photos,
    ).single;
    expect(rebound.photoIndex, 0);
    expect(rebound.sourcePhotoLabel, 'Front of home');
    expect(rebound.hasLocalizedHighlight, isTrue);
    expect(
      FindingRetakeService.primaryEvidencePhoto(
        issue: rebound,
        photos: photos,
      )?.label,
      'Front of home',
    );
  });

  test('major fire caps the score and says so', () {
    final report = parse([
      _fire(photo: 1, location: 'Upper story wall and roof line'),
    ]);
    expect(report.overallScore, lessThanOrEqualTo(15));
    expect(report.conditionLabel, startsWith('Unsafe'));
    expect(report.scoreMeaning, contains('Major fire damage'));
    expect(report.scoreMeaning, isNot(contains('Targeted repairs')));
  });

  test('a Today card opens with Address now', () {
    final issue = parse([
      _fire(photo: 1, location: 'Upper story wall'),
    ]).issues.single;
    expect(issue.timeframe, FindingTimeframe.today);
    expect(issue.companionNextStep, startsWith('Address now:'));

    const lessSure = AnalysisIssue(
      title: 'Cracked / Damaged Siding',
      location: 'Rear wall',
      severity: 'High',
      cost: 'TBD',
      confidence: 80,
      insight: 'A split board.',
    );
    expect(
      lessSure.companionNextStep,
      startsWith('Consider addressing this soon:'),
    );
  });
}
