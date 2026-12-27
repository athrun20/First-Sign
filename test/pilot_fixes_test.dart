// Problems found in the review before the first pilot.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/models/capture_models.dart';
import 'package:pillar_ai/screens/profile_screen.dart';
import 'package:pillar_ai/screens/request_quote_screen.dart';
import 'package:pillar_ai/services/ai_photo_review_service.dart';
import 'package:pillar_ai/services/branding_store.dart';
import 'package:pillar_ai/services/exterior_analysis_service.dart';
import 'package:pillar_ai/services/image_codec_util.dart';
import 'package:pillar_ai/services/quote_submit_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_blob_store.dart';

const _photo = 'assets/calibration/healthy_multi/1000017108.jpg';

const _report = AnalysisReport(
  overallScore: 88,
  conditionLabel: 'Good',
  estimatedRepairRange: 'TBD',
  analysisSource: 'test',
  photoCount: 1,
  issues: [],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initTestBlobStore);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('photos without a house stop the scan, with no score', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final answer = jsonEncode({
        'shows_home_exterior': false,
        'photo_notes': <String>[],
        'findings': <Object>[],
      });
      final client = MockClient(
        (_) async => http.Response(
          jsonEncode({
            'candidates': [
              {
                'finishReason': 'STOP',
                'content': {
                  'parts': [
                    {'text': answer},
                  ],
                },
              },
            ],
          }),
          200,
        ),
      );
      final service = ExteriorAnalysisService(
        aiPhotoReview: AiPhotoReviewService(
          client: client,
          geminiApiKey: 'test',
          provider: 'gemini',
        ),
      );
      final bytes = File(_photo).readAsBytesSync();
      await expectLater(
        service.analyzeCapture([
          CapturePhoto(
            file: XFile.fromData(bytes, name: 'cat.jpg'),
            label: 'Photo 1',
            index: 0,
          ),
        ]),
        throwsA(
          isA<NoHomeInPhotosException>().having(
            (e) => e.userMessage,
            'message',
            contains('no score'),
          ),
        ),
      );
    });
  });

  test('an old saved report without a house no longer reads as Good', () {
    const old = AnalysisReport(
      overallScore: 88,
      conditionLabel: 'Insufficient exterior evidence — photos may not show',
      estimatedRepairRange: 'TBD',
      analysisSource: 'test',
      photoCount: 1,
      issues: [],
    );
    expect(old.healthLabel, 'Not a house photo');
    expect(_report.healthLabel, 'Good');
  });

  test('no made-up company until one is entered', () {
    expect(BrandingStore.instance.companyName, isEmpty);
  });

  testWidgets('photos keep their detail when they are shrunk', (tester) async {
    await tester.runAsync(() async {
      final input = File(_photo).readAsBytesSync();
      Future<int> longSide({required int side, required int bytes}) async {
        final out = await ImageCodecUtil.compressForStorage(
          input,
          maxSide: side,
          maxBytes: bytes,
        );
        expect(out.lengthInBytes, lessThanOrEqualTo(bytes));
        expect(AiPhotoReviewService.mediaTypeOf(out), 'image/jpeg');
        final codec = await ui.instantiateImageCodec(out);
        final image = (await codec.getNextFrame()).image;
        return image.width > image.height ? image.width : image.height;
      }

      expect(
        await longSide(
          side: AiPhotoReviewService.maxImageSide,
          bytes: AiPhotoReviewService.maxImageBytes,
        ),
        AiPhotoReviewService.maxImageSide,
      );
      expect(await longSide(side: 900, bytes: 140 * 1024), greaterThan(700));
    });
  });

  testWidgets('the quote form asks for a ZIP and keeps one line', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Map<String, dynamic>? sent;
    final service = QuoteSubmitService(
      leadRouterUrl: 'https://leads.example.workers.dev',
      client: MockClient((request) async {
        sent = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response('{"ok":true}', 200);
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: RequestQuoteScreen(report: _report, submitService: service),
      ),
    );
    await tester.pump();
    final fields = find.byType(TextFormField);
    await tester.enterText(fields.at(0), 'Ada Lovelace');
    await tester.enterText(fields.at(1), '404 555 0100');
    await tester.enterText(fields.at(2), 'ada@example.com');

    for (final short in ['12 Main St', '10123 Main St, Newark NJ', '07512']) {
      await tester.enterText(fields.at(3), short);
      await tester.tap(find.text('Send quote request'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('ZIP code at the end'), findsOneWidget);
      expect(sent, isNull, reason: short);
    }

    await tester.enterText(fields.at(3), '12 Main St\nTotowa, NJ 07512');
    await tester.tap(find.text('Send quote request'));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(sent!['property_address'], '12 Main St Totowa, NJ 07512');
  });

  testWidgets('contractor tools are not offered', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(const MaterialApp(home: ProfileScreen()));
    await tester.pump();
    expect(find.text('Your quote requests'), findsOneWidget);
    expect(find.text('Contractor tools'), findsNothing);
  });
}
