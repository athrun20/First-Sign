// Photo step and waiting screen (Dec 22 usability fixes).
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pillar_ai/models/analysis_stage.dart';
import 'package:pillar_ai/models/capture_models.dart';
import 'package:pillar_ai/screens/guided_capture_screen.dart';
import 'package:pillar_ai/screens/photo_review_screen.dart';
import 'package:pillar_ai/services/ai_photo_review_service.dart';
import 'package:pillar_ai/services/capture_assistant_service.dart';
import 'package:pillar_ai/services/photo_labeling.dart';
import 'package:shared_preferences/shared_preferences.dart';

final _jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]);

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

List<PhotoTarget> _suggest(
  List<String> names, {
  Set<CaptureShotId> filled = const {},
  List<bool>? hardFails,
}) => suggestPhotoTargets(
  checklist: kGuidedShotChecklist,
  filled: filled,
  names: names,
  hardFails: hardFails ?? List.filled(names.length, false),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('optional slots', () {
    test('only the four sides are required', () {
      final required = kGuidedShotChecklist
          .where((d) => d.required)
          .map((d) => d.id)
          .toSet();
      expect(required, {
        CaptureShotId.front,
        CaptureShotId.left,
        CaptureShotId.right,
        CaptureShotId.rear,
      });
    });

    test('coach says roof and close-up are optional once sides are in', () {
      final slots = [
        for (final d in kGuidedShotChecklist)
          CaptureSlot(
            def: d,
            photo: d.required ? XFile.fromData(_jpeg, name: 'x.jpg') : null,
          ),
      ];
      final text = CaptureAssistantService.sessionSuggestion(
        slots: slots,
        filledRequired: 4,
        requiredTotal: 4,
        extraCount: 0,
      );
      expect(text, contains('optional'));
      expect(text, contains('roof'));
      expect(text, contains('close-up'));
    });
  });

  group('suggestPhotoTargets', () {
    test('fills required sides first, in pick order', () {
      expect(_suggest(['a.jpg', 'b.jpg', 'c.jpg', 'd.jpg', 'e.jpg']), const [
        PhotoTarget.slot(CaptureShotId.front),
        PhotoTarget.slot(CaptureShotId.left),
        PhotoTarget.slot(CaptureShotId.right),
        PhotoTarget.slot(CaptureShotId.rear),
        PhotoTarget.slot(CaptureShotId.roof),
      ]);
    });

    test('file names win over pick order', () {
      expect(_suggest(['Back yard.jpg', 'front.JPG', 'IMG_1.jpg']), const [
        PhotoTarget.slot(CaptureShotId.rear),
        PhotoTarget.slot(CaptureShotId.front),
        PhotoTarget.slot(CaptureShotId.left),
      ]);
      expect(
        _suggest(['gutter_close-up.jpg']).single,
        const PhotoTarget.slot(CaptureShotId.roof),
      );
      expect(
        _suggest(['crack close-up.jpg']).single,
        const PhotoTarget.slot(CaptureShotId.problemCloseup),
      );
    });

    test('skips filled slots and very poor photos', () {
      expect(
        _suggest(
          ['dark.jpg', 'ok.jpg'],
          filled: {CaptureShotId.front},
          hardFails: [true, false],
        ),
        const [PhotoTarget.skip(), PhotoTarget.slot(CaptureShotId.left)],
      );
    });

    test('extra photos become extra close-ups', () {
      final t = _suggest(List.generate(8, (i) => 'p$i.jpg'));
      expect(t.take(6).every((x) => x.isSlot), isTrue);
      expect(t.skip(6).toList(), const [
        PhotoTarget.extra(),
        PhotoTarget.extra(),
      ]);
    });

    test('choosing a taken side moves the other photo out', () {
      final next = reassignPhotoTarget(
        const [
          PhotoTarget.slot(CaptureShotId.front),
          PhotoTarget.slot(CaptureShotId.left),
        ],
        1,
        const PhotoTarget.slot(CaptureShotId.front),
      );
      expect(next, const [
        PhotoTarget.skip(),
        PhotoTarget.slot(CaptureShotId.front),
      ]);
    });
  });

  testWidgets('full scan shows Add photos and needs only the four sides', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: GuidedCaptureScreen()));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.byKey(const Key('add-photos-button')), findsOneWidget);
    expect(find.text('0 of 4 sides ready'), findsOneWidget);
    expect(
      find.text(
        'Still need: Front, Left, Right, Rear. Roof and close-up are optional.',
      ),
      findsOneWidget,
    );
    // Roof, close-up, and the extra close-ups row.
    expect(find.text('Optional', skipOffstage: false), findsNWidgets(3));
  });

  group('waiting screen', () {
    test('says what is happening and when the AI service is slow', () {
      expect(
        AnalysisWaitOverlay.stageLabel(AnalysisStage.waitingForAi),
        'Waiting for the AI check',
      );
      expect(
        AnalysisWaitOverlay.hint(
          AnalysisStage.waitingForAi,
          const Duration(seconds: 10),
        ),
        contains('under a minute'),
      );
      expect(
        AnalysisWaitOverlay.hint(
          AnalysisStage.aiBusyRetrying,
          const Duration(seconds: 90),
        ),
        contains('slow right now'),
      );
      expect(
        AnalysisWaitOverlay.formatElapsed(const Duration(seconds: 75)),
        '1:15',
      );
    });

    testWidgets('shows elapsed time and a Cancel button', (tester) async {
      var cancelled = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AnalysisWaitOverlay(
              photoCount: 4,
              stage: AnalysisStage.waitingForAi,
              startedAt: DateTime.now(),
              onCancel: () => cancelled = true,
            ),
          ),
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Checking your 4 photos'), findsOneWidget);
      expect(find.text('Waiting for the AI check'), findsOneWidget);
      expect(find.byKey(const Key('analysis-wait-elapsed')), findsOneWidget);
      await tester.tap(find.byKey(const Key('analysis-wait-cancel')));
      expect(cancelled, isTrue);
      // Let the ticker stop cleanly.
      await tester.pumpWidget(const SizedBox());
    });
  });

  test('AI review reports its stages, including a busy retry', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return calls < 2
          ? http.Response('{"error":{"code":503,"message":"overloaded"}}', 503)
          : _geminiOk();
    });
    final service = AiPhotoReviewService(
      apiKey: '',
      geminiApiKey: '',
      provider: 'gemini',
      proxyUrl: 'https://example.test/review',
      client: client,
      prepareImage: (b) async => b,
      busyRetryDelays: const [Duration.zero, Duration.zero],
    );
    final stages = <AnalysisStage>[];
    await service.review(
      [_jpeg],
      [
        CapturePhoto(
          file: XFile.fromData(_jpeg, name: 'front.jpg'),
          label: 'Front of home',
          index: 0,
        ),
      ],
      onStage: stages.add,
    );
    expect(stages, [
      AnalysisStage.preparingPhotos,
      AnalysisStage.waitingForAi,
      AnalysisStage.aiBusyRetrying,
    ]);
  });
}
