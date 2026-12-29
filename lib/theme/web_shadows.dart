import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../widgets/glass_panel.dart' show kRichEffects;

/// [shadows] without blur on the web.
///
/// The browser draws a blurred shadow through a temporary image on the
/// graphics chip. On one Android phone, everything drawn after the blurred
/// glow on the home screen came out torn. Stacked see-through layers give the
/// same soft edge using plain shapes only.
List<BoxShadow> webShadows(
  List<BoxShadow> shadows, {
  bool blur = kRichEffects,
}) {
  if (blur) return shadows;
  return [
    for (final s in shadows)
      if (s.blurRadius <= 0) s else ..._layers(s),
  ];
}

Iterable<BoxShadow> _layers(BoxShadow s) sync* {
  // Layers fainter than about 4/255 get rounded, which tints the card.
  final faintest = (s.color.a * 255 / 4).floor();
  final count = math.min((s.blurRadius / 2).round(), faintest).clamp(1, 16);
  final color = s.color.withValues(alpha: s.color.a / count);
  for (var i = 0; i < count; i++) {
    // From half the blur outside the shape to half the blur inside it.
    final out = s.blurRadius * (0.5 - (i + 0.5) / count);
    yield BoxShadow(
      color: color,
      offset: s.offset,
      spreadRadius: s.spreadRadius + out,
    );
  }
}
