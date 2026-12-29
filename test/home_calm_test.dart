// The home screen must not redraw nonstop on the web: phones flicker.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pillar_ai/screens/home_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_blob_store.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initTestBlobStore);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> open(WidgetTester tester, {required bool animate}) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: HomeScreen(animate: animate)));
    // Long enough for the entrance and the first-run guide.
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  testWidgets('web look: nothing moves once the screen has opened', (
    tester,
  ) async {
    await open(tester, animate: false);
    expect(find.text('Start a Full Scan'), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('app look keeps the glow moving', (tester) async {
    await open(tester, animate: true);
    expect(tester.binding.hasScheduledFrame, isTrue);
  });
}
