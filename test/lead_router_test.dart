// The app's side of the First Sign lead server (server/lead-router-worker.js):
// with LEAD_ROUTER_URL set, a quote request goes to the server, which picks
// the contractor from the shared list. Without it, nothing changes.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pillar_ai/config/app_config.dart';
import 'package:pillar_ai/legal/privacy_copy.dart';
import 'package:pillar_ai/models/analysis_models.dart';
import 'package:pillar_ai/models/lead_models.dart';
import 'package:pillar_ai/screens/quote_confirmation_screen.dart';
import 'package:pillar_ai/screens/request_quote_screen.dart';
import 'package:pillar_ai/services/local_blob_store.dart';
import 'package:pillar_ai/services/quote_submit_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _report = AnalysisReport(
  overallScore: 62,
  conditionLabel: 'Mixed',
  estimatedRepairRange: r'$500 – $1,500',
  analysisSource: 'test',
  photoCount: 6,
  issues: [
    AnalysisIssue(
      title: 'Missing / Damaged Shingles',
      location: 'Front slope',
      severity: 'High',
      cost: r'$500 – $1,500',
      confidence: 90,
      insight: 'Replace damaged tabs.',
    ),
    AnalysisIssue(
      title: 'Possible Gutter Overflow',
      location: 'Eaves',
      severity: 'Medium',
      cost: r'$100',
      confidence: 88,
      insight: 'Clean gutters.',
    ),
  ],
);

QuoteLead _lead() => QuoteLead(
  id: 'lead_123',
  name: 'Ada Lovelace',
  phone: '404 555 0100',
  email: 'ada@example.com',
  address: '123 Peachtree St, Atlanta, GA 30301',
  preferredContact: 'Anytime',
  homeownerNotes: 'Gate code at the side',
  contractorNotes: '',
  status: LeadStatus.newLead,
  createdAt: DateTime.utc(2026, 12, 23),
  reportSnapshot: _report,
);

const _router = 'https://first-sign-leads.example.workers.dev';

void main() {
  group('LEAD_ROUTER_URL', () {
    test('base address and /leads address both point at /leads', () {
      expect(
        AppConfig.normalizeLeadRouterEndpoint(_router),
        '$_router/leads',
      );
      expect(
        AppConfig.normalizeLeadRouterEndpoint('$_router/'),
        '$_router/leads',
      );
      expect(
        AppConfig.normalizeLeadRouterEndpoint('$_router/leads/?x=1#y'),
        '$_router/leads',
      );
      expect(
        AppConfig.normalizeLeadRouterEndpoint('http://localhost:8787'),
        'http://localhost:8787/leads',
      );
    });

    test('blank, placeholder and plain http addresses are not used', () {
      expect(AppConfig.normalizeLeadRouterEndpoint(''), isEmpty);
      expect(
        AppConfig.normalizeLeadRouterEndpoint(
          'https://<your-worker>.workers.dev',
        ),
        isEmpty,
      );
      expect(
        AppConfig.normalizeLeadRouterEndpoint(
          'https://YOUR_WORKER.workers.dev',
        ),
        isEmpty,
      );
      expect(
        AppConfig.normalizeLeadRouterEndpoint('http://leads.example.com'),
        isEmpty,
      );
      expect(AppConfig.normalizeLeadRouterEndpoint('not a url'), isEmpty);
    });

    test('not set in this build, so the Formspree path is unchanged', () {
      expect(AppConfig.leadRouterConfigured, isFalse);
      final service = QuoteSubmitService(endpoint: 'https://formspree.io/f/x1');
      expect(service.usesLeadRouter, isFalse);
      expect(service.isConfigured, isTrue);
      expect(QuoteSubmitService(leadRouterUrl: '').isConfigured, isFalse);
    });
  });

  group('QuoteSubmitService with the lead server', () {
    test('sends one request to the server and none to Formspree', () async {
      final requests = <http.Request>[];
      final service = QuoteSubmitService(
        leadRouterUrl: _router,
        endpoint: 'https://formspree.io/f/shouldnotbeused',
        client: MockClient((request) async {
          requests.add(request);
          return http.Response(
            jsonEncode({
              'ok': true,
              'lead_id': 'lead_123',
              'contractors_matched': 2,
              'contractors_notified': 1,
              'owner_notified': true,
              'homeowner_confirmed': true,
            }),
            200,
          );
        }),
      );
      expect(service.usesLeadRouter, isTrue);
      expect(service.isConfigured, isTrue);

      final result = await service.submit(lead: _lead(), report: _report);

      expect(requests, hasLength(1));
      expect(requests.single.url.toString(), '$_router/leads');
      final body = jsonDecode(requests.single.body) as Map<String, dynamic>;
      expect(body['lead_id'], 'lead_123');
      expect(body['name'], 'Ada Lovelace');
      expect(body['phone'], '404 555 0100');
      expect(body['email'], 'ada@example.com');
      expect(body['property_address'], '123 Peachtree St, Atlanta, GA 30301');
      expect(body['homeowner_notes'], 'Gate code at the side');
      expect(body['report_score'], 62);
      expect(body['trades'], ['gutters', 'roofing']);
      expect(body['top_findings'], contains('Shingles'));
      expect(body['_gotcha'], '');

      expect(result.ok, isTrue);
      expect(result.contractorsMatched, 2);
      expect(result.contractorsNotified, 1);
      expect(result.homeownerConfirmOk, isTrue);
    });

    test('a server error is shown so the homeowner can try again', () async {
      final service = QuoteSubmitService(
        leadRouterUrl: _router,
        client: MockClient(
          (_) async => http.Response(
            '{"ok":false,"error":"We couldn\'t send your request. Please try again."}',
            502,
          ),
        ),
      );
      await expectLater(
        service.submit(lead: _lead(), report: _report),
        throwsA(
          isA<QuoteSubmitException>()
              .having((e) => e.statusCode, 'statusCode', 502)
              .having((e) => e.message, 'message', contains('try again')),
        ),
      );
    });

    test('a 2xx answer that is not JSON still counts as sent', () async {
      final service = QuoteSubmitService(
        leadRouterUrl: _router,
        client: MockClient((_) async => http.Response('ok', 200)),
      );
      final result = await service.submit(lead: _lead(), report: _report);
      expect(result.ok, isTrue);
      expect(result.contractorsNotified, 0);
    });
  });

  group('Quote screen with the lead server', () {
    TestWidgetsFlutterBinding.ensureInitialized();

    setUpAll(() async {
      await LocalBlobStore.instance.init();
    });

    setUp(() {
      SharedPreferences.setMockInitialValues({});
    });

    testWidgets('says a local contractor gets it, then confirms who did', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(900, 3200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);

      final service = QuoteSubmitService(
        leadRouterUrl: _router,
        client: MockClient(
          (_) async => http.Response(
            '{"ok":true,"contractors_matched":1,"contractors_notified":1}',
            200,
          ),
        ),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: RequestQuoteScreen(report: _report, submitService: service),
        ),
      );
      await tester.pump();

      expect(find.textContaining('local contractor who covers'), findsOneWidget);
      expect(find.text(PrivacyCopy.quoteFootnoteLeadRouter), findsOneWidget);
      expect(find.textContaining('Email is on'), findsNothing);

      final fields = find.byType(TextFormField);
      await tester.enterText(fields.at(0), 'Ada Lovelace');
      await tester.enterText(fields.at(1), '404 555 0100');
      await tester.enterText(fields.at(2), 'ada@example.com');
      await tester.enterText(
        fields.at(3),
        '123 Peachtree St, Atlanta, GA 30301',
      );
      await tester.pump();

      await tester.tap(find.text('Send quote request'));
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      await tester.pump(const Duration(milliseconds: 500));

      expect(find.byType(QuoteConfirmationScreen), findsOneWidget);
      expect(find.text('Request sent'), findsOneWidget);
      expect(
        find.textContaining(PrivacyCopy.quoteSentBodyLeadRouter),
        findsOneWidget,
      );
    });
  });
}
