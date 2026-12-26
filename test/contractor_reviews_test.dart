// Homeowners see who got their request, and can rate them after the job.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/models/lead_contractor.dart';
import 'package:pillar_ai/models/lead_models.dart';
import 'package:pillar_ai/screens/my_requests_screen.dart';
import 'package:pillar_ai/screens/quote_confirmation_screen.dart';
import 'package:pillar_ai/services/lead_store.dart';
import 'package:pillar_ai/services/quote_submit_service.dart';
import 'package:pillar_ai/widgets/contractor_review_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'test_blob_store.dart';

const _report = AnalysisReport(
  overallScore: 62,
  conditionLabel: 'Mixed',
  estimatedRepairRange: r'$500 – $1,500',
  analysisSource: 'test',
  photoCount: 1,
  issues: [],
);

// What the lead server answers for a contractor with everything on file.
const _contractorJson = {
  'id': 'c-roof',
  'name': 'Peach Roofing',
  'review_count': 4,
  'rating': 4.3,
  'registration': '13VH00000000',
  'registration_checked_on': '2026-12-01',
  'insurance_valid_until': '2027-06-30',
  'google': {'rating': 4.7, 'review_count': 123},
};

QuoteLead _lead({
  String id = 'lead_1',
  List<LeadContractor> contractors = const [],
  String token = '',
}) => QuoteLead(
  id: id,
  name: 'Ada Lovelace',
  phone: '404 555 0100',
  email: 'ada@example.com',
  address: '123 Peachtree St, Atlanta, GA 30301',
  preferredContact: 'Anytime',
  homeownerNotes: '',
  contractorNotes: '',
  status: LeadStatus.newLead,
  createdAt: DateTime(2026, 12, 1),
  reportSnapshot: _report,
  contractors: contractors,
  reviewToken: token,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initTestBlobStore);
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('the quote result says who got it, and Google is never saved', () async {
    final service = QuoteSubmitService(
      leadRouterUrl: 'https://leads.example.workers.dev',
      client: MockClient(
        (_) async => http.Response(
          jsonEncode({
            'ok': true,
            'contractors_notified': 1,
            'contractors': [_contractorJson],
            'review_token': 'token-1',
          }),
          200,
        ),
      ),
    );
    final result = await service.submit(lead: _lead(), report: _report);
    expect(result.reviewToken, 'token-1');
    expect(result.contractors.single.googleRating, 4.7);

    final saved = jsonEncode(result.contractors.single.toJson());
    expect(saved, isNot(contains('4.7')));
    expect(saved, isNot(contains('google')));
    final back = LeadContractor.listFrom([jsonDecode(saved)]).single;
    expect(back.rating, 4.3);
    expect(back.registration, '13VH00000000');
  });

  test('an older lead server without contractors still works', () {
    expect(LeadContractor.listFrom(null), isEmpty);
    expect(_lead().canReview, isFalse);
  });

  test('the reminder waits a week and stops once rated', () {
    final c = LeadContractor.listFrom([_contractorJson]);
    final lead = _lead(contractors: c, token: 't');
    expect(lead.reviewDue(DateTime(2026, 12, 7)), isFalse);
    expect(lead.reviewDue(DateTime(2026, 12, 9)), isTrue);
    final rated = lead.copyWith(contractors: [c.single.reviewed(5, '')]);
    expect(rated.reviewDue(DateTime(2027)), isFalse);
  });

  testWidgets('the confirmation shows ratings and checks', (tester) async {
    tester.view.physicalSize = const Size(900, 3200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: QuoteConfirmationScreen(
          sentToContractor: true,
          lead: _lead(
            token: 't',
            contractors: LeadContractor.listFrom([
              _contractorJson,
              {'id': 'new', 'name': 'New Co', 'review_count': 0},
            ]),
          ),
        ),
      ),
    );
    expect(find.text('Peach Roofing'), findsOneWidget);
    expect(
      find.text('4.3 from First Sign homeowners (4 reviews)'),
      findsOneWidget,
    );
    expect(find.text('4.7 on Google Maps (123 reviews)'), findsOneWidget);
    expect(find.textContaining('13VH00000000'), findsOneWidget);
    // Nothing on file is said plainly, not hidden.
    expect(find.text('No First Sign reviews yet'), findsOneWidget);
    expect(find.textContaining('Insurance not on file'), findsOneWidget);
  });

  testWidgets('a homeowner rates the contractor after the job', (tester) async {
    tester.view.physicalSize = const Size(900, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final contractors = LeadContractor.listFrom([_contractorJson]);
    await tester.runAsync(
      () => LeadStore.instance.add(
        _lead(id: 'lead_rate', contractors: contractors, token: 'token-1'),
      ),
    );

    var fail = true;
    Map<String, dynamic>? sent;
    final service = QuoteSubmitService(
      leadRouterUrl: 'https://leads.example.workers.dev/',
      client: MockClient((request) async {
        expect(request.url.path, '/reviews');
        if (fail) return http.Response('{"ok":false,"error":"Not now."}', 500);
        sent = jsonDecode(request.body) as Map<String, dynamic>;
        return http.Response('{"ok":true}', 200);
      }),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ContractorReviewSheet(
            lead: LeadStore.instance.byId('lead_rate')!,
            contractor: contractors.single,
            service: service,
          ),
        ),
      ),
    );

    FilledButton button() => tester.widget(find.byType(FilledButton));
    await tester.tap(find.byKey(const ValueKey('star-4')));
    await tester.pump();
    expect(button().onPressed, isNull, reason: 'the work must be done first');
    await tester.tap(find.text('They did work at my property'));
    await tester.enterText(find.byType(TextField), 'On time');
    await tester.pump();

    await tester.tap(find.text('Send review'));
    await tester.pumpAndSettle();
    expect(find.text('Not now.'), findsOneWidget);
    expect(LeadStore.instance.byId('lead_rate')!.canReview, isTrue);

    fail = false;
    await tester.tap(find.text('Send review'));
    await tester.pumpAndSettle();
    expect(sent, {
      'review_token': 'token-1',
      'contractor_id': 'c-roof',
      'stars': 4,
      'comment': 'On time',
      'job_done': true,
    });

    await tester.pumpWidget(MaterialApp(key: UniqueKey(), home: const MyRequestsScreen()));
    await tester.pump();
    expect(find.text('You rated them 4 of 5'), findsOneWidget);
    expect(find.text('Change my review'), findsOneWidget);
  });
}
