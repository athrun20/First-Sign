import 'dart:async' show unawaited;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../services/lead_store.dart';
import '../theme/app_lux.dart';
import '../widgets/contractor_info_card.dart';
import '../widgets/contractor_review_sheet.dart';

/// The homeowner's own quote requests, who got each one, and reviews.
class MyRequestsScreen extends StatefulWidget {
  const MyRequestsScreen({super.key});

  @override
  State<MyRequestsScreen> createState() => _MyRequestsScreenState();
}

class _MyRequestsScreenState extends State<MyRequestsScreen> {
  @override
  void initState() {
    super.initState();
    unawaited(LeadStore.instance.ensureLoaded());
  }

  @override
  Widget build(BuildContext context) {
    final muted = GoogleFonts.inter(
      fontSize: 13.5,
      height: 1.5,
      color: AppLux.body,
    );
    return Scaffold(
      backgroundColor: AppLux.bg,
      appBar: AppBar(
        backgroundColor: AppLux.bg,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        foregroundColor: AppLux.charcoal,
        title: Text(
          'Your quote requests',
          style: GoogleFonts.inter(
            fontWeight: FontWeight.w600,
            fontSize: AppLux.titleMd,
          ),
        ),
      ),
      body: ListenableBuilder(
        listenable: LeadStore.instance,
        builder: (context, _) {
          final leads = LeadStore.instance.leads;
          return ListView(
            padding: const EdgeInsets.fromLTRB(
              AppLux.pagePaddingH,
              8,
              AppLux.pagePaddingH,
              28,
            ),
            children: [
              if (leads.isEmpty)
                Text(
                  'No requests yet. When you ask for a quote, you can see who '
                  'got it here and rate them after the job.',
                  style: muted,
                ),
              for (final lead in leads) ...[
                Text(
                  lead.address,
                  style: GoogleFonts.inter(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: AppLux.charcoal,
                  ),
                ),
                const SizedBox(height: 2),
                Text(lead.relativeDateLabel, style: muted),
                const SizedBox(height: 10),
                if (lead.contractors.isEmpty)
                  Text('No contractor shown for this request.', style: muted),
                for (final c in lead.contractors) ...[
                  ContractorInfoCard(
                    contractor: c,
                    title: 'Got your request',
                    onRate: lead.reviewToken.isEmpty
                        ? null
                        : () => unawaited(
                            showContractorReviewSheet(
                              context,
                              lead: lead,
                              contractor: c,
                            ),
                          ),
                  ),
                  const SizedBox(height: 10),
                ],
                const SizedBox(height: 18),
              ],
            ],
          );
        },
      ),
    );
  }
}
