// Keeps phone browsers from running out of graphics memory and flickering.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pillar_ai/widgets/digital_twin_house.dart';
import 'package:pillar_ai/widgets/photo_thumb.dart';

void main() {
  testWidgets('a thumbnail never decodes the full-size photo', (tester) async {
    final photo = XFile.fromData(
      File(
        'assets/calibration/healthy_multi/1000017108.jpg',
      ).readAsBytesSync(),
    );
    Widget app() => MaterialApp(
      home: Center(
        child: SizedBox.square(dimension: 100, child: PhotoThumb(photo: photo)),
      ),
    );
    await tester.pumpWidget(app());
    await tester.pump();
    final first = tester.widget<Image>(find.byType(Image)).image;
    await tester.runAsync(
      () => precacheImage(first, tester.element(find.byType(Image))),
    );
    await tester.pump();
    final shown = tester.widget<RawImage>(find.byType(RawImage)).image!;
    expect(shown.width, lessThanOrEqualTo(640));
    expect(shown.height, lessThanOrEqualTo(640));
    expect(shown.width / shown.height, closeTo(4 / 3, 0.02));

    // A rebuild shows the same picture instead of decoding it again.
    await tester.pumpWidget(app());
    expect(tester.widget<Image>(find.byType(Image)).image, first);
  });

  testWidgets('the house on the report holds still on the web', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: DigitalTwinHouse(size: 220, zoneLevels: {}, animate: false),
        ),
      ),
    );
    // Times out if anything still animates.
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
