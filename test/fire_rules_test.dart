import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pillar_ai/legal/cost_copy.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/models/contractor_models.dart';
import 'package:pillar_ai/models/fire_rules.dart';
import 'package:pillar_ai/models/lead_models.dart';
import 'package:pillar_ai/screens/analysis_report_screen.dart';
import 'package:pillar_ai/screens/request_quote_screen.dart';
import 'package:pillar_ai/services/ai_photo_review_service.dart';
import 'package:pillar_ai/services/contractor_matching.dart';
import 'package:pillar_ai/services/quote_submit_service.dart';
import 'package:pillar_ai/services/report_pdf_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_blob_store.dart';

final _service = AiPhotoReviewService(
  geminiApiKey: 'test-key',
  provider: 'gemini',
);

/// Runs an AI answer through the same parsing a real scan uses.
AnalysisReport scan(
  List<Map<String, Object?>> findings, {
  List<String> notes = const [],
  int photos = 1,
}) => _service.parseResponse(
  jsonEncode({
    'candidates': [
      {
        'finishReason': 'STOP',
        'content': {
          'parts': [
            {
              'text': jsonEncode({
                'shows_home_exterior': true,
                'photo_notes': notes,
                'findings': findings,
              }),
            },
          ],
        },
      },
    ],
    'modelVersion': 'gemini-3.6-flash',
  }),
  photos: const [],
  photoCount: photos,
);

Map<String, Object?> finding(
  String title,
  String location,
  String sees, {
  String severity = 'High',
  int confidence = 95,
  int low = 0,
  int high = 0,
  bool closer = false,
  int photo = 1,
}) => {
  'title': title,
  'severity': severity,
  'photo_number': photo,
  'location': location,
  'what_i_see': sees,
  'confidence': confidence,
  'needs_closer_photo': closer,
  'cost_low': low,
  'cost_high': high,
};

final window = finding(
  'Broken / Damaged Window Glass',
  'Stairwell window on the side wall',
  'The window glass is missing.',
  confidence: 98,
  low: 300,
  high: 1000,
);

// Rebuilt from the doc's description of the Dec 24 scan: a broken window at
// $300 to $1,000 beside a burned-open roof. The original photo and the AI's
// raw answer are not in this repo.
AnalysisReport totowa() => scan(
  [
    window,
    finding(
      'Fire / Smoke Damage',
      'Roof and upper floor',
      'The roof is burned through and the upper floor is open to the sky, '
          'with charred framing.',
      confidence: 90,
      low: 50000,
      high: 150000,
    ),
  ],
  notes: ['Burned-through roof, charred framing and a broken window.'],
);

AnalysisReport smokeOnly() => scan([
  window,
  finding(
    'Fire / Smoke Damage',
    'Siding above the back door',
    'Smoke staining on the siding. Nothing is burned through.',
    severity: 'Medium',
    confidence: 82,
  ),
]);

AnalysisReport lowConfidence() => scan([
  window,
  finding(
    'Fire / Smoke Damage',
    'Siding near the vent',
    'Dark marks that could be soot.',
    severity: 'Medium',
    confidence: 60,
  ),
]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => SharedPreferences.setMockInitialValues({}));

  // The test font is about twice as wide as the real one, so this is wide.
  Future<void> pump(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(800, 5000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: screen));
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
  }

  Future<void> pumpReport(WidgetTester tester, AnalysisReport r) =>
      pump(tester, AnalysisReportScreen(photos: const [], report: r));

  group('doc test cases', () {
    testWidgets('1. Totowa house', (tester) async {
      final r = totowa();
      expect(r.fireLevel, FireLevel.burnThrough);
      expect(r.overallScore, lessThanOrEqualTo(15));
      expect(
        r.conditionLabel,
        'Unsafe: major fire damage to the roof and upper floor.',
      );
      expect(r.issuesByPriority.first.title, 'Fire / Smoke Damage');
      expect(r.heroVerdict, startsWith('Act now: Fire / Smoke Damage.'));
      expect(r.priorityStory, startsWith('Highest priority: Fire'));
      expect(r.estimatedRepairRange, CostCopy.fireNotPriced);

      await pumpReport(tester, r);
      expect(find.text('Recommended Timeline'), findsNothing);
      expect(find.textContaining('Full Scan'), findsNothing);
      expect(find.text('Retake'), findsNothing);
      final banner = find.byKey(const Key('fire-safety-banner'));
      final verdict = find.byKey(const Key('report-verdict'));
      final estimate = find.byKey(const Key('fire-estimate'));
      expect(
        tester.getBottomLeft(banner).dy,
        lessThan(tester.getTopLeft(verdict).dy),
      );
      expect(find.textContaining('Unsafe'), findsWidgets);
      expect(find.text(FireRules.quoteAction), findsOneWidget);
      expect(find.text('Request a quote'), findsNothing);
      // The only dollar figure is the window, inside the estimate card.
      final money = find.textContaining(r'$');
      expect(money, findsOneWidget);
      expect(find.descendant(of: estimate, matching: money), findsOneWidget);
      expect(tester.widget<Text>(money).data, r'$300 – $1,000');
      expect(
        find.text(
          'Board up the window once a pro says the house is safe to approach.',
        ),
        findsOneWidget,
      );
    });

    testWidgets('2. Smoke staining on siding only', (tester) async {
      final r = smokeOnly();
      expect(r.fireLevel, FireLevel.limited);
      expect(r.overallScore, lessThanOrEqualTo(35));
      expect(r.conditionLabel, 'Serious damage: smoke damage to the siding.');
      expect(r.issuesByPriority.first.title, 'Fire / Smoke Damage');
      await pumpReport(tester, r);
      expect(find.byKey(const Key('fire-safety-banner')), findsOneWidget);
      expect(find.textContaining('Serious damage'), findsWidgets);
    });

    testWidgets('3. Fire finding at 60% confidence', (tester) async {
      final r = lowConfidence();
      expect(r.isFireMode, isFalse);
      expect(r.overallScore, greaterThan(35));
      expect(r.issuesByPriority.last.timeframe, FindingTimeframe.within30Days);
      expect(r.issuesByPriority.first.title, 'Broken / Damaged Window Glass');
      expect(
        r.issuesByPriority.last.companionNextStep,
        'Possible fire damage. Have a pro confirm.',
      );
      await pumpReport(tester, r);
      expect(find.byKey(const Key('fire-safety-banner')), findsNothing);
      expect(find.text(FireRules.possibleFireLine), findsOneWidget);
      expect(find.text('Request a quote'), findsOneWidget);
    });

    testWidgets('4. No fire at all', (tester) async {
      final r = scan([window], photos: 2);
      expect(r.isFireMode, isFalse);
      expect(r.overallScore, 76);
      expect(
        r.conditionLabel,
        'Attention needed — Prioritize Broken / Damaged Window Glass (screening)',
      );
      expect(r.estimatedRepairRange, r'$300 – $1,000');
      expect(identical(r.withFireRules(), r), isTrue);
      await pumpReport(tester, r);
      expect(find.byKey(const Key('fire-safety-banner')), findsNothing);
      expect(find.text('Request a quote'), findsOneWidget);
    });
  });

  group('when fire mode starts', () {
    test('70% is enough, 69% is not', () {
      AnalysisReport at(int c) => scan([
        finding('Fire / Smoke Damage', 'Siding', 'Scorched.', confidence: c),
      ]);
      expect(at(70).fireLevel, FireLevel.limited);
      expect(at(69).isFireMode, isFalse);
    });

    test('burn-through wording is enough at any confidence', () {
      final r = scan([
        window,
        finding(
          'Fire / Smoke Damage',
          'Roof',
          'The roof is burned through.',
          confidence: 55,
          closer: true,
        ),
      ]);
      expect(r.fireLevel, FireLevel.burnThrough);
      expect(r.issuesByPriority.first.isFireDamageFinding, isTrue);
      expect(r.heroVerdict, startsWith('Act now: Fire'));
    });

    test('a fire only the photo notes describe still leads the list', () {
      final r = scan([window], notes: ['The roof is burned through.']);
      expect(r.fireLevel, FireLevel.burnThrough);
      expect(r.issues, hasLength(2));
      expect(r.issuesByPriority.first.title, 'Fire / Smoke Damage');
      expect(r.withFireRules().toJson(), r.toJson());
    });

    test('wording', () {
      const yes = [
        'Burned-through roof.',
        'The roof has burned away.',
        'Charred rafters are visible.',
        'Roof framing is badly charred.',
        'Fire damage. The upper floor is open to the sky.',
        'After the fire, part of the roof has collapsed.',
        'Fire caused a partial collapse of the front wall.',
        'No shingles left, roof burned through.',
        'No damage to the garage but the roof is burned through.',
      ];
      const no = [
        'Smoke staining on the siding.',
        'Charred siding near the wall vent.',
        'Fire damage, but the roof is not burned through.',
        'Fire marks on the wall with no burn-through.',
        'Soot on the wall. No fire, collapse or burn-through of the roof.',
        'Fire damage. The roof has not collapsed.',
        'Fire damage. The roof could collapse.',
        'Soot on the wall and a collapsed gutter.',
        // Storm damage is not fire damage.
        'The roof has collapsed under a fallen tree.',
        'The attic is open to the sky.',
        'Fireplace chimney; the porch roof collapsed.',
      ];
      for (final t in yes) {
        expect(FireRules.describesBurnThrough(t), isTrue, reason: t);
      }
      for (final t in no) {
        expect(FireRules.describesBurnThrough(t), isFalse, reason: t);
      }
    });
  });

  test('fire mode order: structural, openings, hazards, the rest', () {
    final r = scan([
      finding(
        'Peeling / Failing Exterior Paint',
        'Trim',
        'Paint is flaking.',
        confidence: 95,
      ),
      finding(
        'Cracked / Damaged Siding',
        'Front wall',
        'Siding is hanging off the wall.',
      ),
      window,
      finding(
        'Foundation Crack / Settlement Signs',
        'Base',
        'A long crack.',
        severity: 'Medium',
        confidence: 75,
      ),
      finding('Fire / Smoke Damage', 'Siding', 'Scorched.', confidence: 72),
    ]);
    expect(r.issuesByPriority.map((i) => i.title), [
      'Fire / Smoke Damage',
      'Foundation Crack / Settlement Signs',
      'Broken / Damaged Window Glass',
      'Cracked / Damaged Siding',
      'Peeling / Failing Exterior Paint',
    ]);
  });

  test('Full story: safety line first, one photo warning, no model name', () {
    final r = totowa();
    final chapters = r.storyChapters;
    final story = chapters.take(4).map((c) => c.body).join('\n');
    expect(chapters.first.body, startsWith(FireRules.bannerTitle));
    expect('single'.allMatches(story.toLowerCase()), hasLength(1));
    expect(story, isNot(contains('Gemini')));
  });

  test('a report saved before the rules gets them when reopened', () {
    final old = totowa().toJson()
      ..['overallScore'] = 40
      ..['conditionLabel'] = 'Poor — Major fire damage (screening)'
      ..['estimatedRepairRange'] =
          r'$300 – $1,000 plus fire damage, not priced from photos';
    final r = AnalysisReport.fromJson(old);
    expect(r.overallScore, 15);
    expect(r.conditionLabel, startsWith('Unsafe:'));
    expect(r.estimatedRepairRange, CostCopy.fireNotPriced);
  });

  test('the fire PDF builds', () async {
    expect(await ReportPdfService().buildPdfBytes(totowa()), isNotEmpty);
  });

  group('routing', () {
    Contractor pro(String id, List<String> trades) => Contractor(
      id: id,
      name: id,
      trades: trades,
      email: '$id@example.com',
      createdAt: DateTime(2026),
    );
    final directory = [
      pro('roofer', ['roofing']),
      pro('general', ['general']),
      pro('restore-a', ['fire and water restoration']),
      pro('restore-b', ['restoration']),
    ];
    QuoteLead lead(AnalysisReport r) => QuoteLead.fromReport(
      name: 'Test',
      phone: '5551234567',
      email: 'test@example.com',
      address: '1 Test St, Totowa, NJ',
      preferredContact: 'Anytime',
      homeownerNotes: '',
      report: r,
      fireAnswers: r.isFireMode
          ? const FireLeadAnswers(
              fireDate: '2026-12-20',
              claimOpen: 'Yes',
              adjusterAssigned: 'No',
              occupied: 'No',
              ownerConfirmed: true,
              callConfirmed: true,
            )
          : null,
    );

    test('fire goes to restoration contractors only', () {
      List<String> ids(AnalysisReport r) => [
        for (final m in matchContractors(contractors: directory, report: r))
          m.contractor.id,
      ];
      expect(ids(totowa()), ['restore-a', 'restore-b']);
      expect(ids(smokeOnly()), ['restore-a', 'restore-b']);
      expect(ids(scan([window])), ['general']);
    });

    test('the lead server payload is tagged only for fire', () {
      final r = totowa();
      final p = QuoteSubmitService.leadRouterPayload(
        lead: lead(r),
        report: r,
        findings: '',
      );
      expect(p['lead_type'], 'fire');
      expect(p['trades'], ['restoration']);
      expect(p['fire_date'], '2026-12-20');
      expect(p['insurance_claim_open'], 'Yes');
      final plain = scan([window]);
      expect(
        QuoteSubmitService.leadRouterPayload(
          lead: lead(plain),
          report: plain,
          findings: '',
        ),
        isNot(contains('lead_type')),
      );
      expect(
        QuoteLead.fromJson(lead(r).toJson()).fireAnswers?.lines,
        lead(r).fireAnswers?.lines,
      );
    });

    test('without the lead server, one contractor is emailed', () async {
      final sent = <Map<String, dynamic>>[];
      final service = QuoteSubmitService(
        endpoint: 'https://formspree.io/f/abcdwxyz',
        confirmEndpoint: 'https://formspree.io/f/abcdwxyz',
        contractorNotifyEndpoint: 'https://formspree.io/f/abcdwxyz',
        client: MockClient((req) async {
          sent.add(jsonDecode(req.body) as Map<String, dynamic>);
          return http.Response('{"ok":true}', 200);
        }),
      );
      await service.submit(lead: lead(totowa()), contractors: directory);
      final invitees = sent.where(
        (p) => p['submission_type'] == 'invitee_lead_notify',
      );
      expect(invitees.map((p) => p['contractor_id']), ['restore-a']);
      expect(invitees.single['lead_type'], 'fire');
    });
  });

  testWidgets('the quote form asks the four fire questions', (tester) async {
    await pump(tester, RequestQuoteScreen(report: totowa()));
    expect(find.text(FireRules.quoteAction), findsOneWidget);
    expect(find.text(FireRules.insuranceLine), findsOneWidget);
    for (final k in ['date', 'claim', 'adjuster', 'occupied']) {
      expect(find.byKey(Key('fire-$k')), findsOneWidget);
    }
    await pump(tester, RequestQuoteScreen(report: scan([window])));
    expect(find.text('Request a quote'), findsOneWidget);
    expect(find.byKey(const Key('fire-owner')), findsNothing);
    expect(find.byKey(const Key('fire-call')), findsNothing);
  });

  group('confirmations', () {
    setUpAll(initTestBlobStore);

    test('nothing is sent without both, by either route', () async {
      for (final (owner, call) in [(false, false), (true, false), (false, true)]) {
        for (final router in ['', 'https://leads.example.com']) {
          var calls = 0;
          final service = QuoteSubmitService(
            endpoint: 'https://formspree.io/f/abcdwxyz',
            leadRouterUrl: router,
            client: MockClient((_) async {
              calls++;
              return http.Response('{"ok":true}', 200);
            }),
          );
          await expectLater(
            service.submit(
              lead: QuoteLead.fromReport(
                name: 'Test',
                phone: '5551234567',
                email: 'test@example.com',
                address: '1 Test St, Totowa, NJ',
                preferredContact: 'Anytime',
                homeownerNotes: '',
                report: totowa(),
                fireAnswers: FireLeadAnswers(
                  fireDate: '2026-12-20',
                  claimOpen: 'Yes',
                  adjusterAssigned: 'No',
                  occupied: 'No',
                  ownerConfirmed: owner,
                  callConfirmed: call,
                ),
              ),
              contractors: const [],
            ),
            throwsA(isA<QuoteSubmitException>()),
          );
          expect(calls, 0);
        }
      }
    });

    // On a phone-height screen, so most of the form is scrolled away when
    // Send is tapped.
    testWidgets('the form holds the lead until everything is filled in', (
      tester,
    ) async {
      final sent = <Map<String, dynamic>>[];
      await tester.pumpWidget(
        MaterialApp(
          home: RequestQuoteScreen(
            report: totowa(),
            submitService: QuoteSubmitService(
              leadRouterUrl: 'https://leads.example.com',
              client: MockClient((req) async {
                sent.add(jsonDecode(req.body) as Map<String, dynamic>);
                return http.Response('{"ok":true}', 200);
              }),
            ),
          ),
        ),
      );
      tester.view.physicalSize = const Size(800, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pump(const Duration(seconds: 1));

      Future<void> tap(Finder f) async {
        await tester.ensureVisible(f);
        await tester.pump();
        await tester.tap(f);
        for (var i = 0; i < 20; i++) {
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      Future<void> send() => tap(find.text('Send quote request'));

      final fields = find.byWidgetPredicate(
        (w) => w is TextFormField && w.key == null,
      );
      for (final (i, text) in [
        'Test Owner',
        '5551234567',
        'test@example.com',
        '1 Test St, Totowa, NJ 07512',
      ].indexed) {
        await tester.ensureVisible(fields.at(i));
        await tester.enterText(fields.at(i), text);
      }
      // Let the form finish scrolling to the typed field before tapping.
      await tester.pump(const Duration(seconds: 1));
      for (final k in ['fire-owner', 'fire-call']) {
        await tap(find.byKey(Key(k)));
        expect(
          tester.widget<CheckboxListTile>(find.byKey(Key(k))).value,
          isTrue,
        );
      }
      // Confirmed, but the fire questions are still blank and off screen.
      await send();
      expect(sent, isEmpty);
      expect(find.text('Choose the date of the fire'), findsOneWidget);

      await tap(find.byKey(const Key('fire-date')));
      await tap(find.text('OK'));
      for (final k in ['claim', 'adjuster', 'occupied']) {
        await tap(find.byKey(Key('fire-$k')));
        await tap(find.text('No').last);
      }
      // One box unticked again: still held.
      await tap(find.byKey(const Key('fire-call')));
      await send();
      expect(sent, isEmpty);
      expect(find.text('Tick this box to send your request'), findsOneWidget);

      await tap(find.byKey(const Key('fire-call')));
      await send();
      expect(sent, hasLength(1));
      expect(sent.single['owner_confirmed'], true);
      expect(sent.single['call_confirmed'], true);
    });
  });

  group('other findings stay in fire mode', () {
    // What the Totowa photo gave before the fire rules.
    AnalysisReport three() => scan([
      window,
      finding(
        'Cracked / Damaged Siding',
        'Side wall below the upper floor',
        'Siding is cracked and hanging off the wall.',
        confidence: 92,
      ),
      finding(
        'Fire / Smoke Damage',
        'Roof and upper floor',
        'The roof is burned through and the upper floor is open to the sky.',
      ),
    ]);

    test('ranked after fire, waiting on the safety check', () {
      final r = AnalysisReport.fromJson(three().toJson());
      expect(r.issuesByPriority.map((i) => i.title), [
        'Fire / Smoke Damage',
        'Broken / Damaged Window Glass',
        'Cracked / Damaged Siding',
      ]);
      expect(r.issuesByPriority.map((i) => i.companionNextStep).skip(1), [
        'Board up the window once a pro says the house is safe to approach.',
        'Have loose siding removed once a pro says the house is safe to '
            'approach.',
      ]);
    });

    testWidgets('tapping a finding or a house area hides nothing', (
      tester,
    ) async {
      final cards = [
        for (final i in three().issuesByPriority)
          find.text(i.companionNextStep),
      ];
      void expectAll() {
        for (final c in cards) {
          expect(c, findsOneWidget);
        }
        expect(find.text('What matters'), findsOneWidget);
      }

      await pumpReport(tester, three());
      expectAll();

      await tester.tap(find.widgetWithText(InkWell, 'Roof').first);
      await tester.pump(const Duration(seconds: 1));
      expectAll();
      await tester.tap(find.widgetWithText(InkWell, 'Roof').first);
      await tester.pump(const Duration(seconds: 1));

      // The fire card opens its evidence sheet; close it again.
      await tester.tap(cards.first);
      await tester.pump(const Duration(seconds: 1));
      tester.state<NavigatorState>(find.byType(Navigator).first).pop();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expectAll();
    });

    test('the Full story says "major fire damage" once', () {
      final story = three().conditionStory.toLowerCase();
      expect('major fire'.allMatches(story), hasLength(1));
      expect(story, contains('have a fire restoration contractor'));
    });
  });

  group('when the AI review did not run', () {
    AnalysisReport from(String source) => AnalysisReport(
      overallScore: 90,
      conditionLabel: 'Good',
      issues: const [],
      estimatedRepairRange: 'TBD',
      analysisSource: source,
      photoCount: 1,
    );

    testWidgets('the report says fire was not checked, above the score', (
      tester,
    ) async {
      final notice = find.byKey(const Key('fire-not-checked'));
      for (final source in [
        'Local multi-feature analysis',
        'Local multi-feature · Vision unavailable (offline fallback)',
        'Google Cloud Vision + local features',
      ]) {
        await pumpReport(tester, from(source));
        expect(notice, findsOneWidget);
        expect(
          tester.getTopLeft(notice).dy,
          lessThan(tester.getTopLeft(find.byKey(const Key('report-verdict'))).dy),
        );
        await tester.pumpWidget(const SizedBox());
      }
      expect(FireRules.notCheckedBody, contains('Scan again'));
      for (final r in [
        scan([window]),
        totowa(),
        lowConfidence(),
        from('Demo mode · sample home (AI exterior screening)'),
      ]) {
        await pumpReport(tester, r);
        expect(notice, findsNothing);
        await tester.pumpWidget(const SizedBox());
      }
    });

    test('its PDF builds', () async {
      final bytes = await ReportPdfService().buildPdfBytes(
        from('Local multi-feature analysis'),
      );
      expect(bytes, isNotEmpty);
    });
  });
}
