// Tries the indoor scan prompt on real photos, before it is part of the app.
//
// Usage (from the project root, after `flutter pub get`):
//
//   dart run tool/try_interior_review.dart <folder> [--provider gemini|claude]
//       [--model <name>] [--env formspree.env.json] [--pace <seconds>] [--redo]
//
// Each room's answer is saved as interior_review_result.json in its folder,
// and a later run skips rooms that already have one (--redo reviews them
// again). A summary of every room goes to interior_review_results.csv in
// <folder>. When Gemini's free requests for the day run out, the tool stops
// and the next run picks up where it left off.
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
      '[--provider gemini|claude] [--model <name>] [--env formspree.env.json] '
      '[--pace <seconds>] [--redo]',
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
  var matched = 0, missed = 0, extra = 0, withExpected = 0;
  var failed = 0, fromSaved = 0, reviewedNow = 0, notRun = 0;
  var quotaUsedUp = false;
  final rows = <List<String>>[];
  try {
    for (final scan in scans) {
      if (quotaUsedUp) {
        notRun++;
        rows.add(_csvRow(scan, 'not run'));
        continue;
      }
      stdout.writeln('== ${scan.name} (${scan.photos.length} photo(s)) ==');
      final saved = options.redo ? null : _loadSaved(scan);
      final Map<String, dynamic> answer;
      var status = 'saved';
      if (saved != null) {
        answer = saved;
        fromSaved++;
        stdout.writeln(
          '  Already reviewed; showing the saved result '
          '(add --redo to review it again).',
        );
      } else {
        // Free tiers allow only so many requests a minute.
        if (reviewedNow > 0) await Future<void>.delayed(options.pace);
        try {
          final result = await _review(
            client,
            scan,
            provider,
            key,
            options.model,
          );
          answer = result.answer;
          _save(scan, provider, result.model, result.answer);
          reviewedNow++;
          status = 'reviewed';
        } on _QuotaUsedUp catch (e) {
          quotaUsedUp = true;
          notRun++;
          rows.add(_csvRow(scan, 'not run'));
          stdout.writeln('  Not reviewed: ${e.message}\n');
          continue;
        } catch (e) {
          failed++;
          rows.add(_csvRow(scan, 'failed', error: '$e'));
          stdout.writeln('  Review failed: $e\n');
          continue;
        }
      }
      final found = _printAnswer(answer);
      final expected = scan.expected;
      Set<String>? miss, add;
      if (expected != null) {
        withExpected++;
        final hit = found.intersection(expected);
        miss = expected.difference(found);
        add = found.difference(expected);
        matched += hit.length;
        missed += miss.length;
        extra += add.length;
        stdout.writeln('  Matched: ${hit.isEmpty ? '(none)' : hit.join('; ')}');
        stdout.writeln('  Missed:  ${miss.isEmpty ? '(none)' : miss.join('; ')}');
        stdout.writeln('  Extra:   ${add.isEmpty ? '(none)' : add.join('; ')}');
      }
      rows.add(
        _csvRow(scan, status, found: found, missed: miss, extra: add),
      );
      stdout.writeln('');
    }
  } finally {
    client.close();
  }

  final csv = _writeCsv(root, rows);
  stdout.writeln(
    'Done. $reviewedNow reviewed now, $fromSaved from saved results, '
    '$failed failed, $notRun not run.',
  );
  if (withExpected > 0) {
    stdout.writeln(
      'Against expected findings in $withExpected scan(s): '
      '$matched matched, $missed missed, $extra extra.',
    );
  }
  if (csv != null) stdout.writeln('Summary of every room: $csv');
  if (quotaUsedUp) {
    stdout.writeln(
      "\nGemini's free requests for today are used up. They reset at "
      'midnight Pacific time (3 AM Eastern). Run the same command again '
      'after that: rooms already reviewed are skipped.',
    );
  } else if (failed > 0) {
    stdout.writeln(
      '\nRun the same command again to retry the failed rooms; rooms already '
      'reviewed are skipped.',
    );
  }
}

class _Options {
  _Options(
    this.folder,
    this.provider,
    this.model,
    this.envFile,
    this.pace,
    this.redo,
  );
  final String folder;
  final String? provider;
  final String? model;
  final String envFile;

  /// Wait between rooms, to stay under a free tier's requests a minute.
  final Duration pace;

  /// Review rooms again even when they have a saved result.
  final bool redo;
}

_Options? _parseArgs(List<String> args) {
  String? folder, provider, model;
  var envFile = 'formspree.env.json';
  var pace = const Duration(seconds: 15);
  var redo = false;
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
      case '--pace':
        final seconds = int.tryParse(next());
        if (seconds == null || seconds < 0) return null;
        pace = Duration(seconds: seconds);
      case '--redo':
        redo = true;
      case '-h' || '--help':
        return null;
      default:
        if (a.startsWith('-') || folder != null) return null;
        folder = a;
    }
  }
  if (folder == null) return null;
  return _Options(folder, provider, model, envFile, pace, redo);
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
  _Scan(this.dir, this.name, this.photos, this.expected);
  final Directory dir;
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
  return _Scan(dir, name, photos.take(_maxPhotos).toList(), expected);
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

Future<({Map<String, dynamic> answer, String model})> _review(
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
  final reply = provider == 'claude'
      ? (
          text: await _askClaude(
            client,
            images,
            count,
            key,
            model ?? _claudeModel,
          ),
          model: model ?? _claudeModel,
        )
      : await _askGemini(client, images, count, key, model);
  final cleaned = _stripFence(reply.text);
  final decoded = jsonDecode(cleaned);
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('The answer was not a JSON object');
  }
  return (answer: decoded, model: reply.model);
}

Future<({String text, String model})> _askGemini(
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

  final models = [
    for (final m in model != null ? [model] : _geminiModels)
      if (!_usedUpModels.contains(m)) m,
  ];
  http.Response? r;
  var usedModel = '';
  for (final m in models) {
    usedModel = m;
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
    final answered = r!;
    if (_isDailyLimit(answered)) {
      _usedUpModels.add(m);
      stdout.writeln('  $m has used up its free requests for today.');
    } else if (answered.statusCode != 404 && !_isBusy(answered.statusCode)) {
      break;
    }
    if (m != models.last) {
      stdout.writeln('  Trying ${models[models.indexOf(m) + 1]} instead.');
    }
  }
  if (r == null || models.every(_usedUpModels.contains)) {
    throw const _QuotaUsedUp(
      "Gemini's free requests for today are used up for every model.",
    );
  }
  if (r.statusCode != 200) {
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
  final text = [
    for (final p in parts.whereType<Map>())
      if (p['thought'] != true && p['text'] is String) p['text'] as String,
  ].join();
  return (text: text, model: usedModel);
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
      // A daily limit won't lift in two minutes, so don't wait on it.
      if (!_isBusy(r.statusCode) || last || _isDailyLimit(r)) return r;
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

/// Gemini models that answered this run that their free requests for the
/// day are used up, so later rooms skip straight past them.
final _usedUpModels = <String>{};

/// True when a 429 names a per-day quota, which resets at midnight Pacific
/// time, rather than a per-minute one.
bool _isDailyLimit(http.Response r) {
  if (r.statusCode != 429) return false;
  final b = r.body.toLowerCase();
  return b.contains('perday') || b.contains('per day') || b.contains('daily');
}

class _QuotaUsedUp implements Exception {
  const _QuotaUsedUp(this.message);
  final String message;
  @override
  String toString() => message;
}

const _resultFile = 'interior_review_result.json';
const _summaryFile = 'interior_review_results.csv';

File _resultOf(_Scan scan) =>
    File('${scan.dir.path}${Platform.pathSeparator}$_resultFile');

List<String> _photoNames(_Scan scan) => [
  for (final p in scan.photos) p.file.uri.pathSegments.last,
];

/// The saved answer for [scan], or null when there is none or its photos
/// have changed since.
Map<String, dynamic>? _loadSaved(_Scan scan) {
  final file = _resultOf(scan);
  if (!file.existsSync()) return null;
  try {
    final saved = jsonDecode(file.readAsStringSync());
    if (saved is! Map) return null;
    final photos = saved['photos'];
    if (photos is! List || photos.join('\n') != _photoNames(scan).join('\n')) {
      return null;
    }
    final answer = saved['answer'];
    return answer is Map<String, dynamic> ? answer : null;
  } catch (_) {
    return null;
  }
}

void _save(
  _Scan scan,
  String provider,
  String model,
  Map<String, dynamic> answer,
) {
  try {
    _resultOf(scan).writeAsStringSync(
      const JsonEncoder.withIndent('  ').convert({
        'reviewed_at': DateTime.now().toUtc().toIso8601String(),
        'provider': provider,
        'model': model,
        'photos': _photoNames(scan),
        'answer': answer,
      }),
    );
  } catch (e) {
    stdout.writeln('  Could not save the result: $e');
  }
}

List<String> _csvRow(
  _Scan scan,
  String status, {
  Set<String>? found,
  Set<String>? missed,
  Set<String>? extra,
  String error = '',
}) => [
  scan.name,
  status,
  (found ?? const <String>{}).join(' | '),
  (found ?? const <String>{}).any(InteriorReview.safetyTitles.contains)
      ? 'yes'
      : '',
  (scan.expected ?? const <String>{}).join(' | '),
  (missed ?? const <String>{}).join(' | '),
  (extra ?? const <String>{}).join(' | '),
  error.length > 200 ? '${error.substring(0, 200)}…' : error,
];

/// Writes the summary table and returns its path, or null if it failed.
String? _writeCsv(Directory root, List<List<String>> rows) {
  String cell(String v) => '"${v.replaceAll('"', '""')}"';
  final lines = [
    'room,status,findings,safety,expected,missed,extra,error',
    for (final r in rows) r.map(cell).join(','),
  ];
  final file = File('${root.path}${Platform.pathSeparator}$_summaryFile');
  try {
    file.writeAsStringSync('${lines.join('\r\n')}\r\n');
    return file.path;
  } catch (e) {
    stdout.writeln('Could not write $_summaryFile: $e');
    return null;
  }
}

/// Prints the answer and returns the titles it found.
Set<String> _printAnswer(Map<String, dynamic> answer) {
  if (answer['shows_home_interior'] == false) {
    stdout.writeln('  The AI says these photos do not show the inside of a house.');
  }
  final notes = (answer['photo_notes'] as List?) ?? const [];
  for (var i = 0; i < notes.length; i++) {
    // The model sometimes starts its note with "Photo 1:" itself.
    final note = '${notes[i]}'.replaceFirst(
      RegExp(r'^\s*photo\s*\d+\s*[:.-]\s*', caseSensitive: false),
      '',
    );
    stdout.writeln('  Photo ${i + 1}: $note');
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
