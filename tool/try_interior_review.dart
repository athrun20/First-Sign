// Tries the indoor scan prompt on real photos, before it is part of the app.
//
// Usage (from the project root, after `flutter pub get`):
//
//   dart run tool/try_interior_review.dart <folder> [--provider gemini|claude]
//       [--model <name>] [--env formspree.env.json]
//
// <folder> is either one scan (a folder of photos) or a test set (a folder of
// scan folders). A scan folder may hold a manifest.json with the photos'
// labels and the findings you expect; the tool then says which it matched,
// missed or added. See docs/INTERIOR_REVIEW_TRY.md.
//
// Keys come from the GEMINI_API_KEY / ANTHROPIC_API_KEY environment
// variables, or from the same formspree.env.json file the app uses.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:pillar_ai/services/interior_review_prompt.dart';

// Same limits and defaults as lib/services/ai_photo_review_service.dart,
// copied because that file needs Flutter and this tool runs on plain Dart.
const _maxPhotos = 8;
const _maxImageSide = 1568;
const _geminiModels = ['gemini-3.6-flash', 'gemini-3.8-flash', 'gemini-3.5-flash'];
const _claudeModel = 'claude-opus-5-5';
const _claudeApiVersion = '2026-10-21';
const _geminiApiBase =
    'https://generativelanguage.googleapis.com/v1beta/models';
const _photoExtensions = {'.jpg', '.jpeg', '.png', '.webp'};

/// Waits before each extra try when the service is busy or over its
/// per-minute limit. Five tries in all, a little under two minutes.
const _retryDelays = [
  Duration(seconds: 5),
  Duration(seconds: 15),
  Duration(seconds: 30),
  Duration(seconds: 60),
];
const _requestTimeout = Duration(seconds: 120);

Future<void> main(List<String> args) async {
  final options = _parseArgs(args);
  if (options == null) {
    stderr.writeln(
      'Usage: dart run tool/try_interior_review.dart <folder> '
      '[--provider gemini|claude] [--model <name>] [--env formspree.env.json]',
    );
    exitCode = 64;
    return;
  }

  final root = Directory(options.folder);
  if (!root.existsSync()) {
    stderr.writeln('Folder not found: ${options.folder}');
    exitCode = 66;
    return;
  }

  final keys = _loadKeys(options.envFile);
  var provider = options.provider ?? '';
  if (provider.isEmpty) {
    if (keys.gemini.isNotEmpty) {
      provider = 'gemini';
    } else if (keys.claude.isNotEmpty) {
      provider = 'claude';
    }
  }
  final key = provider == 'claude' ? keys.claude : keys.gemini;
  if (provider.isEmpty || key.isEmpty) {
    stderr.writeln(
      'No API key found. Set GEMINI_API_KEY or ANTHROPIC_API_KEY, or put one '
      'in ${options.envFile}.',
    );
    exitCode = 78;
    return;
  }

  final scans = _findScans(root);
  if (scans.isEmpty) {
    stderr.writeln('No photos found in ${options.folder}.');
    exitCode = 66;
    return;
  }

  stdout.writeln('Reviewing ${scans.length} scan(s) with $provider.\n');
  final client = http.Client();
  var matched = 0, missed = 0, extra = 0, failed = 0, withExpected = 0;
  try {
    for (final scan in scans) {
      stdout.writeln('== ${scan.name} (${scan.photos.length} photo(s)) ==');
      final Map<String, dynamic> answer;
      try {
        answer = await _review(client, scan, provider, key, options.model);
      } catch (e) {
        failed++;
        stdout.writeln('  Review failed: $e\n');
        continue;
      }
      final found = _printAnswer(answer);
      final expected = scan.expected;
      if (expected != null) {
        withExpected++;
        final hit = found.intersection(expected);
        final miss = expected.difference(found);
        final add = found.difference(expected);
        matched += hit.length;
        missed += miss.length;
        extra += add.length;
        stdout.writeln('  Matched: ${hit.isEmpty ? '(none)' : hit.join('; ')}');
        stdout.writeln('  Missed:  ${miss.isEmpty ? '(none)' : miss.join('; ')}');
        stdout.writeln('  Extra:   ${add.isEmpty ? '(none)' : add.join('; ')}');
      }
      stdout.writeln('');
    }
  } finally {
    client.close();
  }

  stdout.writeln('Done. ${scans.length - failed} reviewed, $failed failed.');
  if (withExpected > 0) {
    stdout.writeln(
      'Against expected findings in $withExpected scan(s): '
      '$matched matched, $missed missed, $extra extra.',
    );
  }
}

class _Options {
  _Options(this.folder, this.provider, this.model, this.envFile);
  final String folder;
  final String? provider;
  final String? model;
  final String envFile;
}

_Options? _parseArgs(List<String> args) {
  String? folder, provider, model;
  var envFile = 'formspree.env.json';
  var i = 0;
  String next() => i < args.length ? args[i++] : '';
  while (i < args.length) {
    final a = args[i++];
    switch (a) {
      case '--provider':
        provider = next().toLowerCase();
        if (provider != 'gemini' && provider != 'claude') return null;
      case '--model':
        model = next();
      case '--env':
        envFile = next();
      case '-h' || '--help':
        return null;
      default:
        if (a.startsWith('-') || folder != null) return null;
        folder = a;
    }
  }
  if (folder == null) return null;
  return _Options(folder, provider, model, envFile);
}

({String gemini, String claude}) _loadKeys(String envFile) {
  var gemini = Platform.environment['GEMINI_API_KEY'] ?? '';
  var claude = Platform.environment['ANTHROPIC_API_KEY'] ?? '';
  final file = File(envFile);
  if (file.existsSync()) {
    try {
      final env = jsonDecode(file.readAsStringSync());
      if (env is Map) {
        if (gemini.isEmpty && env['GEMINI_API_KEY'] is String) {
          gemini = env['GEMINI_API_KEY'] as String;
        }
        if (claude.isEmpty && env['ANTHROPIC_API_KEY'] is String) {
          claude = env['ANTHROPIC_API_KEY'] as String;
        }
      }
    } catch (_) {
      stderr.writeln('Could not read $envFile; using environment variables.');
    }
  }
  return (gemini: gemini.trim(), claude: claude.trim());
}

class _Scan {
  _Scan(this.name, this.photos, this.expected);
  final String name;
  final List<({File file, String label})> photos;
  final Set<String>? expected;
}

/// One scan when [root] holds photos itself, otherwise one per subfolder.
List<_Scan> _findScans(Directory root) {
  final own = _scanIn(root);
  if (own != null) return [own];
  final dirs =
      root.listSync().whereType<Directory>().toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  return dirs.map(_scanIn).nonNulls.toList();
}

_Scan? _scanIn(Directory dir) {
  final name = dir.uri.pathSegments.where((s) => s.isNotEmpty).last;
  final manifest = File('${dir.path}${Platform.pathSeparator}manifest.json');
  Map? m;
  if (manifest.existsSync()) {
    try {
      final decoded = jsonDecode(manifest.readAsStringSync());
      if (decoded is Map) m = decoded;
    } catch (_) {
      stderr.writeln('Skipping unreadable ${manifest.path}');
    }
  }

  final photos = <({File file, String label})>[];
  final listed = m?['photos'];
  if (listed is List) {
    for (final p in listed.whereType<Map>()) {
      final f = File('${dir.path}${Platform.pathSeparator}${p['file']}');
      if (!f.existsSync()) continue;
      final label = p['label'];
      photos.add((file: f, label: label is String ? label : ''));
    }
  } else {
    final files =
        dir
            .listSync()
            .whereType<File>()
            .where((f) => _photoExtensions.contains(_ext(f.path)))
            .toList()
          ..sort((a, b) => a.path.compareTo(b.path));
    for (final f in files) {
      photos.add((file: f, label: ''));
    }
  }
  if (photos.isEmpty) return null;

  Set<String>? expected;
  final exp = m?['expected'];
  if (exp is List) {
    expected = {for (final t in exp) if (t is String) t};
    for (final t in expected) {
      if (!InteriorReview.findingCatalog.containsKey(t)) {
        stderr.writeln('$name: "$t" in expected is not an interior title.');
      }
    }
  }
  return _Scan(name, photos.take(_maxPhotos).toList(), expected);
}

String _ext(String path) {
  final dot = path.lastIndexOf('.');
  return dot < 0 ? '' : path.substring(dot).toLowerCase();
}

/// The photo shrunk to the size the models read, as JPEG.
List<int> _prepare(File file) {
  final bytes = file.readAsBytesSync();
  final decoded = img.decodeImage(bytes);
  if (decoded == null) {
    throw FormatException('Could not read ${file.path} as a photo');
  }
  final oriented = img.bakeOrientation(decoded);
  final long = oriented.width > oriented.height
      ? oriented.width
      : oriented.height;
  final sized = long <= _maxImageSide
      ? oriented
      : oriented.width >= oriented.height
      ? img.copyResize(oriented, width: _maxImageSide)
      : img.copyResize(oriented, height: _maxImageSide);
  return img.encodeJpg(sized, quality: 85);
}

Future<Map<String, dynamic>> _review(
  http.Client client,
  _Scan scan,
  String provider,
  String key,
  String? model,
) async {
  final images = <({String caption, String data})>[];
  for (var i = 0; i < scan.photos.length; i++) {
    final p = scan.photos[i];
    stdout.writeln('  Preparing photo ${i + 1} of ${scan.photos.length}...');
    final label = p.label.trim();
    images.add((
      caption: 'Photo ${i + 1}${label.isEmpty ? '' : ' (labeled "$label")'}:',
      data: base64Encode(_prepare(p.file)),
    ));
  }
  final count = images.length;
  final text = provider == 'claude'
      ? await _askClaude(client, images, count, key, model ?? _claudeModel)
      : await _askGemini(client, images, count, key, model);
  final cleaned = _stripFence(text);
  final decoded = jsonDecode(cleaned);
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('The answer was not a JSON object');
  }
  return decoded;
}

Future<String> _askGemini(
  http.Client client,
  List<({String caption, String data})> images,
  int count,
  String key,
  String? model,
) async {
  Map<String, Object?> body(bool legacy) => {
    'system_instruction': {
      'parts': [
        {'text': InteriorReview.systemPrompt},
      ],
    },
    'contents': [
      {
        'role': 'user',
        'parts': [
          for (final i in images) ...[
            {'text': i.caption},
            {
              'inline_data': {'mime_type': 'image/jpeg', 'data': i.data},
            },
          ],
          {'text': InteriorReview.userInstruction(count)},
        ],
      },
    ],
    'generationConfig': legacy
        ? {
            'maxOutputTokens': 16000,
            'responseMimeType': 'application/json',
            'responseJsonSchema': InteriorReview.responseSchema,
          }
        : {
            'maxOutputTokens': 16000,
            'responseFormat': {
              'text': {
                'mimeType': 'APPLICATION_JSON',
                'schema': InteriorReview.responseSchema,
              },
            },
          },
  };

  final models = model != null ? [model] : _geminiModels;
  http.Response? r;
  for (final m in models) {
    var legacy = false;
    for (var tries = 0; tries < 2; tries++) {
      r = await _postWithRetries(
        client,
        'Gemini ($m)',
        Uri.parse('$_geminiApiBase/$m:generateContent'),
        {'content-type': 'application/json', 'x-goog-api-key': key},
        jsonEncode(body(legacy)),
      );
      final b = r.body.toLowerCase();
      final rejectsFormat =
          r.statusCode == 400 &&
          (b.contains('responseformat') ||
              b.contains('response_format') ||
              (b.contains('unknown name') && b.contains('generation_config')));
      if (!rejectsFormat || legacy) break;
      legacy = true;
    }
    if (r!.statusCode != 404 && !_isBusy(r.statusCode)) break;
    if (m != models.last) {
      stdout.writeln('  $m did not answer; trying ${models[models.indexOf(m) + 1]}.');
    }
  }
  if (r!.statusCode != 200) {
    throw HttpException('Gemini answered ${r.statusCode}: ${_short(r.body)}');
  }
  final message = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
  final candidates = (message['candidates'] as List?) ?? const [];
  if (candidates.isEmpty) {
    throw const FormatException('Gemini sent no answer (photos may have been declined)');
  }
  final first = candidates.first as Map;
  final finish = first['finishReason'];
  if (finish != null && finish != 'STOP') {
    throw FormatException('Gemini stopped early ($finish)');
  }
  final parts = ((first['content'] as Map?)?['parts'] as List?) ?? const [];
  return [
    for (final p in parts.whereType<Map>())
      if (p['thought'] != true && p['text'] is String) p['text'] as String,
  ].join();
}

Future<String> _askClaude(
  http.Client client,
  List<({String caption, String data})> images,
  int count,
  String key,
  String model,
) async {
  final r = await _postWithRetries(
    client,
    'Claude',
    Uri.parse('https://api.anthropic.com/v1/messages'),
    {
      'content-type': 'application/json',
      'x-api-key': key,
      'anthropic-version': _claudeApiVersion,
    },
    jsonEncode({
      'model': model,
      'max_tokens': 16000,
      'system': InteriorReview.systemPrompt,
      'output_config': {
        'effort': 'medium',
        'format': {
          'type': 'json_schema',
          'schema': InteriorReview.responseSchema,
        },
      },
      'messages': [
        {
          'role': 'user',
          'content': [
            for (final i in images) ...[
              {'type': 'text', 'text': i.caption},
              {
                'type': 'image',
                'source': {
                  'type': 'base64',
                  'media_type': 'image/jpeg',
                  'data': i.data,
                },
              },
            ],
            {'type': 'text', 'text': InteriorReview.userInstruction(count)},
          ],
        },
      ],
    }),
  );
  if (r.statusCode != 200) {
    throw HttpException('Claude answered ${r.statusCode}: ${_short(r.body)}');
  }
  final message = jsonDecode(utf8.decode(r.bodyBytes)) as Map;
  if (message['stop_reason'] == 'refusal') {
    throw const FormatException('Claude declined the photos');
  }
  if (message['stop_reason'] == 'max_tokens') {
    throw const FormatException('The answer from Claude was cut off');
  }
  final content = (message['content'] as List?) ?? const [];
  return [
    for (final c in content.whereType<Map>())
      if (c['type'] == 'text' && c['text'] is String) c['text'] as String,
  ].join();
}

/// Status codes that mean the service is busy, failing for now, or over a
/// per-minute limit, so the same request may work a little later.
bool _isBusy(int code) =>
    code == 429 || code == 500 || code == 502 || code == 503 || code == 504;

/// Posts [body], trying again after each of [_retryDelays] while the service
/// is busy or the connection fails. Returns the last answer, busy or not.
Future<http.Response> _postWithRetries(
  http.Client client,
  String service,
  Uri uri,
  Map<String, String> headers,
  String body,
) async {
  final tries = _retryDelays.length + 1;
  for (var attempt = 1; ; attempt++) {
    final last = attempt >= tries;
    stdout.writeln(
      '  Sent to $service. Waiting for its answer, which can take a minute '
      'or two...',
    );
    try {
      final r = await client
          .post(uri, headers: headers, body: body)
          .timeout(_requestTimeout);
      if (!_isBusy(r.statusCode) || last) return r;
      await _waitToRetry(
        service,
        r.statusCode == 429
            ? 'is over its usage limit for now (429)'
            : 'is busy (${r.statusCode})',
        attempt,
        tries,
        _retryAfter(r),
      );
    } on TimeoutException {
      if (last) rethrow;
      await _waitToRetry(service, 'took too long to answer', attempt, tries);
    } on http.ClientException catch (e) {
      if (last) rethrow;
      await _waitToRetry(
        service,
        'could not be reached (${e.message})',
        attempt,
        tries,
      );
    } on SocketException catch (e) {
      if (last) rethrow;
      await _waitToRetry(
        service,
        'could not be reached (${e.message})',
        attempt,
        tries,
      );
    }
  }
}

Future<void> _waitToRetry(
  String service,
  String problem,
  int attempt,
  int tries, [
  Duration? asked,
]) {
  final wait = asked ?? _retryDelays[attempt - 1];
  stdout.writeln(
    '  $service $problem. Trying again in ${wait.inSeconds}s '
    '(try ${attempt + 1} of $tries).',
  );
  return Future<void>.delayed(wait);
}

/// The wait a busy service asks for in its Retry-After header, if it gives
/// one in seconds and it is no more than two minutes.
Duration? _retryAfter(http.Response r) {
  final seconds = int.tryParse(r.headers['retry-after']?.trim() ?? '');
  if (seconds == null || seconds < 1 || seconds > 120) return null;
  return Duration(seconds: seconds);
}

/// Prints the answer and returns the titles it found.
Set<String> _printAnswer(Map<String, dynamic> answer) {
  if (answer['shows_home_interior'] == false) {
    stdout.writeln('  The AI says these photos do not show the inside of a house.');
  }
  final notes = (answer['photo_notes'] as List?) ?? const [];
  for (var i = 0; i < notes.length; i++) {
    stdout.writeln('  Photo ${i + 1}: ${notes[i]}');
  }
  final findings = ((answer['findings'] as List?) ?? const [])
      .whereType<Map>()
      .toList();
  if (findings.isEmpty) stdout.writeln('  No findings.');
  final titles = <String>{};
  for (final f in findings) {
    final title = '${f['title']}';
    titles.add(title);
    final low = f['cost_low'], high = f['cost_high'];
    final cost = low is int && high is int && high > 0
        ? '\$$low to \$$high'
        : 'not priced';
    final closer = f['needs_closer_photo'] == true ? ', closer photo needed' : '';
    final safety = InteriorReview.safetyTitles.contains(title) ? ' [SAFETY]' : '';
    stdout.writeln(
      '  - $title$safety (${f['severity']}, ${f['confidence']}%$closer), '
      'photo ${f['photo_number']}, cause: ${f['likely_cause']}, $cost',
    );
    stdout.writeln('      ${f['location']}: ${f['what_i_see']}');
  }
  return titles;
}

String _stripFence(String text) {
  final t = text.trim();
  final m = RegExp(r'^```(?:json)?\s*([\s\S]*?)\s*```$').firstMatch(t);
  return m == null ? t : m.group(1)!;
}

String _short(String body) {
  final t = body.replaceAll(RegExp(r'\s+'), ' ').trim();
  return t.length > 300 ? '${t.substring(0, 300)}…' : t;
}
