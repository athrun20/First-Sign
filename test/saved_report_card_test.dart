import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/screens/report_history_screen.dart';
import 'package:pillar_ai/services/ai_photo_review_service.dart';
import 'package:pillar_ai/services/report_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_blob_store.dart';

AnalysisIssue _issue(String title, {String severity = 'Medium'}) =>
    AnalysisIssue(
      title: title,
      location: 'Front downspout',
      severity: severity,
      cost: r'$1,800 – $4,100',
      confidence: 95,
      insight: 'Seen in the photo.',
    );

AnalysisReport _report(List<AnalysisIssue> issues, {String? label}) =>
    AnalysisReport(
      overallScore: 88,
      conditionLabel:
          label ??
          'Good — Solid screening; note on Water May Be Dumping Near Foundation',
      estimatedRepairRange: r'$1,800 – $4,100',
      analysisSource: 'AI photo review · Gemini (gemini-3.6-flash)',
      photoCount: 1,
      issues: issues,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('every standard finding has a short title', () {
    for (final title in AiPhotoReviewService.findingCatalog.keys) {
      final short = _issue(title).shortTitle;
      expect(short.length, lessThanOrEqualTo(38), reason: '$title → $short');
      expect(short, isNot(contains('/')), reason: title);
    }
    expect(
      _report([_issue('Water May Be Dumping Near Foundation')]).shortTitle,
      'Water near the foundation',
    );
    // A cautious title stays cautious.
    expect(
      _issue('Foundation Crack / Settlement Signs').shortTitle,
      startsWith('Possible '),
    );
  });

  test('a report without findings still gets an honest title', () {
    expect(_report(const []).shortTitle, 'No findings flagged');
    expect(
      _report(const [], label: 'Insufficient exterior evidence').shortTitle,
      'No clear exterior photos',
    );
  });

  testWidgets('the saved report card uses the short title', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() async {
      await initTestBlobStore();
      await ReportStore.instance.saveFromCapture(
        report: _report([_issue('Water May Be Dumping Near Foundation')]),
        photos: const [],
      );
    });
    expect(ReportStore.instance.reports, hasLength(1));

    await tester.pumpWidget(const MaterialApp(home: ReportHistoryScreen()));
    await tester.pump(const Duration(seconds: 2));
    await tester.scrollUntilVisible(
      find.text('Water near the foundation'),
      200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.textContaining('Solid screening'), findsNothing);
    expect(find.text('Where: Front downspout'), findsOneWidget);
    expect(find.text(r'Planning range $1,800 – $4,100'), findsOneWidget);
    expect(find.text('Low score'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
