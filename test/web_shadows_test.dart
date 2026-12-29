// Blurred shadows came out garbled on an Android phone's browser.
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pillar_ai/theme/web_shadows.dart';

void main() {
  const glow = [
    BoxShadow(color: Color(0x5200AA66), blurRadius: 24, offset: Offset(0, 10)),
    BoxShadow(color: Color(0x10000000), spreadRadius: 2),
  ];

  test('web look: a soft edge with no blur', () {
    final web = webShadows(glow, blur: false);
    expect(web.every((s) => s.blurRadius == 0), isTrue);
    final layers = web.take(web.length - 1).toList();
    expect(
      layers.fold<double>(0, (sum, s) => sum + s.color.a),
      closeTo(glow.first.color.a, 0.001),
    );
    expect(layers.every((s) => s.offset == const Offset(0, 10)), isTrue);
    expect(layers.first.spreadRadius, greaterThan(0));
    expect(layers.last.spreadRadius, lessThan(0));
    expect(web.last, glow.last);
  });

  test('app look keeps the blur', () {
    expect(webShadows(glow, blur: true), same(glow));
  });
}
