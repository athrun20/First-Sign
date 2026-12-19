import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/models/capture_models.dart';
import 'package:pillar_ai/models/saved_report.dart';
import 'package:pillar_ai/services/ai_photo_review_service.dart';
import 'package:pillar_ai/services/evidence_timeline.dart';

CapturePhoto _cap(int index, String label, CaptureShotId slot) => CapturePhoto(
  file: XFile.fromData(
    Uint8List.fromList(const [1, 2, 3]),
    name: '$label.jpg',
    mimeType: 'image/jpeg',
  ),
  label: label,
  index: index,
  slotId: slot,
);

SavedPhoto _saved(int index, String label, CaptureShotId slot) => SavedPhoto(
  index: index,
  label: label,
  slotId: slot,
  bytes: Uint8List.fromList([index + 1, 9, 9, 9]),
);

const _fire = AnalysisIssue(
  title: 'Fire / Smoke Damage',
  location: 'Upper story and roof of the front facade',
  severity: 'High',
  cost: r'$50,000 – $200,000',
  confidence: 95,
  insight: 'Charred framing and a roof burned through.',
  photoIndex: 0,
  sourcePhotoLabel: 'Front of home',
  fromAiReview: true,
);

const _priorRoof = AnalysisIssue(
  title: 'Roof Surface Wear',
  location: 'Upper roof slope near ridge',
  severity: 'High',
  cost: r'$1,000 – $5,000',
  confidence: 95,
  insight: 'Roof surface damaged.',
  photoIndex: 4,
  sourcePhotoLabel: 'Roof & eaves',
  fromAiReview: true,
);

AnalysisReport _report(List<AnalysisIssue> issues) => AnalysisReport(
  overallScore: 40,
  conditionLabel: 'Poor',
  issues: issues,
  estimatedRepairRange: 'TBD',
  analysisSource: 'test',
  photoCount: 6,
);

void main() {
  group('evidence timeline', () {
    test('does not compare the Front photo with a Roof slot photo', () {
      final front = _cap(0, 'Front of home', CaptureShotId.front);
      final roof = _saved(4, 'Roof & eaves', CaptureShotId.roof);
      expect(
        EvidenceTimelinePairing.isComparablePair(
          current: _fire,
          currentPhoto: front,
          prior: _priorRoof,
          priorPhoto: roof,
        ),
        isFalse,
      );
      expect(EvidenceTimelinePairing.isSameSlot(front, roof), isFalse);
    });

    test('still compares two photos from the same slot', () {
      expect(
        EvidenceTimelinePairing.isSameSlot(
          _cap(4, 'Roof & eaves', CaptureShotId.roof),
          _saved(4, 'Roof & eaves', CaptureShotId.roof),
        ),
        isTrue,
      );
    });
  });

  group('house card wording', () {
    test('a finding due today reads as act now', () {
      final r = _report([_fire]);
      expect(r.actNowCount, 1);
      expect(r.monitorContextLine, '1 area needs action now');
      expect(r.photoTrustLine, startsWith('Act now'));
    });

    test('a High finding that needs a closer photo stays calm', () {
      const closer = AnalysisIssue(
        title: 'Broken / Damaged Window Glass',
        location: 'Rear window',
        severity: 'High',
        cost: 'TBD',
        confidence: 60,
        insight: 'Possibly cracked pane.',
        needsCloserPhoto: true,
      );
      final r = _report([closer]);
      expect(r.actNowCount, 0);
      expect(r.monitorContextLine, isNot(contains('action now')));
      expect(r.photoTrustLine, isNot(startsWith('Act now')));
    });
  });

  test('prompt asks for each damaged spot as its own finding', () {
    expect(
      AiPhotoReviewService.systemPrompt,
      contains('Report each separately damaged spot as its own finding'),
    );
  });
}
