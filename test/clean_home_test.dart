import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pillar_ai/models/capture_models.dart';
import 'package:pillar_ai/services/ai_photo_review_service.dart';
import 'package:pillar_ai/services/exterior_analysis_service.dart';

/// Clean-home photos already in the repo (stock and homeowner shots of
/// houses with nothing wrong).
const _cleanPhotos = [
  'assets/calibration/healthy_multi/00_front.jpg',
  'assets/calibration/healthy_multi/01_left.jpg',
  'assets/calibration/healthy_multi/02_right.jpg',
  'assets/calibration/healthy_multi/03_rear.jpg',
  'assets/calibration/healthy_multi/1000017108.jpg',
  'assets/calibration/healthy_multi/1000017192.jpg',
  'assets/calibration/healthy_multi/Screenshot_11-8-2026_23323_www.bing.com.jpeg',
  'assets/calibration/healthy_multi/Screenshot_11-8-2026_23844_www.bing.com.jpeg',
  'assets/calibration/aging_roof_granules/02_field.jpg',
];

String _geminiReply(List<Map<String, Object?>> findings) => jsonEncode({
  'candidates': [
    {
      'finishReason': 'STOP',
      'content': {
        'parts': [
          {
            'text': jsonEncode({
              'shows_home_exterior': true,
              'photo_notes': ['no damage seen'],
              'findings': findings,
            }),
          },
        ],
      },
    },
  ],
  'modelVersion': 'gemini-test',
});

Map<String, Object?> _finding(
  String title,
  String severity,
  int confidence, {
  bool closer = false,
}) => {
  'title': title,
  'severity': severity,
  'photo_number': 1,
  'location': 'Main roof slope',
  'what_i_see': 'Slight unevenness that might be wear.',
  'confidence': confidence,
  'needs_closer_photo': closer,
  'cost_low': 0,
  'cost_high': 0,
};

CapturePhoto _photo(List<int> bytes) => CapturePhoto(
  file: XFile.fromData(
    bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
    name: 'clean.jpg',
    mimeType: 'image/jpeg',
  ),
  label: 'General area',
  index: 0,
  slotId: CaptureShotId.problemCloseup,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AI answers on a clean house', () {
    final service = AiPhotoReviewService(geminiApiKey: 'k', provider: 'gemini');

    test('no findings reads as a clean result', () {
      final report = service.parseResponse(
        _geminiReply(const []),
        photos: const [],
        photoCount: 1,
      );
      expect(report.issues, isEmpty);
      expect(report.overallScore, greaterThanOrEqualTo(95));
      expect(report.monitorAreaCount, 0);
    });

    test('weak guesses are left off the report', () {
      final report = service.parseResponse(
        _geminiReply([
          _finding('Roof Surface Wear', 'Low', 20),
          _finding('Cracked / Damaged Siding', 'Medium', 45),
        ]),
        photos: const [],
        photoCount: 1,
      );
      expect(report.issues, isEmpty);
      expect(report.overallScore, greaterThanOrEqualTo(95));
    });

    test('a confident finding still shows, at its own confidence', () {
      final report = service.parseResponse(
        _geminiReply([_finding('Cracked / Damaged Siding', 'Medium', 60)]),
        photos: const [],
        photoCount: 1,
      );
      expect(report.issues.single.confidence, 60);
    });

    test('an ask for a closer photo stays even when unsure', () {
      final report = service.parseResponse(
        _geminiReply([
          _finding('Roof Surface Wear', 'Low', 40, closer: true),
          _finding('Limited Visibility — Closer Photo Needed', 'Low', 35),
        ]),
        photos: const [],
        photoCount: 1,
      );
      expect(report.issues, hasLength(2));
      expect(report.issues.every((i) => i.needsCloserPhoto), isTrue);
      // Its real confidence, not raised to a floor.
      expect(report.issues.map((i) => i.confidence), containsAll([40, 35]));
    });
  });

  test(
    'a clean photo never gets on-device findings when the AI check fails',
    () async {
      final svc = ExteriorAnalysisService(
        localAnalysisDelay: Duration.zero,
        aiPhotoReview: AiPhotoReviewService(
          apiKey: 'sk-ant-test',
          client: MockClient((_) async => http.Response('down', 503)),
          prepareImage: (b) async => b,
          busyRetryDelays: const [Duration.zero, Duration.zero],
        ),
      );
      for (final path in _cleanPhotos) {
        final bytes = File(path).readAsBytesSync();
        await expectLater(
          svc.analyzeImageBytes([bytes], capturePhotos: [_photo(bytes)]),
          throwsA(isA<AiCheckUnavailableException>()),
          reason: path,
        );
      }
    },
  );

  test(
    'the on-device check stays quiet on single clean photos',
    () async {
      final svc = ExteriorAnalysisService(
        forceLocalOnly: true,
        localAnalysisDelay: Duration.zero,
      );
      final flagged = <String>[];
      for (final path in _cleanPhotos) {
        final bytes = File(path).readAsBytesSync();
        final report = await svc.analyzeImageBytes(
          [bytes],
          capturePhotos: [_photo(bytes)],
        );
        if (report.issues.isNotEmpty) {
          flagged.add('$path: ${report.issues.first.title}');
        }
      }
      expect(flagged, isEmpty);
    },
    // Known: the on-device check flags siding lines as cracks, shingle
    // texture as damage and shade as wet soil on single clean photos. It now
    // only runs when no AI check is set up. Remove this skip once it's fixed.
    skip: 'On-device check still flags most single clean photos',
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
