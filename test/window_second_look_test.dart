import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:image_picker/image_picker.dart';
import 'package:pillar_ai/models/capture_models.dart';
import 'package:pillar_ai/services/ai_photo_review_service.dart';

// A fire on the front and a broken window on another photo: in testing,
// Gemini sometimes listed only the fire. These cover the second look.

final _jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3, 4]);

CapturePhoto _photo(String label, int index) => CapturePhoto(
  file: XFile.fromData(_jpeg, name: 'p$index.jpg', mimeType: 'image/jpeg'),
  label: label,
  index: index,
);

final _photos = [_photo('Front of home', 0), _photo('Roof & eaves', 1)];

Map<String, Object?> _finding(String title, String severity, int photo) => {
  'title': title,
  'severity': severity,
  'photo_number': photo,
  'location': photo == 1 ? 'upper floor' : 'stairwell window',
  'what_i_see': title == 'Fire / Smoke Damage'
      ? 'charred siding and a roof burned open, fire damage'
      : 'the window glass is missing from the frame',
  'confidence': 95,
  'needs_closer_photo': false,
  'cost_low': title == 'Fire / Smoke Damage' ? 0 : 300,
  'cost_high': title == 'Fire / Smoke Damage' ? 0 : 1200,
};

const _fire = 'Fire / Smoke Damage';
const _window = 'Broken / Damaged Window Glass';

http.Response _answer(List<Map<String, Object?>> findings, List<String> notes) =>
    http.Response.bytes(
      utf8.encode(
        jsonEncode({
          'candidates': [
            {
              'finishReason': 'STOP',
              'content': {
                'role': 'model',
                'parts': [
                  {
                    'text': jsonEncode({
                      'shows_home_exterior': true,
                      'photo_notes': notes,
                      'findings': findings,
                    }),
                    'thoughtSignature': 'sig-1',
                  },
                ],
              },
            },
          ],
          'modelVersion': 'gemini-3.6-flash',
        }),
      ),
      200,
      headers: {'content-type': 'application/json'},
    );

AiPhotoReviewService _service(MockClient client) => AiPhotoReviewService(
  apiKey: '',
  geminiApiKey: '',
  provider: 'gemini',
  proxyUrl: 'https://example.test/review',
  client: client,
  prepareImage: (b) async => b,
  busyRetryDelays: const [],
);

void main() {
  test('a second look adds the window Gemini left out the first time', () async {
    final bodies = <String>[];
    final client = MockClient((req) async {
      bodies.add(req.body);
      return bodies.length == 1
          ? _answer([_finding(_fire, 'High', 1)], ['fire', 'no damage seen'])
          : _answer(
              [_finding(_fire, 'High', 1), _finding(_window, 'High', 2)],
              ['fire', 'missing window glass'],
            );
    });
    final report = await _service(client).review([_jpeg, _jpeg], _photos);

    expect(bodies, hasLength(2));
    expect(report.issues.map((i) => i.title), containsAll([_fire, _window]));
    expect(report.photoNotes, ['fire', 'missing window glass']);

    // The second request repeats the photos, then Gemini's own first
    // answer, then the request to look again.
    final again = jsonDecode(bodies[1]) as Map<String, dynamic>;
    final contents = again['contents'] as List;
    expect(contents, hasLength(3));
    expect(contents[1]['role'], 'model');
    expect(contents[1]['parts'][0]['thoughtSignature'], 'sig-1');
    expect(
      contents[2]['parts'][0]['text'],
      AiPhotoReviewService.secondLookInstruction,
    );

    // It still passes the review server's start and end checks.
    expect(bodies[1].indexOf('"system_instruction"'), lessThan(200));
    expect(
      bodies[1].lastIndexOf('"generationConfig"'),
      greaterThan(
        bodies[1].lastIndexOf(AiPhotoReviewService.secondLookInstruction),
      ),
    );
    final tailStart = bodies[1].length > 65536 ? bodies[1].length - 65536 : 0;
    expect(bodies[1].substring(tailStart), contains('"shows_home_exterior"'));
  });

  test('a finding from the first look stays if the second drops it', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return calls == 1
          ? _answer(
              [_finding(_fire, 'High', 1), _finding(_window, 'High', 2)],
              ['fire', 'missing window glass'],
            )
          : _answer([_finding(_fire, 'High', 1)], ['fire', 'no damage seen']);
    });
    final report = await _service(client).review([_jpeg, _jpeg], _photos);
    expect(calls, 2);
    expect(report.issues.map((i) => i.title), containsAll([_fire, _window]));
    expect(report.issues, hasLength(2));
  });

  test('a failed second look keeps the first answer', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return calls == 1
          ? _answer([_finding(_fire, 'High', 1)], ['fire', 'no damage seen'])
          : http.Response('{"error":{"code":503,"message":"overloaded"}}', 503);
    });
    final report = await _service(client).review([_jpeg, _jpeg], _photos);
    expect(calls, 2);
    expect(report.issues.single.title, _fire);
  });

  test('no second look when nothing serious was found', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return _answer([], ['no damage seen', 'no damage seen']);
    });
    final report = await _service(client).review([_jpeg, _jpeg], _photos);
    expect(calls, 1);
    expect(report.issues, isEmpty);
  });

  test('no second look on a one-photo scan without fire', () async {
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return _answer([_finding(_window, 'High', 1)], ['broken window']);
    });
    await _service(client).review([_jpeg], [_photos.first]);
    expect(calls, 1);
  });

  // The Dec 24 Totowa scan is one photo of a burned house.
  test('one photo with fire gets a second look for other damage', () async {
    const siding = 'Cracked / Damaged Siding';
    var calls = 0;
    final client = MockClient((_) async {
      calls++;
      return calls == 1
          ? _answer(
              [_finding(_fire, 'High', 1), _finding(_window, 'High', 1)],
              ['fire'],
            )
          : _answer(
              [_finding(_fire, 'High', 1), _finding(siding, 'High', 1)],
              ['fire, hanging siding'],
            );
    });
    final report = await _service(client).review([_jpeg], [_photos.first]);
    expect(calls, 2);
    expect(report.isFireMode, isTrue);
    expect(report.issues.map((i) => i.title), [_fire, _window, siding]);
  });

  test('the prompt asks for windows to be checked in every photo', () {
    final prompt = AiPhotoReviewService.systemPrompt;
    expect(prompt, contains('every window and door'));
    expect(prompt, contains('even when another photo shows a bigger problem'));
  });
}
