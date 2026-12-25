import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/models/capture_models.dart';
import 'package:pillar_ai/screens/analysis_report_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

// A 1x1 PNG, enough for a thumbnail to have something to show.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

AnalysisIssue _issue({
  required String title,
  String severity = 'High',
  int confidence = 95,
  String location = 'Tall vertical window opening on the side wall above the stairs',
  bool fromAiReview = false,
  String insight = 'Screening note.',
  int? photoIndex,
}) {
  return AnalysisIssue(
    title: title,
    location: location,
    severity: severity,
    cost: 'TBD',
    confidence: confidence,
    insight: insight,
    fromAiReview: fromAiReview,
    photoIndex: photoIndex,
  );
}

AnalysisReport _report(
  List<AnalysisIssue> issues, {
  String source = 'test',
  int photoCount = 2,
}) {
  return AnalysisReport(
    overallScore: 40,
    conditionLabel: 'Attention needed — plan repairs (screening)',
    estimatedRepairRange: 'TBD',
    analysisSource: source,
    photoCount: photoCount,
    issues: issues,
  );
}

Future<void> _pumpReport(
  WidgetTester tester,
  AnalysisReport report, {
  List<CapturePhoto> photos = const [],
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: AnalysisReportScreen(photos: photos, report: report),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 800));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('verdict at the top of the report', () {
    test('names what to do now', () {
      final window = _issue(title: 'Broken / Damaged Window Glass');
      final fire = _issue(title: 'Fire / Smoke Damage');
      final r = _report([window, fire]);
      expect(r.heroVerdict, startsWith('Act now: '));
      expect(r.heroVerdict, contains(window.homeownerTitle));
      expect(r.heroVerdict, contains(fire.homeownerTitle));
    });

    test('counts the rest after two names', () {
      final r = _report([
        _issue(title: 'Broken / Damaged Window Glass'),
        _issue(title: 'Fire / Smoke Damage'),
        _issue(title: 'Roof Surface Wear'),
      ]);
      expect(r.heroVerdict, endsWith(' and 1 more.'));
    });

    test('nothing urgent reads as planning', () {
      final r = _report([
        _issue(title: 'Peeling Paint', severity: 'Medium', confidence: 80),
      ]);
      expect(r.heroVerdict, startsWith('Worth planning: '));
    });

    test('no findings', () {
      expect(_report(const []).heroVerdict, 'Nothing stood out in these photos.');
    });
  });

  group('fewer repeated notices', () {
    test("the AI's own words stand alone", () {
      final i = _issue(
        title: 'Broken / Damaged Window Glass',
        fromAiReview: true,
        insight: 'The window glass is missing from this opening',
      );
      expect(i.forensicAiReasoning, 'The window glass is missing from this opening.');
      expect(i.forensicAiReasoning.toLowerCase(), isNot(contains('screening')));
    });

    test('no stock "photo screening only" limiter', () {
      final i = _issue(
        title: 'Broken / Damaged Window Glass',
        location: 'Window',
        fromAiReview: true,
        insight: 'Glass missing.',
      );
      expect(
        i.forensicConfidenceLimiters.join(' ').toLowerCase(),
        isNot(contains('photo screening only')),
      );
    });

    test('homeowners see the checker without the model id', () {
      final r = _report(
        const [],
        source: 'AI photo review · Gemini (gemini-3.6-flash)',
      );
      expect(r.checkedByShortLine, 'Checked by Gemini AI photo review');
      expect(r.checkedByLine, contains('gemini-3.6-flash'));
    });
  });

  group('report layout', () {
    testWidgets('verdict shows; timeline hidden when everything is "today"',
        (tester) async {
      await _pumpReport(
        tester,
        _report([
          _issue(title: 'Broken / Damaged Window Glass'),
          _issue(title: 'Fire / Smoke Damage'),
        ]),
      );
      expect(find.byKey(const Key('report-verdict')), findsOneWidget);
      expect(find.text('Recommended Timeline'), findsNothing);
      expect(find.text('No planned work'), findsNothing);
    });

    testWidgets('timeline shows when findings need different timing',
        (tester) async {
      await _pumpReport(
        tester,
        _report([
          _issue(title: 'Broken / Damaged Window Glass'),
          _issue(title: 'Peeling Paint', severity: 'Medium', confidence: 80),
        ]),
      );
      await tester.scrollUntilVisible(
        find.text('Recommended Timeline'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.text('Recommended Timeline'), findsOneWidget);
      // Only the two buckets with findings, not four rows.
      expect(find.text('No planned work'), findsNothing);
      expect(find.text('No urgent action'), findsNothing);
    });

    testWidgets('cards show confidence only when it is low', (tester) async {
      await _pumpReport(
        tester,
        _report([
          _issue(title: 'Broken / Damaged Window Glass'),
          _issue(title: 'Peeling Paint', severity: 'Medium', confidence: 62),
        ]),
      );
      expect(find.textContaining('95% sure'), findsNothing);
      expect(find.textContaining('95% confidence'), findsNothing);
      await tester.scrollUntilVisible(
        find.textContaining('62% sure'),
        300,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.textContaining('62% sure'), findsWidgets);
    });

    testWidgets('cards show the full location', (tester) async {
      const where =
          'Tall vertical window opening on the side wall above the stairs';
      await _pumpReport(
        tester,
        _report([_issue(title: 'Broken / Damaged Window Glass')]),
      );
      expect(find.text(where), findsWidgets);
    });

    testWidgets('house diagram: one numbered pin per finding and a legend',
        (tester) async {
      await _pumpReport(
        tester,
        _report([
          _issue(
            title: 'Broken / Damaged Window Glass',
            location: 'Front window',
          ),
          _issue(
            title: 'Peeling Paint',
            location: 'Siding near the porch',
            severity: 'Medium',
            confidence: 80,
          ),
        ]),
      );
      expect(find.byKey(const Key('twin-legend')), findsOneWidget);
      expect(find.text('Act now'), findsOneWidget);
      expect(find.text('Looks fine'), findsOneWidget);
      expect(find.byKey(const ValueKey('twin-pin-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('twin-pin-2')), findsOneWidget);
      expect(find.byKey(const ValueKey('twin-pin-3')), findsNothing);
      // Each card carries the same number as its pin.
      expect(find.byKey(const ValueKey('card-number-1')), findsOneWidget);
      expect(find.byKey(const ValueKey('card-number-2')), findsOneWidget);
    });

    testWidgets('two pins on the same area do not overlap', (tester) async {
      await _pumpReport(
        tester,
        _report([
          _issue(title: 'Fire / Smoke Damage', location: 'Roof structure'),
          _issue(
            title: 'Missing / Broken Roof Tiles or Panels',
            location: 'Upper roof slope',
          ),
        ]),
      );
      final a = tester.getRect(find.byKey(const ValueKey('twin-pin-1')));
      final b = tester.getRect(find.byKey(const ValueKey('twin-pin-2')));
      expect(a.overlaps(b), isFalse);
    });

    testWidgets('tapping a pin brings its card into view', (tester) async {
      await _pumpReport(
        tester,
        _report([
          _issue(title: 'Broken / Damaged Window Glass', location: 'Window'),
          _issue(title: 'Fire / Smoke Damage', location: 'Roof structure'),
          _issue(
            title: 'Peeling Paint',
            location: 'Siding near the porch',
            severity: 'Medium',
            confidence: 80,
          ),
        ]),
      );
      final scrollable = tester.state<ScrollableState>(
        find.byType(Scrollable).first,
      );
      // The fire banner pushes the house down, so scroll to the pin first.
      final pin = find.byKey(const ValueKey('twin-pin-3'));
      await tester.ensureVisible(pin);
      await tester.pump();
      final before = scrollable.position.pixels;
      await tester.tap(pin);
      // One frame runs the scroll request, the next ones run its animation.
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pump(const Duration(milliseconds: 500));
      expect(scrollable.position.pixels, greaterThan(before));
    });

    testWidgets("the worst finding's photo sits beside the score",
        (tester) async {
      final photo = CapturePhoto(
        file: XFile.fromData(_png, name: 'front.png', mimeType: 'image/png'),
        label: 'Front of home',
        index: 0,
        slotId: CaptureShotId.front,
      );
      await _pumpReport(
        tester,
        _report(
          [_issue(title: 'Broken / Damaged Window Glass', photoIndex: 0)],
          photoCount: 1,
        ),
        photos: [photo],
      );
      expect(find.byKey(const Key('report-worst-photo')), findsOneWidget);
      expect(find.byKey(const Key('finding-card-photo')), findsOneWidget);
    });
  });
}
