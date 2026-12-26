import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../legal/privacy_copy.dart';
import '../models/lead_contractor.dart';
import '../theme/app_lux.dart';

/// Who got the homeowner's request: ratings and checks, so they can decide.
class ContractorInfoCard extends StatelessWidget {
  const ContractorInfoCard({
    super.key,
    required this.contractor,
    this.title = 'Your contractor',
    this.onRate,
  });

  final LeadContractor contractor;
  final String title;

  /// Opens the review sheet. Null hides the button.
  final VoidCallback? onRate;

  static String _count(int n) => '$n review${n == 1 ? '' : 's'}';

  @override
  Widget build(BuildContext context) {
    final c = contractor;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: AppLux.card(radius: AppLux.radius3xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: GoogleFonts.inter(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: AppLux.muted,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            c.name,
            style: GoogleFonts.inter(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: AppLux.charcoal,
              letterSpacing: -0.2,
            ),
          ),
          const SizedBox(height: 12),
          _line(
            Icons.star_rounded,
            c.rating == null
                ? 'No First Sign reviews yet'
                : '${c.rating!.toStringAsFixed(1)} from First Sign homeowners '
                      '(${_count(c.reviewCount)})',
            known: c.rating != null,
          ),
          if (c.googleRating != null)
            _line(
              Icons.star_rounded,
              '${c.googleRating!.toStringAsFixed(1)} on Google Maps '
              '(${_count(c.googleReviewCount)})',
            ),
          _line(
            Icons.badge_outlined,
            c.registration.isEmpty
                ? 'Registration not on file. Ask for it before you hire.'
                : 'Registration ${c.registration}, looked up '
                      '${c.registrationCheckedOn}',
            known: c.registration.isNotEmpty,
          ),
          _line(
            Icons.verified_user_outlined,
            c.insuranceValidUntil.isEmpty
                ? 'Insurance not on file. Ask for proof before you hire.'
                : 'Insurance on file, valid until ${c.insuranceValidUntil}',
            known: c.insuranceValidUntil.isNotEmpty,
          ),
          const SizedBox(height: 4),
          Text(
            PrivacyCopy.contractorChoice,
            style: GoogleFonts.inter(
              fontSize: 12,
              height: 1.4,
              fontWeight: FontWeight.w500,
              color: AppLux.muted,
            ),
          ),
          if (c.myStars != null) ...[
            const SizedBox(height: 12),
            Text(
              'You rated them ${c.myStars} of 5',
              style: GoogleFonts.inter(
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
                color: AppLux.tealDeep,
              ),
            ),
          ],
          if (onRate != null) ...[
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton(
                onPressed: onRate,
                style: OutlinedButton.styleFrom(
                  backgroundColor: AppLux.tealMist,
                  foregroundColor: AppLux.tealDeep,
                  side: BorderSide(color: AppLux.teal.withValues(alpha: 0.4)),
                  minimumSize: const Size.fromHeight(46),
                ),
                child: Text(
                  c.myStars == null ? 'Rate this contractor' : 'Change my review',
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _line(IconData icon, String text, {bool known = true}) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: known ? AppLux.teal : AppLux.muted),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            text,
            style: GoogleFonts.inter(
              fontSize: 13.5,
              height: 1.4,
              fontWeight: FontWeight.w500,
              color: known ? AppLux.charcoal : AppLux.body,
            ),
          ),
        ),
      ],
    ),
  );
}
