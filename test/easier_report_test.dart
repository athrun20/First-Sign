// Pinned report actions and photos in the PDF (Dec 22 usability fixes).
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/models/capture_models.dart';
import 'package:pillar_ai/screens/analysis_report_screen.dart';
import 'package:pillar_ai/services/report_pdf_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

// A 1x1 PNG.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);

AnalysisReport _report() => const AnalysisReport(
  overallScore: 40,
  conditionLabel: 'Attention needed',
  estimatedRepairRange: 'TBD',
  analysisSource: 'test',
  photoCount: 2,
  issues: [
    AnalysisIssue(
      title: 'Broken / Damaged Window Glass',
      location: 'Side wall window',
      severity: 'High',
      cost: 'TBD',
      confidence: 95,
      insight: 'Glass missing.',
      photoIndex: 0,
    ),
  ],
);

List<CapturePhoto> _photos() => [
  CapturePhoto(
    file: XFile.fromData(_png, name: 'front.png', mimeType: 'image/png'),
    label: 'Front of home',
    index: 0,
    slotId: CaptureShotId.front,
  ),
  // Not a real image: the PDF should leave it out, not fail.
  CapturePhoto(
    file: XFile.fromData(
      Uint8List.fromList([1, 2, 3]),
      name: 'broken.png',
      mimeType: 'image/png',
    ),
    label: 'Left side',
    index: 1,
    slotId: CaptureShotId.left,
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  test(
    'PDF includes readable photos and skips broken ones',
    () async {
      final service = ReportPdfService();
      final plain = await service.buildPdfBytes(_report());
      final withPhotos = await service.buildPdfBytes(
        _report(),
        photos: _photos(),
      );
      expect(String.fromCharCodes(withPhotos.take(4)), '%PDF');
      expect(withPhotos.length, greaterThan(plain.length));
    },
    timeout: const Timeout(Duration(minutes: 1)),
  );

  testWidgets('quote and share stay pinned at the bottom of the report', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AnalysisReportScreen(photos: const [], report: _report()),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 800));

    expect(find.byKey(const Key('report-action-bar')), findsOneWidget);
    // Visible without scrolling.
    expect(find.text('Request a quote'), findsOneWidget);
    expect(find.text('Share PDF'), findsOneWidget);
    // Only as tall as its buttons, not covering the report.
    expect(
      tester.getSize(find.byKey(const Key('report-action-bar'))).height,
      lessThan(120),
    );
  });
}
