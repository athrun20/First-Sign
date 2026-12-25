import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../models/fire_rules.dart';

/// Sits above the score when nothing checked the photos for fire.
class FireNotCheckedNotice extends StatelessWidget {
  const FireNotCheckedNotice({super.key});

  @override
  Widget build(BuildContext context) {
    TextStyle style(double size, FontWeight weight) => GoogleFonts.inter(
      fontSize: size,
      height: 1.45,
      fontWeight: weight,
      color: const Color(0xFF7C2D12),
    );
    return Semantics(
      container: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: const Color(0xFFFFF7ED),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(color: const Color(0xFFEA580C)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(FireRules.notCheckedTitle, style: style(15, FontWeight.w700)),
            const SizedBox(height: 6),
            Text(FireRules.notCheckedBody, style: style(13.5, FontWeight.w500)),
          ],
        ),
      ),
    );
  }
}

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
