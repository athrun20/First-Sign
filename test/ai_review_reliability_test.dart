import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pillar_ai/models/capture_models.dart';
import 'package:pillar_ai/services/ai_photo_review_service.dart';
import 'package:pillar_ai/services/exterior_analysis_service.dart';

final _jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]);

CapturePhoto _photo() => CapturePhoto(
  file: XFile.fromData(_jpeg, name: 'front.jpg', mimeType: 'image/jpeg'),
  label: 'Front of home',
  index: 0,
);

http.Response _geminiOk() => http.Response.bytes(
  utf8.encode(
    jsonEncode({
      'candidates': [
        {
          'finishReason': 'STOP',
          'content': {
            'parts': [
              {
                'text': jsonEncode({
                  'shows_home_exterior': true,
                  'photo_notes': ['no damage seen'],
                  'findings': [],
                }),
              },
            ],
          },
        },
      ],
      'modelVersion': 'gemini-3.6-flash',
    }),
  ),
  200,
  headers: {'content-type': 'application/json'},
);

AiPhotoReviewService _service(MockClient client, {int retries = 2}) =>
    AiPhotoReviewService(
      apiKey: '',
      geminiApiKey: '',
      provider: 'gemini',
      proxyUrl: 'https://example.test/review',
      client: client,
      prepareImage: (b) async => b,
      busyRetryDelays: List.filled(retries, Duration.zero),
    );

void main() {
  test('retries a busy AI service, then uses its answer', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return calls < 3
          ? http.Response('{"error":{"code":503,"message":"overloaded"}}', 503)
          : _geminiOk();
    });
    final report = await _service(client).review([_jpeg], [_photo()]);
    expect(calls, 3);
    expect(report.analysisSource, contains('AI photo review'));
  });

  test('gives up after the retries and reports the busy status', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return http.Response('{"error":{"code":503,"message":"overloaded"}}', 503);
    });
    await expectLater(
      _service(client).review([_jpeg], [_photo()]),
      throwsA(
        isA<AiPhotoReviewException>().having((e) => e.statusCode, 'status', 503),
      ),
    );
    expect(calls, 3);
  });

  test('does not retry a used-up free limit', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return http.Response('{"error":{"code":429,"message":"quota"}}', 429);
    });
    await expectLater(
      _service(client).review([_jpeg], [_photo()]),
      throwsA(isA<AiPhotoReviewException>()),
    );
    expect(calls, 1);
  });

  test('a visitor over the daily limit is told to come back tomorrow', () async {
    final client = MockClient(
      (_) async => http.Response(
        '{"error":{"code":429,"message":"Limit","status":"VISITOR_LIMIT"}}',
        429,
      ),
    );
    await expectLater(
      _service(client).review([_jpeg], [_photo()]),
      throwsA(
        isA<AiPhotoReviewException>().having(
          (e) => e.visitorLimit,
          'visitorLimit',
          true,
        ),
      ),
    );
    const shown = AiCheckUnavailableException('x', dailyLimit: true);
    expect(shown.userMessage, contains('try again tomorrow'));
    expect(shown.userMessage, isNot(contains('few minutes')));
  });

  test('asks for one note per photo before the findings', () {
    final schema = AiPhotoReviewService.responseSchema;
    final props = (schema['properties'] as Map).keys.toList();
    expect(props.indexOf('photo_notes'), lessThan(props.indexOf('findings')));
    expect(schema['required'] as List, contains('photo_notes'));
    expect(AiPhotoReviewService.systemPrompt, contains('photo_notes'));
  });
}
