// A picked photo must survive the phone changing or closing its file.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pillar_ai/screens/guided_capture_screen.dart';
import 'package:pillar_ai/services/held_photo.dart';

final _house = File(
  'assets/calibration/healthy_multi/1000017108.jpg',
).readAsBytesSync();

/// Like a picked file on the web: works [reads] times, then the link is dead.
class _FlakyFile extends XFile {
  _FlakyFile(this.reads) : super('blob:photo');
  int reads;

  @override
  String get name => 'front.jpg';

  @override
  Future<Uint8List> readAsBytes() async {
    if (reads-- <= 0) throw Exception('Could not load Blob from its URL.');
    return _house;
  }
}

class _Picker extends ImagePicker {
  _Picker(this.file);
  final XFile file;

  @override
  Future<XFile?> pickImage({
    required ImageSource source,
    double? maxWidth,
    double? maxHeight,
    int? imageQuality,
    CameraDevice preferredCameraDevice = CameraDevice.rear,
    bool requestFullMetadata = true,
  }) async => file;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a held photo is read once and keeps working', () async {
    final held = await HeldPhoto.holdAll([_FlakyFile(1), _FlakyFile(0)]);
    expect(held.failed, 1);
    final photo = held.photos.single;
    expect(await photo.readAsBytes(), _house);
    expect(await photo.readAsBytes(), _house);
    expect(await photo.length(), _house.length);
    expect(photo.name, 'front.jpg');
    // Holding it again doesn't touch the dead link.
    expect((await HeldPhoto.holdAll([photo])).failed, 0);
  });

  testWidgets('a photo that never opens is reported, not added', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: GuidedCaptureScreen(
          singlePhotoMode: true,
          picker: _Picker(_FlakyFile(0)),
        ),
      ),
    );
    await tester.pump();
    await tester.tap(find.text('Gallery').first);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(find.textContaining('couldn’t be opened'), findsOneWidget);
    expect(find.textContaining('Continue'), findsNothing);
    await tester.pump(const Duration(seconds: 12));
  });
}
