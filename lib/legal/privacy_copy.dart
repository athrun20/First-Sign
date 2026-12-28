import '../config/app_config.dart';
import '../services/ai_photo_review_service.dart';
import 'cost_copy.dart';
import 'product_copy.dart';

/// On-device privacy / data-use copy and shared screening disclaimers.
///
/// Single source of truth so Home, Report, PDF, Quote, and Privacy stay aligned
/// with real product behavior (local-first storage + Formspree quote email).
abstract final class PrivacyCopy {
  // ── Privacy (data location) ──────────────────────────────────────────────

  static const title = 'Privacy & data';

  /// Summary line for builds with no AI photo service set.
  static const _localShortLine =
      'Photos and reports stay on this device by default. Quote requests email '
      'your contact details and a report summary to our team; a copy is also '
      'saved on this device.';

  /// Which AI service, if any, this build sends scan photos to.
  static AiPhotoProvider? get configuredAiProvider {
    final ai = AiPhotoReviewService();
    return ai.isConfigured ? ai.provider : null;
  }

  /// One-line privacy summary (home footer, profile chip, privacy header).
  static String get shortLine => shortLineFor(configuredAiProvider);

  static String shortLineFor(AiPhotoProvider? provider) => switch (provider) {
    null => _localShortLine,
    AiPhotoProvider.gemini =>
      'Scan photos are sent to Google\'s Gemini AI to be checked. Photos and '
          'reports are saved on this device. Quote requests email your contact '
          'details and a report summary to $quoteRecipients.',
    AiPhotoProvider.claude =>
      'Scan photos are sent to Anthropic\'s Claude AI to be checked. Photos and '
          'reports are saved on this device. Quote requests email your contact '
          'details and a report summary to $quoteRecipients.',
  };

  static String get quoteRecipients => AppConfig.leadRouterConfigured
      ? 'one local contractor and our team'
      : 'our team';

  /// How photos are analyzed, for the privacy screen.
  static String analysisLineFor(AiPhotoProvider? provider) =>
      switch (provider) {
        null =>
          '• Analysis runs on-device using image features. If a Google Cloud '
              'Vision API key is set at build time, images may be sent to '
              'Google for that analysis pass only.',
        AiPhotoProvider.gemini =>
          '• To check your home, the photos from each scan are sent to '
              'Google\'s Gemini AI service, which looks at them and sends back '
              'findings. Under Google\'s free-tier terms, Google may keep the '
              'photos and use them to improve its products, and people at '
              'Google may review them. Please avoid photos that show people, '
              'license plates or personal papers. If Gemini can\'t be reached, '
              'the scan stops and you can try again. Our server counts photo '
              'checks from each internet connection, using scrambled codes '
              'that it deletes within about two days.',
        AiPhotoProvider.claude =>
          '• To check your home, the photos from each scan are sent to '
              'Anthropic\'s Claude AI service, which looks at them and sends '
              'back findings. Under Anthropic\'s commercial terms, the photos '
              'are not used to train its AI models. If Claude can\'t be '
              'reached, the scan stops and you can try again.',
      };

  /// Where a quote request goes, for the privacy screen.
  static String quoteLineFor({required bool leadServer}) => leadServer
      ? '• When you request a quote, we send your contact details and a report '
            'summary (score, top findings, planning range) to our server, which '
            'emails them to one local contractor we pick for your area and to '
            'our team, and sends a short confirmation to the email you entered. '
            'For fire damage, your answers about the fire are sent too. Our '
            'server keeps a record for about 13 months with the property '
            'address, score, type of work and any fire date, but not your '
            'name, phone or email. Your '
            'photos and full report are not sent.\n'
            '• To stop spam, our server counts requests from each internet '
            'connection and email address, using scrambled codes that it '
            'deletes within about two days.\n'
            '• If you rate a contractor, we send your stars and comment to our '
            'server and keep them without your name. Our team reads each review '
            'to check it is real before it counts. Homeowners see only the '
            'average.'
      : '• When you request a quote, we email your contact details and a report '
            'summary (score, top findings, planning range) via Formspree to our '
            'team, and send a short confirmation to the email you entered. A '
            'contractor lead is also saved on this device for follow-up tools.';

  static String get body => bodyFor(configuredAiProvider);

  static String bodyFor(AiPhotoProvider? provider, {bool? leadServer}) =>
      '''
${ProductCopy.displayName} is built local-first.

• Photos you capture are stored on this device (compressed) so you can reopen reports and resume a scan.
${analysisLineFor(provider)}
• Profile details (name, phone, email, address) stay on this device and autofill quote requests — they are not shared until you submit a quote.
${quoteLineFor(leadServer: leadServer ?? AppConfig.leadRouterConfigured)}
• There is no full cloud backup of photos or reports.
• Shared PDFs leave your device when you export or share them. Treat them like any other file you send.
• Demo Mode uses illustrated sample images, not a real property.

You can delete reports from Your reports. Clearing site data (web) or uninstalling the app removes local storage.

This is an AI exterior screening tool — not a licensed home inspection, appraisal, insurance assessment, or engineering report. Confirm findings on-site before major repairs or purchase decisions.
''';

  /// Profile screen intro under the title.
  static const profileIntro =
      'Saved on this device for faster quote requests. Shared only '
      'when you submit a quote.';

  /// Report history empty-state privacy note.
  static const reportsStayLocal =
      'Private by design — saved reports stay on this device until you export a '
      'PDF or request a quote.';

  /// Onboarding welcome line about where photos go.
  static String get onboardingLine => onboardingLineFor(configuredAiProvider);

  static String onboardingLineFor(
    AiPhotoProvider? provider,
  ) => switch (provider) {
    null =>
      'No account needed. Photos and reports stay on this device '
          'until you choose to request a quote through ${ProductCopy.displayName}.',
    AiPhotoProvider.gemini =>
      'No account needed. Photos are sent to Google\'s Gemini AI to be '
          'checked, and your reports are saved on this device.',
    AiPhotoProvider.claude =>
      'No account needed. Photos are sent to Anthropic\'s Claude AI to be '
          'checked, and your reports are saved on this device.',
  };

  // ── Screening disclaimers (consistent everywhere) ────────────────────────

  /// Short chip / footer reminder.
  static const screeningReminder =
      'Screening only — not a licensed inspection. Confirm findings on-site.';

  /// Canonical long disclaimer for report UI + PDF + shared surfaces.
  static const screeningDisclaimer =
      '${ProductCopy.displayName} is an AI-assisted exterior screening tool based only on the photos you submit. '
      'It is not a licensed home inspection, appraisal, engineering report, insurance assessment, '
      'or contractor bid. Confidence scores reflect photo evidence strength — not a guarantee. '
      'Confirm every finding on-site with a qualified pro before repairs, claims, or purchase decisions.';

  /// Short chip/badge text for report headers and PDF.
  static const screeningBadge = 'Photo screening · not an inspection';

  /// Planning-range footnote (report cards, PDF). Canonical text in [CostCopy].
  static const planningRangeNote = CostCopy.footnote;

  // ── Contractor reviews ───────────────────────────────────────────────────

  static const contractorChoice =
      'Hiring them is your choice. First Sign doesn\u2019t guarantee their work.';

  static const reviewNote =
      'Our team checks that each review is real before it counts. Homeowners '
      'see only the average, never your name or comment.';

  // ── Quote request ────────────────────────────────────────────────────────

  static const quoteIntro =
      'Share your contact details so we can arrange a contractor quote. '
      '${CostCopy.inlineNote}';

  static const quoteFootnote =
      'Submitting emails your name, phone, email, address, score, top findings, '
      'and planning range to our team, and sends you a short confirmation at the '
      'email you enter. A copy is also saved on this device for contractor '
      'follow-up. Your photos and full report are not sent with the quote '
      'request.';

  /// [quoteFootnote] when requests go to the First Sign lead server.
  static const quoteFootnoteLeadRouter =
      'Submitting sends your name, phone, email, address, score, top findings '
      'and planning range to one local contractor we pick for your area, and '
      'to our team, and sends you a short confirmation at the email you '
      'enter. A copy is also saved on this device. Your photos and full '
      'report are not sent with the quote request.';

  /// Added to the footnote on a fire quote request.
  static const quoteFootnoteFire =
      'Your answers about the fire and your two confirmations are sent with '
      'it.';

  /// [quoteSentBody] when requests go to the First Sign lead server.
  static const quoteSentBodyLeadRouter =
      'Your quote request went to a local contractor who covers your area, '
      'with a report summary (score, findings, planning range). They can '
      'follow up using the details you shared, and a short confirmation may '
      'arrive at the email you entered. Your photos were not sent with the '
      'request.';

  /// Confirmation after successful remote send.
  static const quoteSentBody =
      'Your quote request was emailed to our team with a report summary '
      '(score, findings, planning range). A short confirmation may also arrive '
      'at the email you entered. A contractor can follow up using the details '
      'you shared. Your photos were not sent with the request.';

  /// Confirmation when only saved locally.
  static const quoteSavedLocalBody =
      'Your details are saved on this device as a contractor lead. '
      'If email is not set up in this build (or the send failed), share your PDF '
      'from the report, or find your request in Profile, under Your quote '
      'requests.';

  /// PDF closing line.
  static const pdfShareNote =
      'Share this PDF with a contractor, or request a quote in ${ProductCopy.displayName} to '
      'email a summary to our team for follow-up.';

  // ── Closer photo / limited visibility (presentation only) ───────────────

  static const closerPhotoTitle = 'Closer photo needed';

  static const closerPhotoBody =
      'This screening used a limited or dark view. Move closer, add more light, '
      'and retake the main elevations for a stronger result.';

  static const closerPhotoAction = 'Retake photos';

  /// Soft capture-flow hint. Does not block continue.
  static const closerPhotoCaptureTip =
      'Low detail detected — a closer or better-lit shot will improve accuracy.';
}
