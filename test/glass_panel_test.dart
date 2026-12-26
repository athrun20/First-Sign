import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pillar_ai/widgets/condition_score_dial.dart';
import 'package:pillar_ai/widgets/glass_panel.dart';

void main() {
  Widget panel({required bool rich}) => MaterialApp(
    home: Center(
      child: GlassPanel(
        radius: 20,
        backing: Colors.white,
        blur: rich,
        child: ConditionScoreDial(score: 88, size: 148, glows: rich),
      ),
    ),
  );

  testWidgets('web look: no background blur and nothing left animating', (
    tester,
  ) async {
    await tester.pumpWidget(panel(rich: false));
    expect(find.byType(BackdropFilter), findsNothing);
    // Times out if the glow still pulses.
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(find.text('88'), findsOneWidget);
  });

  testWidgets('app look keeps the blur and the glow', (tester) async {
    await tester.pumpWidget(panel(rich: true));
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(tester.binding.hasScheduledFrame, isTrue);
  });
}
