import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../models/fire_rules.dart';

/// Red safety notice that sits above the score in fire mode.
class FireSafetyBanner extends StatelessWidget {
  const FireSafetyBanner({super.key});

  static const _red = Color(0xFFB91C1C);

  @override
  Widget build(BuildContext context) {
    TextStyle style(double size, FontWeight weight) => GoogleFonts.inter(
      fontSize: size,
      height: 1.4,
      fontWeight: weight,
      color: Colors.white,
    );
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 16),
        decoration: BoxDecoration(
          color: _red,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(FireRules.bannerTitle, style: style(16.5, FontWeight.w700)),
            const SizedBox(height: 10),
            for (final step in FireRules.bannerSteps)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('•  ', style: style(14, FontWeight.w500)),
                    Expanded(
                      child: Text(step, style: style(14, FontWeight.w500)),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
