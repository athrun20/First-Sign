import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../legal/privacy_copy.dart';
import '../models/lead_contractor.dart';
import '../models/lead_models.dart';
import '../services/lead_store.dart';
import '../services/quote_submit_service.dart';
import '../theme/app_lux.dart';

Future<void> showContractorReviewSheet(
  BuildContext context, {
  required QuoteLead lead,
  required LeadContractor contractor,
  QuoteSubmitService? service,
}) => showModalBottomSheet<void>(
  context: context,
  isScrollControlled: true,
  backgroundColor: AppLux.surface,
  builder: (_) => ContractorReviewSheet(
    lead: lead,
    contractor: contractor,
    service: service,
  ),
);

/// Stars and an optional comment, sent to the lead server.
class ContractorReviewSheet extends StatefulWidget {
  const ContractorReviewSheet({
    super.key,
    required this.lead,
    required this.contractor,
    this.service,
  });

  final QuoteLead lead;
  final LeadContractor contractor;
  final QuoteSubmitService? service;

  @override
  State<ContractorReviewSheet> createState() => _ContractorReviewSheetState();
}

class _ContractorReviewSheetState extends State<ContractorReviewSheet> {
  late int _stars = widget.contractor.myStars ?? 0;
  late bool _jobDone = widget.contractor.myStars != null;
  late final _comment = TextEditingController(text: widget.contractor.myComment);
  late final _service = widget.service ?? QuoteSubmitService();
  bool _sending = false;
  String? _error;

  @override
  void dispose() {
    _comment.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      _sending = true;
      _error = null;
    });
    final comment = _comment.text.trim();
    try {
      await _service.submitReview(
        reviewToken: widget.lead.reviewToken,
        contractorId: widget.contractor.id,
        stars: _stars,
        comment: comment,
      );
    } on QuoteSubmitException catch (e) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _error = e.message;
      });
      return;
    }
    final latest = LeadStore.instance.byId(widget.lead.id) ?? widget.lead;
    await LeadStore.instance.update(
      latest.copyWith(
        contractors: [
          for (final c in latest.contractors)
            c.id == widget.contractor.id ? c.reviewed(_stars, comment) : c,
        ],
      ),
    );
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final body = GoogleFonts.inter(
      fontSize: 13,
      height: 1.45,
      color: AppLux.body,
    );
    return SafeArea(
      child: SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(
          20,
          22,
          20,
          16 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'How did ${widget.contractor.name} do?',
              style: GoogleFonts.inter(
                fontSize: 19,
                fontWeight: FontWeight.w700,
                color: AppLux.charcoal,
              ),
            ),
            const SizedBox(height: 12),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (var n = 1; n <= 5; n++)
                  IconButton(
                    key: ValueKey('star-$n'),
                    tooltip: '$n of 5',
                    isSelected: n <= _stars,
                    iconSize: 36,
                    color: n <= _stars ? AppLux.warning : AppLux.muted,
                    onPressed: _sending
                        ? null
                        : () => setState(() => _stars = n),
                    icon: Icon(
                      n <= _stars
                          ? Icons.star_rounded
                          : Icons.star_outline_rounded,
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            TextField(
              controller: _comment,
              enabled: !_sending,
              minLines: 2,
              maxLines: 5,
              maxLength: 1000,
              decoration: const InputDecoration(
                labelText: 'What went well or badly? (optional)',
                border: OutlineInputBorder(),
              ),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              value: _jobDone,
              onChanged: _sending
                  ? null
                  : (v) => setState(() => _jobDone = v ?? false),
              title: Text('They did work at my property', style: body),
            ),
            Text(PrivacyCopy.reviewNote, style: body),
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!, style: body.copyWith(color: AppLux.danger)),
            ],
            const SizedBox(height: 14),
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                style: AppLux.primaryButton(),
                onPressed: _sending || _stars == 0 || !_jobDone ? null : _send,
                child: Text(_sending ? 'Sending…' : 'Send review'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
