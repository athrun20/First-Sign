import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pillar_ai/models/capture_models.dart';
import 'package:pillar_ai/services/exterior_analysis_service.dart';

/// A plain, featureless PNG: nothing in it can look like roof damage.
Future<Uint8List> _flatPng(ui.Color color) async {
  const w = 640;
  const h = 480;
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(
    recorder,
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
  );
  canvas.drawRect(
    ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    ui.Paint()..color = color,
  );
  final image = await recorder.endRecording().toImage(w, h);
  final bd = await image.toByteData(format: ui.ImageByteFormat.png);
  return bd!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'stock "Roof & eaves" slot title alone does not report damaged shingles',
    () async {
      final svc = ExteriorAnalysisService(
        forceLocalOnly: true,
        localAnalysisDelay: Duration.zero,
      );
      final bytes = await _flatPng(const ui.Color(0xFF9A9A9A));
      // Same label and a camera-style file name the real Guided Capture
      // flow produces for the roof slot.
      final photo = CapturePhoto(
        file: XFile.fromData(
          bytes,
          name: 'IMG_0001.png',
          mimeType: 'image/png',
        ),
        label: 'Roof & eaves',
        index: 0,
        slotId: CaptureShotId.roof,
      );

      final report = await svc
          .analyzeImageBytes([bytes], capturePhotos: [photo])
          .timeout(const Duration(seconds: 30));

      final titles = report.issues.map((i) => i.title).toList();
      expect(
        titles,
        isNot(contains('Missing / Damaged Shingles')),
        reason: 'A blank photo in the roof slot got: ${titles.join("; ")}',
      );
      expect(
        report.issues.where((i) => i.severity == 'High'),
        isEmpty,
        reason: 'A blank photo in the roof slot got: ${titles.join("; ")}',
      );
    },
    timeout: const Timeout(Duration(seconds: 40)),
  );
}
