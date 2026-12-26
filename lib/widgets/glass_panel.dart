import 'dart:ui' show ImageFilter;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';

/// Whether blurs and endless glow animations are safe to draw.
///
/// Off on the web: phone browsers can show flickering coloured streaks when a
/// card blurs what is behind it while something on it animates every frame.
const bool kRichEffects = !kIsWeb;

/// Rounded card that softly blurs what is behind it. Where [kRichEffects] is
/// off it sits on a plain [backing] instead, which looks almost the same.
class GlassPanel extends StatelessWidget {
  const GlassPanel({
    super.key,
    required this.radius,
    required this.backing,
    required this.child,
    this.blur = kRichEffects,
  });

  final double radius;
  final Color backing;
  final Widget child;
  final bool blur;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(radius),
    child: blur
        ? BackdropFilter(
            filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
            child: child,
          )
        : ColoredBox(color: backing, child: child),
  );
}
