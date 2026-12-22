// A quote request that fails to send must not look like it was sent or
// handed off. The homeowner stays on the form with a clear message and can
// try again (Dec 22 delivery check).
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/screens/quote_confirmation_screen.dart';
import 'package:pillar_ai/screens/request_quote_screen.dart';
import 'package:pillar_ai/services/local_blob_store.dart';
import 'package:pillar_ai/services/quote_submit_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _report = AnalysisReport(
  overallScore: 62,
  conditionLabel: 'Mixed',
  estimatedRepairRange: r'$500 – $1,500',
  analysisSource: 'test',
  photoCount: 0,
  issues: [
    AnalysisIssue(
      title: 'Missing / Damaged Shingles',
      location: 'Front slope',
      severity: 'High',
      cost: r'$500 – $1,500',
      confidence: 90,
      insight: 'Replace damaged tabs.',
    ),
  ],
);

Future<void> _fillForm(WidgetTester tester) async {
  final fields = find.byType(TextFormField);
  await tester.enterText(fields.at(0), 'Ada Lovelace');
  await tester.enterText(fields.at(1), '404 555 0100');
  await tester.enterText(fields.at(2), 'ada@example.com');
  await tester.enterText(fields.at(3), '123 Peachtree St, Atlanta, GA 30301');
  await tester.pump();
}

Future<void> _pumpScreen(
  WidgetTester tester,
  QuoteSubmitService service,
) async {
  tester.view.physicalSize = const Size(900, 3200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      home: RequestQuoteScreen(report: _report, submitService: service),
    ),
  );
  await tester.pump();
}

/// Taps send and lets the fake HTTP call and in-memory storage finish.
///
/// No real time passes (no runAsync): with real time, google_fonts' font
/// downloads would finish and fail the test. Photo storage is opened in
/// setUpAll, and with no photos the lead save touches only the mocked
/// SharedPreferences.
Future<void> _send(WidgetTester tester) async {
  await tester.tap(find.text('Send quote request'));
  for (var i = 0; i < 20; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() async {
    await LocalBlobStore.instance.init();
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test('failure message says nobody has the request yet', () {
    final msg = quoteSendFailedMessage('Form not found');
    expect(msg, startsWith('Form not found '));
    expect(msg, contains('no contractor has it yet'));
    expect(msg, contains('Try sending again'));
  });

  testWidgets('failed send stays on the form with a retry, not "sent"', (
    tester,
  ) async {
    var posts = 0;
    final service = QuoteSubmitService(
      client: MockClient((request) async {
        posts++;
        return http.Response('{"error":"Form not found"}', 404);
      }),
      endpoint: 'https://formspree.io/f/testform1',
      contractorsOverride: const [],
    );

    await _pumpScreen(tester, service);
    expect(find.text('Send quote request'), findsOneWidget);
    await _fillForm(tester);
    await _send(tester);

    expect(posts, 1);
    expect(find.byType(QuoteConfirmationScreen), findsNothing);
    expect(find.byType(RequestQuoteScreen), findsOneWidget);
    expect(find.textContaining('no contractor has it yet'), findsOneWidget);
    expect(find.text('Send quote request'), findsOneWidget);

    // Let the notice close before the test ends.
    await tester.pump(const Duration(seconds: 6));
  });

  testWidgets('successful send lands on "Request sent"', (tester) async {
    var posts = 0;
    final service = QuoteSubmitService(
      client: MockClient((request) async {
        posts++;
        return http.Response('{"ok":true}', 200);
      }),
      endpoint: 'https://formspree.io/f/testform1',
      contractorsOverride: const [],
    );

    await _pumpScreen(tester, service);
    await _fillForm(tester);
    await _send(tester);

    expect(posts, greaterThanOrEqualTo(1));
    expect(find.byType(QuoteConfirmationScreen), findsOneWidget);
    expect(find.text('Request sent'), findsOneWidget);
  });
}
