import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/models/capture_models.dart';
import 'package:pillar_ai/services/ai_photo_review_service.dart';
import 'package:pillar_ai/services/contractor_matching.dart';
import 'package:pillar_ai/services/exterior_analysis_service.dart';

Future<Uint8List> _flatPng() async {
  const w = 320;
  const h = 240;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    const ui.Rect.fromLTWH(0, 0, w * 1.0, h * 1.0),
  );
  canvas.drawRect(
    const ui.Rect.fromLTWH(0, 0, w * 1.0, h * 1.0),
    ui.Paint()..color = const ui.Color(0xFF8A8A8A),
  );
  final image = await recorder.endRecording().toImage(w, h);
  final bd = await image.toByteData(format: ui.ImageByteFormat.png);
  return bd!.buffer.asUint8List();
}

// A JPEG header is enough for request tests: images aren't decoded there.
final _jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]);

CapturePhoto _photo(Uint8List bytes, String label, int i) => CapturePhoto(
  file: XFile.fromData(bytes, name: 'IMG_$i.jpg', mimeType: 'image/jpeg'),
  label: label,
  index: i,
);

/// The API sends UTF-8 (titles hold an em dash), so build replies as bytes.
http.Response _ok(String body, [int status = 200]) => http.Response.bytes(
  utf8.encode(body),
  status,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

String _apiReply(Map<String, Object?> answer, {String stop = 'end_turn'}) =>
    jsonEncode({
      'id': 'msg_test',
      'type': 'message',
      'role': 'assistant',
      'model': 'claude-opus-5-5',
      'stop_reason': stop,
      'content': [
        {'type': 'thinking', 'thinking': '', 'signature': 'x'},
        {'type': 'text', 'text': jsonEncode(answer)},
      ],
    });

Map<String, Object?> _finding(
  String title,
  String severity, {
  int photo = 1,
  int confidence = 85,
  bool closer = false,
  int low = 400,
  int high = 1200,
}) => {
  'title': title,
  'severity': severity,
  'photo_number': photo,
  'location': 'Front gutter run',
  'what_i_see': 'Leaves fill the gutter and water spills over the edge.',
  'confidence': confidence,
  'needs_closer_photo': closer,
  'cost_low': low,
  'cost_high': high,
};

AiPhotoReviewService _service(
  MockClient client, {
  String apiKey = 'sk-ant-test',
  String proxyUrl = '',
}) => AiPhotoReviewService(
  apiKey: apiKey,
  proxyUrl: proxyUrl,
  client: client,
  prepareImage: (b) async => b,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('off unless a key or review server is configured', () {
    final svc = AiPhotoReviewService(apiKey: '', proxyUrl: '');
    expect(svc.isConfigured, isFalse);
    expect(AiPhotoReviewService(apiKey: 'your_key_here').isConfigured, isFalse);
    expect(ExteriorAnalysisService().hasAiPhotoReview, isFalse);
    final forced = ExteriorAnalysisService(
      forceLocalOnly: true,
      aiPhotoReview: AiPhotoReviewService(apiKey: 'sk-ant-test'),
    );
    expect(forced.hasAiPhotoReview, isFalse);
  });

  test(
    'sends every photo with its label, the key and the answer schema',
    () async {
      late http.Request sent;
      final client = MockClient((req) async {
        sent = req;
        return _ok(_apiReply({'shows_home_exterior': true, 'findings': []}));
      });
      final photos = [
        _photo(_jpeg, 'Front of home', 0),
        _photo(_jpeg, 'Roof & eaves', 1),
      ];
      await _service(client).review([_jpeg, _jpeg], photos);

      expect(sent.url.toString(), AiPhotoReviewService.apiUrl);
      expect(sent.headers['x-api-key'], 'sk-ant-test');
      expect(sent.headers['anthropic-version'], isNotEmpty);
      final body = jsonDecode(sent.body) as Map<String, dynamic>;
      expect(body['model'], 'claude-opus-5-5');
      final content = (body['messages'] as List).first['content'] as List;
      final images = content.where((c) => c['type'] == 'image').toList();
      expect(images, hasLength(2));
      expect(images.first['source']['media_type'], 'image/jpeg');
      final texts = content
          .where((c) => c['type'] == 'text')
          .map((c) => c['text'])
          .join(' ');
      expect(texts, contains('Front of home'));
      expect(texts, contains('Roof & eaves'));
      final schema = body['output_config']['format']['schema'] as Map;
      final titleEnum =
          schema['properties']['findings']['items']['properties']['title']['enum'];
      expect(titleEnum, contains('Possible Gutter Overflow'));
      // The prompt tells the model a label is not evidence of damage.
      expect(body['system'], contains('not evidence'));
    },
  );

  test('a review server gets the photos without any key in the app', () async {
    late http.Request sent;
    final client = MockClient((req) async {
      sent = req;
      return _ok(_apiReply({'shows_home_exterior': true, 'findings': []}));
    });
    await _service(
      client,
      apiKey: '',
      proxyUrl: 'https://example.test/review',
    ).review([_jpeg], [_photo(_jpeg, 'Front of home', 0)]);
    expect(sent.url.toString(), 'https://example.test/review');
    expect(sent.headers.containsKey('x-api-key'), isFalse);
  });

  test('findings map to the titles the app routes on', () async {
    final client = MockClient(
      (_) async => _ok(
        _apiReply({
          'shows_home_exterior': true,
          'findings': [
            _finding('Possible Gutter Overflow', 'Medium', photo: 2),
            // Same title twice: keep the more serious one.
            _finding('Possible Gutter Overflow', 'High', photo: 2),
            // Not a title the app knows: dropped.
            _finding('Alien Invasion', 'High'),
            _finding(
              'Limited Visibility — Closer Photo Needed',
              'Low',
              confidence: 90,
              low: 0,
              high: 0,
            ),
          ],
        }),
      ),
    );
    final photos = [
      _photo(_jpeg, 'Front of home', 0),
      _photo(_jpeg, 'Roof & eaves', 1),
    ];
    final report = await _service(client).review([_jpeg, _jpeg], photos);

    expect(report.issues.map((i) => i.title), [
      'Possible Gutter Overflow',
      'Limited Visibility — Closer Photo Needed',
    ]);
    final gutter = report.issues.first;
    expect(gutter.severity, 'High');
    expect(gutter.photoIndex, 1);
    expect(gutter.sourcePhotoLabel, 'Roof & eaves');
    expect(gutter.cost, '\$400 – \$1,200');
    expect(ContractorMatching.tradeFromFinding(gutter), isNotNull);
    final limited = report.issues.last;
    expect(limited.needsCloserPhoto, isTrue);
    expect(limited.confidence, lessThan(65));
    expect(limited.cost, 'TBD');
    expect(report.overallScore, lessThanOrEqualTo(76));
    expect(report.estimatedRepairRange, '\$400 – \$1,200');
    expect(report.analysisSource, contains('Claude'));
  });

  test('a healthy house with no findings scores high', () async {
    final client = MockClient(
      (_) async =>
          _ok(_apiReply({'shows_home_exterior': true, 'findings': []})),
    );
    final report = await _service(client).review(
      [_jpeg, _jpeg],
      [_photo(_jpeg, 'Front of home', 0), _photo(_jpeg, 'Left side', 1)],
    );
    expect(report.issues, isEmpty);
    expect(report.overallScore, greaterThanOrEqualTo(95));
  });

  test('photos that are not a house are reported as such', () async {
    final client = MockClient(
      (_) async =>
          _ok(_apiReply({'shows_home_exterior': false, 'findings': []})),
    );
    final report = await _service(
      client,
    ).review([_jpeg], [_photo(_jpeg, 'Front of home', 0)]);
    expect(report.conditionLabel, contains('Insufficient exterior evidence'));
    expect(report.issues, isEmpty);
  });

  test('asks again without fallbacks if the account rejects them', () async {
    var calls = 0;
    final bodies = <Map<String, dynamic>>[];
    final client = MockClient((req) async {
      calls++;
      bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
      if (calls == 1) {
        return http.Response(
          '{"error":{"message":"fallbacks not allowed"}}',
          400,
        );
      }
      return _ok(_apiReply({'shows_home_exterior': true, 'findings': []}));
    });
    await _service(client).review([_jpeg], [_photo(_jpeg, 'Front of home', 0)]);
    expect(calls, 2);
    expect(bodies.first.containsKey('fallbacks'), isTrue);
    expect(bodies.last.containsKey('fallbacks'), isFalse);
  });

  test('refusals, cut-off answers and errors throw', () async {
    for (final reply in [
      _ok(_apiReply({}, stop: 'refusal')),
      _ok(_apiReply({}, stop: 'max_tokens')),
      http.Response('{"error":{"message":"overloaded"}}', 529),
      http.Response('not json', 200),
    ]) {
      final svc = _service(MockClient((_) async => reply));
      await expectLater(
        svc.review([_jpeg], [_photo(_jpeg, 'Front of home', 0)]),
        throwsA(isA<AiPhotoReviewException>()),
      );
    }
  });

  test('the scan still works on-device when the AI review fails', () async {
    final png = await _flatPng();
    final svc = ExteriorAnalysisService(
      localAnalysisDelay: Duration.zero,
      aiPhotoReview: AiPhotoReviewService(
        apiKey: 'sk-ant-test',
        client: MockClient((_) async => http.Response('down', 503)),
        prepareImage: (b) async => b,
        // Still busy after both retries: falls back as before.
        busyRetryDelays: const [Duration.zero, Duration.zero],
      ),
    );
    expect(svc.hasAiPhotoReview, isTrue);
    final report = await svc
        .analyzeImageBytes(
          [png],
          capturePhotos: [
            CapturePhoto(
              file: XFile.fromData(png, name: 'a.png', mimeType: 'image/png'),
              label: 'Front of home',
              index: 0,
            ),
          ],
        )
        .timeout(const Duration(seconds: 30));
    expect(report.analysisSource, isNot(contains('Claude')));
    expect(report.photoCount, 1);
    // The report says the AI check didn't run, and why.
    expect(report.aiReviewNote, contains("couldn't run"));
    expect(report.aiReviewNote, contains('busy or down'));
    for (final issue in report.issues) {
      expect(
        issue.confidence,
        lessThanOrEqualTo(ExteriorAnalysisService.aiFallbackMaxConfidence),
      );
    }
  });

  test('a fallback roof finding never shows as High Confidence', () {
    const fallback = AnalysisReport(
      overallScore: 86,
      conditionLabel: 'Good',
      issues: [
        AnalysisIssue(
          title: 'Missing / Damaged Shingles',
          location: 'Roof field, ridges & valleys',
          severity: 'Medium',
          cost: r'$1,300 – $2,450',
          confidence: 86,
          insight: 'Disrupted upper-plane texture.',
        ),
      ],
      estimatedRepairRange: r'$1,300 – $2,450',
      analysisSource: 'AI exterior screening · local multi-feature',
      photoCount: 1,
    );
    final report = ExteriorAnalysisService.withAiReviewFailed(
      fallback,
      'the AI model "x" was not found.',
    );
    final issue = report.issues.single;
    expect(issue.confidence, ExteriorAnalysisService.aiFallbackMaxConfidence);
    expect(issue.forensicConfidenceTitle, isNot('High Confidence'));
    expect(issue.homeownerTitle, startsWith('Possible'));
    expect(report.aiReviewNote, contains('was not found'));
    // The note survives saving and reopening the report.
    final reopened = AnalysisReport.fromJson(report.toJson());
    expect(reopened.aiReviewNote, report.aiReviewNote);
    expect(AnalysisReport.fromJson(fallback.toJson()).aiReviewNote, isEmpty);
  });

  test('an AI report names its checker; a fallback report does not', () {
    final ai = AiPhotoReviewService.buildReport(
      const [],
      1,
      'AI photo review · Gemini (gemini-3.6-flash)',
    );
    expect(ai.usedAiReview, isTrue);
    expect(ai.aiReviewProvider, 'Gemini');
    expect(
      ai.checkedByLine,
      'Checked by Gemini AI photo review · gemini-3.6-flash',
    );
    expect(ai.conditionStory, isNot(contains('on-device')));
    expect(ai.conditionStory, contains('AI photo review (Gemini)'));

    final local = AiPhotoReviewService.buildReport(
      const [],
      1,
      'AI exterior screening · local multi-feature',
    );
    expect(local.usedAiReview, isFalse);
    expect(local.checkedByLine, isEmpty);
    expect(local.conditionStory, contains('on-device'));
  });

  test('failure reasons read plainly and keep Google\'s message', () {
    String why(int code, String body) => AiPhotoReviewService.describeFailure(
      AiPhotoReviewException(
        'x',
        statusCode: code,
        detail: AiPhotoReviewService.errorDetail(body),
        model: 'gemini-3.6-flash',
      ),
    );
    final badKey = jsonEncode({
      'error': {'code': 400, 'message': 'API key not valid.'},
    });
    expect(why(400, badKey), contains('did not accept the API key'));
    expect(why(403, '{}'), contains('did not accept the API key'));
    expect(why(429, '{}'), contains('usage limit'));
    expect(why(404, '{}'), contains('gemini-3.6-flash'));
    expect(why(503, '{}'), contains('busy or down'));
    expect(
      AiPhotoReviewService.describeFailure(
        const AiPhotoReviewException('The app could not reach the AI service'),
      ),
      contains('could not reach'),
    );
  });

  group('Gemini', () {
    String geminiReply(
      String text, {
      String finish = 'STOP',
      Map<String, Object?>? feedback,
    }) => jsonEncode({
      'promptFeedback': ?feedback,
      'candidates': [
        {
          'finishReason': finish,
          'content': {
            'role': 'model',
            'parts': [
              {'text': 'Looking at the gutters first.', 'thought': true},
              {'text': text},
            ],
          },
        },
      ],
      'modelVersion': 'gemini-3.6-flash',
    });

    AiPhotoReviewService gemini(MockClient client, {String proxyUrl = ''}) =>
        AiPhotoReviewService(
          apiKey: '',
          geminiApiKey: 'AIza-test',
          proxyUrl: proxyUrl,
          client: client,
          prepareImage: (b) async => b,
        );

    test('is used when only a Gemini key is set, or when chosen', () {
      expect(
        gemini(MockClient((_) async => _ok(''))).provider,
        AiPhotoProvider.gemini,
      );
      expect(
        gemini(MockClient((_) async => _ok(''))).model,
        AiPhotoReviewService.defaultGeminiModel,
      );
      final both = AiPhotoReviewService(
        apiKey: 'sk-ant-test',
        geminiApiKey: 'AIza-test',
      );
      expect(both.provider, AiPhotoProvider.claude);
      final chosen = AiPhotoReviewService(
        apiKey: 'sk-ant-test',
        geminiApiKey: 'AIza-test',
        provider: 'gemini',
      );
      expect(chosen.provider, AiPhotoProvider.gemini);
      expect(
        AiPhotoReviewService(
          apiKey: '',
          geminiApiKey: '',
          provider: 'gemini',
        ).isConfigured,
        isFalse,
      );
    });

    test('sends photos inline with the Gemini key and answer schema', () async {
      late http.Request sent;
      final client = MockClient((req) async {
        sent = req;
        return _ok(
          geminiReply(
            jsonEncode({'shows_home_exterior': true, 'findings': []}),
          ),
        );
      });
      await gemini(client).review(
        [_jpeg, _jpeg],
        [_photo(_jpeg, 'Front of home', 0), _photo(_jpeg, 'Roof & eaves', 1)],
      );
      expect(
        sent.url.toString(),
        '${AiPhotoReviewService.geminiApiBase}/gemini-3.6-flash:generateContent',
      );
      expect(sent.headers['x-goog-api-key'], 'AIza-test');
      expect(sent.headers.containsKey('x-api-key'), isFalse);
      final body = jsonDecode(sent.body) as Map<String, dynamic>;
      final parts = (body['contents'] as List).first['parts'] as List;
      final inline = parts.where((p) => p['inline_data'] != null).toList();
      expect(inline, hasLength(2));
      expect(inline.first['inline_data']['mime_type'], 'image/jpeg');
      expect(parts.map((p) => p['text']).join(' '), contains('Roof & eaves'));
      expect(
        body['system_instruction']['parts'].first['text'],
        contains('not evidence'),
      );
      final schema =
          body['generationConfig']['responseFormat']['text']['schema'] as Map;
      expect(
        schema['properties']['findings']['items']['properties']['title']['enum'],
        contains('Possible Gutter Overflow'),
      );
    });

    test('findings map the same way as with Claude', () async {
      final answer = jsonEncode({
        'shows_home_exterior': true,
        'findings': [_finding('Possible Gutter Overflow', 'Medium', photo: 1)],
      });
      final client = MockClient(
        (_) async => _ok(geminiReply('```json\n$answer\n```')),
      );
      final report = await gemini(
        client,
      ).review([_jpeg], [_photo(_jpeg, 'Front of home', 0)]);
      expect(report.issues.single.title, 'Possible Gutter Overflow');
      expect(report.issues.single.sourcePhotoLabel, 'Front of home');
      expect(report.analysisSource, contains('Gemini'));
      expect(report.overallScore, lessThan(95));
    });

    test('a review server gets Gemini requests without a key', () async {
      late http.Request sent;
      final client = MockClient((req) async {
        sent = req;
        return _ok(
          geminiReply(
            jsonEncode({'shows_home_exterior': true, 'findings': []}),
          ),
        );
      });
      await AiPhotoReviewService(
        apiKey: '',
        geminiApiKey: '',
        provider: 'gemini',
        proxyUrl: 'https://example.test/review',
        client: client,
        prepareImage: (b) async => b,
      ).review([_jpeg], [_photo(_jpeg, 'Front of home', 0)]);
      expect(sent.url.toString(), 'https://example.test/review');
      expect(sent.headers.containsKey('x-goog-api-key'), isFalse);
      expect(jsonDecode(sent.body), contains('contents'));
      // server/gemini-review-worker.js only passes on requests that start
      // with First Sign's instructions and end with its answer format,
      // checking the first and last 64 KB. Keep the body in that shape.
      const window = 64 * 1024;
      final start = sent.body.substring(0, min(window, sent.body.length));
      final end = sent.body.substring(max(0, sent.body.length - window));
      expect(start, startsWith('{"system_instruction"'));
      expect(
        start,
        contains(
          'You review photos a homeowner took of the outside of their house '
          'for First Sign',
        ),
      );
      expect(end, contains('"generationConfig"'));
      expect(end, contains('"shows_home_exterior"'));
    });

    test(
      'tries the next Flash model when Google says a model is gone',
      () async {
        final asked = <String>[];
        final client = MockClient((req) async {
          asked.add(req.url.pathSegments.last);
          if (asked.length == 1) {
            return _ok(
              jsonEncode({
                'error': {
                  'code': 404,
                  'message':
                      'models/gemini-old is not found for API version v1beta',
                },
              }),
              404,
            );
          }
          return _ok(
            geminiReply(
              jsonEncode({'shows_home_exterior': true, 'findings': []}),
            ),
          );
        });
        final report = await AiPhotoReviewService(
          apiKey: '',
          geminiApiKey: 'AIza-test',
          model: 'gemini-old',
          client: client,
          prepareImage: (b) async => b,
        ).review([_jpeg], [_photo(_jpeg, 'Roof & eaves', 0)]);
        expect(asked, [
          'gemini-old:generateContent',
          '${AiPhotoReviewService.geminiFallbackModels.first}:generateContent',
        ]);
        expect(report.analysisSource, contains('Gemini'));
      },
    );

    test('falls back to the older answer-format fields if rejected', () async {
      final bodies = <Map<String, dynamic>>[];
      final client = MockClient((req) async {
        bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
        if (bodies.length == 1) {
          return _ok(
            jsonEncode({
              'error': {
                'code': 400,
                'message':
                    'Invalid JSON payload received. Unknown name '
                    '"responseFormat" at \'generation_config\': '
                    'Cannot find field.',
              },
            }),
            400,
          );
        }
        return _ok(
          geminiReply(
            jsonEncode({'shows_home_exterior': true, 'findings': []}),
          ),
        );
      });
      await gemini(client).review([_jpeg], [_photo(_jpeg, 'Roof & eaves', 0)]);
      expect(bodies, hasLength(2));
      final config = bodies.last['generationConfig'] as Map<String, dynamic>;
      expect(config.containsKey('responseFormat'), isFalse);
      expect(config['responseMimeType'], 'application/json');
      expect(config['responseJsonSchema'], isA<Map>());
    });

    test('a rejected key is reported, not retried on other models', () async {
      var calls = 0;
      final client = MockClient((_) async {
        calls++;
        return _ok(
          jsonEncode({
            'error': {'code': 400, 'message': 'API key not valid.'},
          }),
          400,
        );
      });
      try {
        await gemini(
          client,
        ).review([_jpeg], [_photo(_jpeg, 'Roof & eaves', 0)]);
        fail('should throw');
      } on AiPhotoReviewException catch (e) {
        expect(calls, 1);
        expect(
          AiPhotoReviewService.describeFailure(e),
          contains('did not accept the API key'),
        );
      }
    });

    test('blocked, unsafe and cut-off answers throw', () async {
      final ok = jsonEncode({'shows_home_exterior': true, 'findings': []});
      for (final reply in [
        geminiReply(ok, finish: 'SAFETY'),
        geminiReply(ok, finish: 'MAX_TOKENS'),
        geminiReply(ok, feedback: {'blockReason': 'SAFETY'}),
        jsonEncode({'candidates': []}),
      ]) {
        final svc = gemini(MockClient((_) async => _ok(reply)));
        await expectLater(
          svc.review([_jpeg], [_photo(_jpeg, 'Front of home', 0)]),
          throwsA(isA<AiPhotoReviewException>()),
        );
      }
    });
  });
}
