import 'dart:convert';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../models/analysis_stage.dart';
import '../models/analysis_models.dart';
import '../models/capture_models.dart';
import '../models/fire_rules.dart';
import 'image_codec_util.dart';

/// Which AI model service reviews the photos.
enum AiPhotoProvider {
  /// Anthropic's Claude (paid per scan; photos are not used for training).
  claude,

  /// Google's Gemini. Has a free tier, but Google may use free-tier photos to
  /// improve its products and staff may read them.
  gemini,
}

/// Reviews exterior photos with an AI model that actually looks at each
/// photo, instead of hand-tuned pixel statistics.
///
/// The review is turned on by configuration only. Nothing is hardcoded:
///
/// ```bash
/// # Claude, called straight from the app (testing):
/// flutter run --dart-define=ANTHROPIC_API_KEY=sk-ant-...
///
/// # Gemini free tier, called straight from the app (testing):
/// flutter run --dart-define=GEMINI_API_KEY=AIza...
///
/// # Release: send photos to your own small server, which holds the key.
/// flutter run --dart-define=AI_PHOTO_REVIEW_URL=https://your-server/review \
///   --dart-define=AI_PHOTO_REVIEW_PROVIDER=gemini
/// ```
///
/// All values can also live in `formspree.env.json` and be passed with
/// `--dart-define-from-file=formspree.env.json`. See docs/AI_PHOTO_REVIEW_SETUP.md.
///
/// A key built into an app can be pulled out of it, so a store release should
/// use [proxyUrl] and keep the key on the server.
class AiPhotoReviewService {
  AiPhotoReviewService({
    String? apiKey,
    String? geminiApiKey,
    String? provider,
    String? proxyUrl,
    String? model,
    http.Client? client,
    Future<Uint8List> Function(Uint8List bytes)? prepareImage,
    this.timeout = const Duration(seconds: 120),
    this.busyRetryDelays = const [Duration(seconds: 3), Duration(seconds: 8)],
  }) : apiKey = _clean(
         apiKey ?? const String.fromEnvironment('ANTHROPIC_API_KEY'),
       ),
       geminiApiKey = _clean(
         geminiApiKey ?? const String.fromEnvironment('GEMINI_API_KEY'),
       ),
       proxyUrl = _clean(
         proxyUrl ?? const String.fromEnvironment('AI_PHOTO_REVIEW_URL'),
       ),
       _providerSetting = _clean(
         provider ?? const String.fromEnvironment('AI_PHOTO_REVIEW_PROVIDER'),
       ).toLowerCase(),
       _modelSetting = _clean(
         model ?? const String.fromEnvironment('AI_PHOTO_REVIEW_MODEL'),
       ),
       _prepareImage = prepareImage ?? _defaultPrepare {
    _client = client;
  }

  static const String defaultModel = 'claude-opus-5-5';

  /// Stable Flash model with a free tier, image input and structured output.
  static const String defaultGeminiModel = 'gemini-3.6-flash';

  /// Tried in order when Google answers that the chosen model isn't found
  /// (models are retired over time).
  static const List<String> geminiFallbackModels = [
    'gemini-3.6-flash',
    'gemini-3.8-flash',
    'gemini-3.5-flash',
  ];
  static const String apiUrl = 'https://api.anthropic.com/v1/messages';
  static const String apiVersion = '2026-10-21';
  static const String geminiApiBase =
      'https://generativelanguage.googleapis.com/v1beta/models';

  /// Most photos sent in one review. Extra photos are left out.
  static const int maxPhotos = 8;

  /// Long side the models read at full detail; larger images are shrunk.
  /// The byte cap keeps 8 photos under both services' request size limits.
  static const int maxImageSide = 1568;
  static const int maxImageBytes = 1500 * 1024;

  /// Claude API key (ANTHROPIC_API_KEY).
  final String apiKey;

  /// Gemini API key from Google AI Studio (GEMINI_API_KEY).
  final String geminiApiKey;
  final String proxyUrl;
  final String _providerSetting;
  final String _modelSetting;
  final Duration timeout;

  /// Waits before each extra try when the AI service is busy (5xx). One
  /// entry per retry; empty means no retries.
  final List<Duration> busyRetryDelays;

  /// Status codes that mean the service is overloaded or failing for now.
  static bool isBusyStatus(int code) =>
      code == 500 || code == 502 || code == 503 || code == 504;
  http.Client? _client;
  final Future<Uint8List> Function(Uint8List bytes) _prepareImage;

  http.Client get _http => _client ??= http.Client();

  /// The service in use: the AI_PHOTO_REVIEW_PROVIDER setting when given,
  /// otherwise whichever key is set (Claude first).
  AiPhotoProvider get provider {
    if (_providerSetting == 'gemini' || _providerSetting == 'google') {
      return AiPhotoProvider.gemini;
    }
    if (_providerSetting == 'claude' || _providerSetting == 'anthropic') {
      return AiPhotoProvider.claude;
    }
    if (apiKey.isEmpty && geminiApiKey.isNotEmpty) {
      return AiPhotoProvider.gemini;
    }
    return AiPhotoProvider.claude;
  }

  String get model => _modelSetting.isNotEmpty
      ? _modelSetting
      : provider == AiPhotoProvider.gemini
      ? defaultGeminiModel
      : defaultModel;

  String get _keyForProvider =>
      provider == AiPhotoProvider.gemini ? geminiApiKey : apiKey;

  /// True when a key or a review server is configured for [provider].
  bool get isConfigured => proxyUrl.isNotEmpty || _keyForProvider.isNotEmpty;

  /// Titles the rest of the app understands (twin zones, retakes, contractor
  /// routing). The model may only pick from these.
  static const Map<String, String> findingCatalog = {
    'Missing / Damaged Shingles':
        'Shingles plainly missing, torn, lifted, creased or broken on a roof.',
    'Roof Surface Wear / Possible Impact':
        'Dents, bruises or scuffs on roofing that could be hail or impact.',
    'Roof Surface Wear':
        'General weathering of roofing: curling, cupping, moss, uneven color.',
    'Shingle Granule Loss & Aging':
        'Bald or smooth patches, granules washing into gutters, an old roof.',
    'Missing / Broken Roof Tiles or Panels':
        'Tiles, slates or metal panels cracked, broken, slipped or missing on a tile, slate or metal roof.',
    'Chimney & Step-Flashing Check':
        'Chimney masonry, crown or the flashing where roof meets a wall or chimney.',
    'Possible Gutter Overflow':
        'Gutters clogged, sagging, overflowing, pulled away, or water stains below them.',
    'Drainage Check':
        'Downspouts or grading that may send water the wrong way; no damage seen yet.',
    'Water May Be Dumping Near Foundation':
        'Downspout missing an extension, or water pooling or splashing at the base of the wall.',
    'Eave, Fascia & Soffit Review':
        'Eaves, fascia or soffit worth a closer look: gaps, loose boards, peeling.',
    'Fascia / Soffit Moisture Risk':
        'Rot, dark water staining or soft-looking wood at fascia or soffit.',
    'Foundation Crack / Settlement Signs':
        'Visible cracks in the foundation or masonry base, stair-step cracks, heaving.',
    'Foundation & Grade Review':
        'Soil sloping toward the house, exposed foundation worth watching, no clear crack.',
    'Peeling / Failing Exterior Paint':
        'Paint flaking, peeling, blistering or bare wood showing.',
    'Paint Film Aging': 'Paint faded, chalky or thin, but still holding.',
    'Cracked / Damaged Siding':
        'Siding cracked, broken, holed, warped or missing pieces.',
    'Mismatched / Patched Siding':
        'Siding replaced with a different color or style, patched areas.',
    'Siding Condition Review':
        'Siding that looks worn or loose but shows no clear break.',
    'Moisture Staining on Cladding':
        'Water streaks, mildew, algae or dark staining on walls.',
    'Exterior Wiring / Surface Cables':
        'Loose or poorly fastened cables or wires on the outside wall.',
    'Heavy Exterior Wiring / Cable Clutter':
        'Many cables or wires tangled or run across the exterior.',
    'Window Seal / Flashing Concern':
        'Failed caulk, gaps or staining around a window or door frame.',
    'Window & Opening Inspection':
        'Window or door that looks worn and should be checked, no clear failure.',
    'Broken / Damaged Window Glass': 'Cracked, broken or boarded-up glass.',
    'Fire / Smoke Damage':
        'Charring, soot, melted siding, or roof or walls burned through or open to the sky.',
    'Metal Corrosion / Rust Staining':
        'Rust on metal parts, rust streaks running down a surface.',
    'Vegetation Encroaching on Structure':
        'Plants, vines or branches touching or growing on the house or roof.',
    'Landscape Clearance Recommended':
        'Plants close to the house that should be trimmed back before they touch it.',
    'Limited Visibility — Closer Photo Needed':
        'Something may be wrong but the photo is too dark, blurry or far away to tell.',
    'General Exterior Condition Scan':
        'A real but minor exterior concern that fits none of the titles above.',
  };

  static const List<String> severities = ['Low', 'Medium', 'High'];

  /// AI findings below this confidence are not shown, unless the AI asked
  /// for a closer photo.
  static const int minShownConfidence = 50;

  /// Runs the review. Throws [AiPhotoReviewException] when the service is not
  /// configured, cannot be reached, or returns something unusable, so the
  /// caller can fall back to the on-device check.
  Future<AnalysisReport> review(
    List<Uint8List> imageBytes,
    List<CapturePhoto> photos, {
    AnalysisStageCallback? onStage,
  }) async {
    if (!isConfigured) {
      throw const AiPhotoReviewException('AI photo review is not configured');
    }
    final count = min(imageBytes.length, maxPhotos);
    if (count == 0) {
      throw const AiPhotoReviewException('No photos to review');
    }

    onStage?.call(AnalysisStage.preparingPhotos);
    final images = <({String caption, String mediaType, String data})>[];
    for (var i = 0; i < count; i++) {
      final prepared = await _prepareImage(imageBytes[i]);
      final label = i < photos.length ? photos[i].label.trim() : '';
      images.add((
        caption: 'Photo ${i + 1}${label.isEmpty ? '' : ' (labeled "$label")'}:',
        mediaType: mediaTypeOf(prepared),
        data: base64Encode(prepared),
      ));
    }

    final gemini = provider == AiPhotoProvider.gemini;
    final body = gemini
        ? buildGeminiRequestBody(images, count)
        : buildRequestBody([
            for (final img in images) ...[
              {'type': 'text', 'text': img.caption},
              {
                'type': 'image',
                'source': {
                  'type': 'base64',
                  'media_type': img.mediaType,
                  'data': img.data,
                },
              },
            ],
            {'type': 'text', 'text': _userInstruction(count)},
          ]);

    final headers = <String, String>{'content-type': 'application/json'};
    var uri = Uri();
    var usedModel = model;
    if (proxyUrl.isNotEmpty) {
      // The server adds the key; the app never holds it.
      uri = Uri.parse(proxyUrl);
    } else if (gemini) {
      uri = Uri.parse('$geminiApiBase/$usedModel:generateContent');
      headers['x-goog-api-key'] = geminiApiKey;
    } else {
      uri = Uri.parse(apiUrl);
      headers['x-api-key'] = apiKey;
      headers['anthropic-version'] = apiVersion;
      headers['anthropic-beta'] = 'server-side-fallback-2026-07-01';
      if (kIsWeb) {
        headers['anthropic-dangerous-direct-browser-access'] = 'true';
      }
    }

    Future<http.Response> send(Map<String, Object?> b) async {
      final encoded = jsonEncode(b);
      for (var attempt = 0; ; attempt++) {
        if (attempt == 0) onStage?.call(AnalysisStage.waitingForAi);
        final http.Response r;
        try {
          r = await _http
              .post(uri, headers: headers, body: encoded)
              .timeout(timeout);
        } catch (e) {
          throw AiPhotoReviewException(
            'The app could not reach the AI service ($e)',
          );
        }
        // A busy service often answers a few seconds later; try again
        // before falling back to the older on-device check.
        if (!isBusyStatus(r.statusCode) || attempt >= busyRetryDelays.length) {
          return r;
        }
        onStage?.call(AnalysisStage.aiBusyRetrying);
        await Future<void>.delayed(busyRetryDelays[attempt]);
      }
    }

    var response = await send(body);
    if (!gemini &&
        response.statusCode == 400 &&
        response.body.toLowerCase().contains('fallback')) {
      // An account or server that doesn't take refusal fallbacks: ask again
      // without them rather than giving up on the AI review.
      body.remove('fallbacks');
      headers.remove('anthropic-beta');
      response = await send(body);
    }
    if (gemini) {
      // Google retires model names over time. When the chosen one isn't
      // found, try the next known Flash model rather than giving up.
      if (proxyUrl.isEmpty && _modelNotFound(response)) {
        for (final next in geminiFallbackModels) {
          if (next == usedModel) continue;
          usedModel = next;
          uri = Uri.parse('$geminiApiBase/$usedModel:generateContent');
          response = await send(body);
          if (!_modelNotFound(response)) break;
        }
      }
      // Older API versions only know the earlier structured-output fields.
      if (response.statusCode == 400 && _rejectsResponseFormat(response)) {
        body['generationConfig'] = _legacyGeminiGenerationConfig();
        response = await send(body);
      }
    }
    if (response.statusCode != 200) {
      throw AiPhotoReviewException(
        'AI photo review returned ${response.statusCode}',
        statusCode: response.statusCode,
        detail: errorDetail(response.body),
        model: usedModel,
        visitorLimit: response.body.contains('VISITOR_LIMIT'),
      );
    }

    final firstBody = utf8.decode(response.bodyBytes);
    final first = parseResponse(firstBody, photos: photos, photoCount: count);
    if (!gemini || !wantsSecondLook(first, count)) return first;

    // A big problem such as fire can draw Gemini's attention away from
    // smaller, separate damage (a broken window on another photo). Ask it
    // to look at every photo again with its first answer in front of it.
    // If the second look fails for any reason, keep the first answer.
    try {
      final again = buildSecondLookBody(body, firstBody);
      if (again == null) return first;
      final second = await send(again);
      if (second.statusCode != 200) return first;
      final secondReport = parseResponse(
        utf8.decode(second.bodyBytes),
        photos: photos,
        photoCount: count,
      );
      return mergeReviews(first, secondReport, count);
    } catch (_) {
      return first;
    }
  }

  /// Ask for a second look on multi-photo scans that found something
  /// serious, which is when smaller damage was missed in testing, and on any
  /// scan with fire, where one photo often shows other damage too. A clean
  /// home or a single photo without fire gets one request.
  static bool wantsSecondLook(AnalysisReport first, int photoCount) =>
      first.isFireMode ||
      (photoCount >= 2 && first.issues.any((i) => i.severity == 'High'));

  static const secondLookInstruction =
      'Look at the photos again, one at a time, before you finish. A large '
      'problem such as fire can draw attention away from smaller, separate '
      'damage in other photos or in another part of the same photo. In each '
      'photo, check the roof covering, the walls and siding, every window and '
      'door (broken, cracked or missing glass, an empty or boarded frame), the '
      'gutters and trim, and the foundation. Then give your complete answer '
      'again: every earlier finding that still holds, plus any separate '
      'damage you missed, each as its own finding. Do not add anything you '
      'cannot actually see.';

  /// The first request with Gemini's first answer and a request to look
  /// again added after it, or null when the answer can't be read back.
  static Map<String, Object?>? buildSecondLookBody(
    Map<String, Object?> firstRequest,
    String firstResponseBody,
  ) {
    final Object? content;
    try {
      final message = jsonDecode(firstResponseBody) as Map<String, dynamic>;
      content = ((message['candidates'] as List?)?.first as Map?)?['content'];
    } catch (_) {
      return null;
    }
    if (content is! Map || content['parts'] is! List) return null;
    final contents = firstRequest['contents'];
    if (contents is! List) return null;
    return {
      ...firstRequest,
      'contents': [
        ...contents,
        // Sent back as Gemini returned it, so its thought signatures stay.
        {...content, 'role': 'model'},
        {
          'role': 'user',
          'parts': [
            {'text': secondLookInstruction},
          ],
        },
      ],
    };
  }

  /// Every finding from either look, one per title per photo, keeping the
  /// more serious or more certain of two matches. The second look's photo
  /// notes win when it wrote any.
  static AnalysisReport mergeReviews(
    AnalysisReport first,
    AnalysisReport second,
    int photoCount,
  ) {
    final byTitleAndPhoto = <String, AnalysisIssue>{};
    for (final issue in [...first.issues, ...second.issues]) {
      final key = '${issue.title}|${issue.photoIndex}';
      final existing = byTitleAndPhoto[key];
      if (existing == null ||
          _rank(issue.severity) > _rank(existing.severity) ||
          (_rank(issue.severity) == _rank(existing.severity) &&
              issue.confidence > existing.confidence)) {
        byTitleAndPhoto[key] = issue;
      }
    }
    // Burn-through described in the first look must not get lost.
    final keepFirstNotes =
        second.photoNotes.isEmpty ||
        (first.fireLevel == FireLevel.burnThrough &&
            second.fireLevel != FireLevel.burnThrough &&
            first.photoNotes.isNotEmpty);
    return buildReport(
      byTitleAndPhoto.values.toList(),
      photoCount,
      first.analysisSource,
      photoNotes: keepFirstNotes ? first.photoNotes : second.photoNotes,
    );
  }

  /// The Claude Messages API request body.
  Map<String, Object?> buildRequestBody(List<Map<String, Object?>> content) {
    return {
      'model': model,
      'max_tokens': 16000,
      // Route to another model if this one declines, instead of failing.
      'fallbacks': 'default',
      'system': systemPrompt,
      'output_config': {
        'effort': 'medium',
        'format': {'type': 'json_schema', 'schema': responseSchema},
      },
      'messages': [
        {'role': 'user', 'content': content},
      ],
    };
  }

  static bool _modelNotFound(http.Response r) =>
      r.statusCode == 404 && !r.body.toLowerCase().contains('api key');

  static bool _rejectsResponseFormat(http.Response r) {
    final b = r.body.toLowerCase();
    return b.contains('responseformat') ||
        b.contains('response_format') ||
        (b.contains('unknown name') && b.contains('generation_config'));
  }

  /// generationConfig using responseMimeType + responseJsonSchema, the
  /// structured-output fields from before responseFormat.
  static Map<String, Object?> _legacyGeminiGenerationConfig() => {
    'maxOutputTokens': 16000,
    'responseMimeType': 'application/json',
    'responseJsonSchema': responseSchema,
  };

  /// The provider's own error message from an error body, shortened. Neither
  /// Google nor Anthropic puts the key in these messages.
  static String errorDetail(String body) {
    try {
      final decoded = jsonDecode(body);
      if (decoded is Map && decoded['error'] is Map) {
        final msg = (decoded['error'] as Map)['message'];
        if (msg is String && msg.trim().isNotEmpty) {
          final t = msg.trim().replaceAll(RegExp(r'\s+'), ' ');
          return t.length > 220 ? '${t.substring(0, 220)}…' : t;
        }
      }
    } catch (_) {}
    return '';
  }

  /// One plain sentence on why a review failed, for the report screen.
  static String describeFailure(Object error) {
    if (error is AiPhotoReviewException) {
      final code = error.statusCode;
      final detail = error.detail.isEmpty ? '' : ' (${error.detail})';
      if (code == null) return '${error.message}.';
      if (code == 400 && error.detail.toLowerCase().contains('api key')) {
        return 'the AI service did not accept the API key$detail.';
      }
      return switch (code) {
        401 || 403 => 'the AI service did not accept the API key$detail.',
        404 => 'the AI model "${error.model}" was not found$detail.',
        429 => 'the free usage limit was reached for now$detail.',
        >= 500 => 'the AI service was busy or down ($code).',
        _ => 'the AI service answered with error $code$detail.',
      };
    }
    return 'something unexpected went wrong ($error).';
  }

  /// The Gemini generateContent request body.
  Map<String, Object?> buildGeminiRequestBody(
    List<({String caption, String mediaType, String data})> images,
    int count,
  ) {
    return {
      'system_instruction': {
        'parts': [
          {'text': systemPrompt},
        ],
      },
      'contents': [
        {
          'role': 'user',
          'parts': [
            for (final img in images) ...[
              {'text': img.caption},
              {
                'inline_data': {'mime_type': img.mediaType, 'data': img.data},
              },
            ],
            {'text': _userInstruction(count)},
          ],
        },
      ],
      'generationConfig': {
        'maxOutputTokens': 16000,
        'responseFormat': {
          'text': {'mimeType': 'APPLICATION_JSON', 'schema': responseSchema},
        },
      },
    };
  }

  static String get systemPrompt {
    final catalog = findingCatalog.entries
        .map((e) => '- ${e.key}: ${e.value}')
        .join('\n');
    return '''
You review photos a homeowner took of the outside of their house for First Sign, an app that helps them plan repairs and find a contractor. Your findings decide which contractor the homeowner is sent to and how urgent the work looks, so a wrong finding costs them real money or time.

Report only what you can actually see in the pixels. A photo's label (for example "Roof & eaves") only says what the homeowner meant to photograph; it is not evidence that anything is wrong. Do not report a problem because it is common for that part of a house.

Roofs can be asphalt shingle, metal, tile, slate, wood or flat membrane. Use the shingle titles (Missing / Damaged Shingles, Shingle Granule Loss & Aging) only for shingle roofs, and describe the roof as the material you actually see. Reflections, shadows, seams, ribs, dirt and normal color variation are not wear. Report Roof Surface Wear only when you can point to specific worn areas; a roof that looks new or evenly colored gets no roof finding. For broken, slipped or missing tiles, slates or metal panels, use Missing / Broken Roof Tiles or Panels, not Roof Surface Wear.

Fire damage is its own finding. When you see charring, soot, melted or burned siding, or a roof or wall burned through or open to the sky, report Fire / Smoke Damage as High and say plainly in what_i_see that it is fire damage. A roof that is gone or open to the sky is High even when no shingles are visible. When a roof or wall is burned through, framing is charred, a floor is open to the sky, or part of the house has collapsed, use those exact words in what_i_see and photo_notes; when fire or smoke only marked the surface, say so and do not use them.

Before listing findings, write photo_notes: one short line for each photo, in order, saying what damage you see in that photo or "no damage seen". For each photo, check the roof covering, the walls and siding, every window and door (broken, cracked or missing glass, an empty or boarded frame), the gutters and trim, and the foundation, even when another photo shows a bigger problem. Then make sure every damage you noted has a finding.

Report each separately damaged spot as its own finding, even when one cause such as a fire explains several. For example, burned siding on the front and a broken window on another wall are two findings, each with its own photo_number.

Pick each finding's title from this list, choosing the most specific title that fits what you see:
$catalog

Severity:
- High: active damage that can let water in or get worse quickly (missing shingles, broken glass, a large foundation crack, a gutter pulled off, fire damage).
- Medium: a real problem to fix this season.
- Low: wear to watch or plan for.

Confidence is 0 to 100 and should match how clearly the photo shows the problem. When something might be wrong but the photo is too dark, blurry or far away to judge, use "Limited Visibility — Closer Photo Needed" or set needs_closer_photo to true with confidence under 65, rather than guessing.

For each finding, give box_2d: a rough box around the damage in the photo named by photo_number, as [ymin, xmin, ymax, xmax] with each value from 0 to 1000, measured from the top-left corner of that photo. Draw it around the damaged part itself, not the whole roof or wall. For a roof finding, draw the box on the roof surface itself (the tiles, shingles or panels), not on the gutter, fascia or wall below it. Leave box_2d out when you cannot point to one spot.

Give a typical United States repair cost range in whole dollars for each finding (cost_low and cost_high), or 0 and 0 when it cannot be priced from photos.

If none of the photos show the outside of a house, set shows_home_exterior to false and return no findings. A close-up of a wall, roof, window, gutter or foundation counts as the outside of a house. A healthy house should get no findings; do not invent minor ones to fill the list. Report each kind of problem once, on the photo that shows it best.''';
  }

  static String _userInstruction(int count) =>
      'Review ${count == 1 ? 'this photo' : 'these $count photos'} and return '
      'your findings. photo_number is the number shown above the photo '
      'where the problem is clearest.';

  /// JSON schema the model's answer must follow (structured outputs).
  static Map<String, Object?> get responseSchema => {
    'type': 'object',
    'additionalProperties': false,
    'required': ['shows_home_exterior', 'photo_notes', 'findings'],
    'properties': {
      'shows_home_exterior': {'type': 'boolean'},
      'photo_notes': {
        'type': 'array',
        'items': {'type': 'string'},
        'description':
            'One short line per photo, in order: the damage you see in it, or "no damage seen".',
      },
      'findings': {
        'type': 'array',
        'items': {
          'type': 'object',
          'additionalProperties': false,
          'required': [
            'title',
            'severity',
            'photo_number',
            'location',
            'what_i_see',
            'confidence',
            'needs_closer_photo',
            'cost_low',
            'cost_high',
          ],
          'properties': {
            'title': {'type': 'string', 'enum': findingCatalog.keys.toList()},
            'severity': {'type': 'string', 'enum': severities},
            'photo_number': {'type': 'integer'},
            'location': {
              'type': 'string',
              'description':
                  'Where on the house, e.g. "Front roof slope, left of the chimney".',
            },
            'what_i_see': {
              'type': 'string',
              'description':
                  'One or two plain sentences for the homeowner on what is visible and why it matters.',
            },
            'confidence': {'type': 'integer'},
            'needs_closer_photo': {'type': 'boolean'},
            'box_2d': {
              'type': 'array',
              'items': {'type': 'integer'},
              'description':
                  'Rough box around the damage in that photo: [ymin, xmin, ymax, xmax], each 0 to 1000. Omit when you cannot point to one spot.',
            },
            'cost_low': {'type': 'integer'},
            'cost_high': {'type': 'integer'},
          },
        },
      },
    },
  };

  /// Turns the service's reply into an [AnalysisReport].
  ///
  /// Throws [AiPhotoReviewException] on a refusal, a cut-off answer or JSON
  /// that does not match the schema.
  AnalysisReport parseResponse(
    String responseBody, {
    required List<CapturePhoto> photos,
    required int photoCount,
  }) {
    final Map<String, dynamic> message;
    try {
      message = jsonDecode(responseBody) as Map<String, dynamic>;
    } catch (_) {
      throw const AiPhotoReviewException(
        'AI photo review sent unreadable data',
      );
    }

    final String text;
    final String usedModel;
    final String brand;
    if (provider == AiPhotoProvider.gemini) {
      brand = 'Gemini';
      final blocked = (message['promptFeedback'] as Map?)?['blockReason'];
      if (blocked != null) {
        throw const AiPhotoReviewException(
          'AI photo review declined the photos',
        );
      }
      final candidates = (message['candidates'] as List?) ?? const [];
      if (candidates.isEmpty || candidates.first is! Map) {
        throw const AiPhotoReviewException('AI photo review sent no answer');
      }
      final first = candidates.first as Map;
      final finish = first['finishReason'];
      if (finish == 'MAX_TOKENS') {
        throw const AiPhotoReviewException(
          'AI photo review answer was cut off',
        );
      }
      if (finish != null && finish != 'STOP') {
        throw const AiPhotoReviewException(
          'AI photo review declined the photos',
        );
      }
      final parts = ((first['content'] as Map?)?['parts'] as List?) ?? const [];
      text = parts
          .whereType<Map>()
          .where((p) => p['thought'] != true)
          .map((p) => p['text'] as String? ?? '')
          .join();
      usedModel = (message['modelVersion'] as String?) ?? model;
    } else {
      brand = 'Claude';
      final stop = message['stop_reason'];
      if (stop == 'refusal') {
        throw const AiPhotoReviewException(
          'AI photo review declined the photos',
        );
      }
      if (stop == 'max_tokens') {
        throw const AiPhotoReviewException(
          'AI photo review answer was cut off',
        );
      }
      final blocks = (message['content'] as List?) ?? const [];
      text = blocks
          .whereType<Map>()
          .where((b) => b['type'] == 'text')
          .map((b) => b['text'] as String? ?? '')
          .join();
      usedModel = (message['model'] as String?) ?? model;
    }

    final Map<String, dynamic> answer;
    try {
      answer = jsonDecode(_stripFence(text)) as Map<String, dynamic>;
    } catch (_) {
      throw const AiPhotoReviewException('AI photo review answer was not JSON');
    }

    final source = 'AI photo review · $brand ($usedModel)';

    if (answer['shows_home_exterior'] == false) {
      return AnalysisReport(
        overallScore: 88,
        conditionLabel:
            'Insufficient exterior evidence — photos may not show a home exterior (screening)',
        issues: const [],
        estimatedRepairRange: 'TBD — no exterior findings',
        analysisSource: source,
        photoCount: photoCount,
      );
    }

    final raw = (answer['findings'] as List?) ?? const [];
    // One finding per title per photo: the same kind of damage on two
    // photos (fire on the front and at a window) is two findings.
    final byTitleAndPhoto = <String, AnalysisIssue>{};
    for (final item in raw.whereType<Map>()) {
      final issue = _toIssue(item, photos, photoCount);
      if (issue == null) continue;
      final key = '${issue.title}|${issue.photoIndex}';
      final existing = byTitleAndPhoto[key];
      if (existing == null ||
          _rank(issue.severity) > _rank(existing.severity) ||
          (_rank(issue.severity) == _rank(existing.severity) &&
              issue.confidence > existing.confidence)) {
        byTitleAndPhoto[key] = issue;
      }
    }
    final notes = <String>[
      for (final n in (answer['photo_notes'] as List?) ?? const [])
        if (n is String && n.trim().isNotEmpty)
          n.trim().length > 240 ? '${n.trim().substring(0, 240)}…' : n.trim(),
    ];
    return buildReport(
      byTitleAndPhoto.values.toList(),
      photoCount,
      source,
      photoNotes: notes.take(photoCount).toList(),
    );
  }

  /// Some models wrap JSON in a ```json fence even when asked not to.
  static String _stripFence(String text) {
    final t = text.trim();
    final m = RegExp(r'^```(?:json)?\s*([\s\S]*?)\s*```$').firstMatch(t);
    return m == null ? t : m.group(1)!;
  }

  AnalysisIssue? _toIssue(Map item, List<CapturePhoto> photos, int photoCount) {
    final title = item['title'];
    if (title is! String || !findingCatalog.containsKey(title)) return null;
    var severity = item['severity'];
    if (severity is! String || !severities.contains(severity)) {
      severity = 'Low';
    }
    final number = _int(item['photo_number']);
    final index = (number >= 1 && number <= photoCount) ? number - 1 : null;
    final label = index != null && index < photos.length
        ? photos[index].label
        : '';
    final limited = title == 'Limited Visibility — Closer Photo Needed';
    final needsCloser = item['needs_closer_photo'] == true || limited;
    var confidence = _int(item['confidence']).clamp(0, 95);
    if (needsCloser) confidence = min(confidence, 64);
    // A weak guess on a photo that shows the problem clearly enough to judge
    // is a false alarm more often than not: leave it off the report. Asks for
    // a closer photo stay, since they say what they are.
    if (!needsCloser && confidence < minShownConfidence) return null;

    final low = max(0, _int(item['cost_low']));
    final high = max(low, _int(item['cost_high']));
    final cost = high <= 0 ? 'TBD' : '\$${_fmt(low)} – \$${_fmt(high)}';

    final location = (item['location'] as String? ?? '').trim();
    final insight = (item['what_i_see'] as String? ?? '').trim();
    // A box only means something on the photo it was drawn on.
    final box = index == null ? null : boxFrom(item['box_2d']);
    return AnalysisIssue(
      title: title,
      location: location.isEmpty
          ? (label.isEmpty ? 'Exterior' : label)
          : location,
      severity: severity,
      cost: cost,
      confidence: confidence,
      insight: insight.isEmpty ? findingCatalog[title]! : insight,
      photoIndex: index,
      sourcePhotoLabel: label,
      needsCloserPhoto: needsCloser,
      highlightLeft: box?.left,
      highlightTop: box?.top,
      highlightWidth: box?.width,
      highlightHeight: box?.height,
      fromAiReview: insight.isNotEmpty,
    );
  }

  /// Reads a `[ymin, xmin, ymax, xmax]` box on a 0–1000 scale into 0–1
  /// fractions of the photo. Returns null for anything malformed, inverted or
  /// too small to mark, so the app shows no highlight rather than a wrong one.
  static ({double left, double top, double width, double height})? boxFrom(
    Object? raw,
  ) {
    if (raw is! List || raw.length != 4) return null;
    final v = <double>[];
    for (final n in raw) {
      if (n is! num) return null;
      v.add(n.toDouble().clamp(0.0, 1000.0) / 1000);
    }
    final top = v[0];
    final left = v[1];
    final height = v[2] - top;
    final width = v[3] - left;
    if (width < 0.06 || height < 0.06) return null;
    return (left: left, top: top, width: width, height: height);
  }

  /// Score and summary line from the findings, on the same scale and with
  /// the same wording style as the on-device check.
  static AnalysisReport buildReport(
    List<AnalysisIssue> issues,
    int photoCount,
    String source, {
    List<String> photoNotes = const [],
  }) {
    final ordered = [...issues]
      ..sort((a, b) {
        final s = _rank(b.severity) - _rank(a.severity);
        if (s != 0) return s;
        return b.confidence.compareTo(a.confidence);
      });

    var score = 97.0;
    final seen = <String, int>{};
    for (final issue in ordered) {
      final conf = (issue.confidence / 100).clamp(0.5, 1.0);
      final base = switch (issue.severity) {
        'High' => 12.5 + conf * 6.5,
        'Medium' => 5.6 + conf * 3.2,
        _ => 1.4 + conf * 1.5,
      };
      final n = seen[issue.severity] = (seen[issue.severity] ?? 0) + 1;
      final diminish = switch (n) {
        1 => 1.0,
        2 => 0.76,
        3 => 0.6,
        _ => 0.48,
      };
      score -= base * diminish * (issue.needsCloserPhoto ? 0.5 : 1.0);
    }
    final high = seen['High'] ?? 0;
    final medium = seen['Medium'] ?? 0;
    if (high >= 2) {
      score = min(score, 60);
    } else if (high == 1) {
      score = min(score, 76);
    } else if (medium >= 3) {
      score = min(score, 79);
    }
    final overall = score.round().clamp(34, 98);

    final top = ordered.isEmpty ? '' : ordered.first.storyTitle;
    final onlyLimited =
        ordered.isNotEmpty && ordered.every((i) => i.needsCloserPhoto);
    final String label;
    if (ordered.isEmpty) {
      label = photoCount == 1
          ? 'Good — No elevated defects from this single angle (screening)'
          : 'Excellent — Photos suggest a strong exterior (screening)';
    } else if (onlyLimited) {
      label =
          'Limited visibility — retake in better light for a confident screening';
    } else if (high == 0 && medium == 0) {
      label = 'Good — Solid screening result with minor notes';
    } else if (high == 0 && medium == 1) {
      label = 'Good — Solid screening; note on $top';
    } else if (high == 0) {
      label = 'Stable — Plan work on $top and related items (screening)';
    } else if (high == 1) {
      label = 'Attention needed — Prioritize $top (screening)';
    } else {
      label = 'Poor — Multiple high-priority items led by $top';
    }

    return AnalysisReport(
      overallScore: overall,
      conditionLabel: label,
      issues: ordered,
      estimatedRepairRange: _repairRange(ordered),
      analysisSource: source,
      photoCount: photoCount,
      photoNotes: photoNotes,
    ).withFireRules();
  }

  static String _repairRange(List<AnalysisIssue> issues) {
    if (issues.isEmpty) return '\$0';
    var low = 0;
    var high = 0;
    for (final issue in issues) {
      if (issue.needsCloserPhoto) continue;
      final m = RegExp(
        r'\$([0-9,]+)\s*[–-]\s*\$([0-9,]+)',
      ).firstMatch(issue.cost);
      if (m == null) continue;
      low += int.parse(m.group(1)!.replaceAll(',', ''));
      high += int.parse(m.group(2)!.replaceAll(',', ''));
    }
    // An urgent finding with no price (Gemini often won't price fire) must
    // not vanish from the total.
    final unpriced = [
      for (final issue in issues)
        if (issue.severity == 'High' &&
            !issue.needsCloserPhoto &&
            !RegExp(r'\$[0-9,]+\s*[–-]\s*\$[0-9,]+').hasMatch(issue.cost))
          issue.isFireDamageFinding
              ? 'possible fire damage'
              : issue.storyTitle.toLowerCase(),
    ];
    final names = unpriced.toSet().join(' and ');
    if (high == 0) {
      return names.isEmpty
          ? 'TBD — confirm scope on-site'
          : 'Not priced from photos — $names needs an on-site price';
    }
    final range = '\$${_fmt(low)} – \$${_fmt(high)}';
    return names.isEmpty
        ? range
        : '$range plus $names, not priced from photos';
  }

  static int _rank(String severity) => switch (severity) {
    'High' => 3,
    'Medium' => 2,
    _ => 1,
  };

  static int _int(Object? v) => switch (v) {
    int i => i,
    double d => d.round(),
    String s => int.tryParse(s) ?? 0,
    _ => 0,
  };

  static String _fmt(int n) {
    final s = n.toString();
    final buf = StringBuffer();
    for (var i = 0; i < s.length; i++) {
      if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
      buf.write(s[i]);
    }
    return buf.toString();
  }

  /// Image type from the file's first bytes (the API needs it stated).
  static String mediaTypeOf(Uint8List b) {
    if (b.length >= 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E) {
      return 'image/png';
    }
    if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8) return 'image/jpeg';
    if (b.length >= 6 && b[0] == 0x47 && b[1] == 0x49 && b[2] == 0x46) {
      return 'image/gif';
    }
    if (b.length >= 12 &&
        b[0] == 0x52 &&
        b[1] == 0x49 &&
        b[8] == 0x57 &&
        b[9] == 0x45) {
      return 'image/webp';
    }
    return 'image/jpeg';
  }

  static Future<Uint8List> _defaultPrepare(Uint8List bytes) async {
    try {
      final out = await ImageCodecUtil.compressForStorage(
        bytes,
        maxSide: maxImageSide,
        maxBytes: maxImageBytes,
      );
      return out.isEmpty ? bytes : out;
    } catch (_) {
      return bytes;
    }
  }

  static String _clean(String raw) {
    var k = raw.trim();
    if ((k.startsWith('"') && k.endsWith('"') && k.length >= 2) ||
        (k.startsWith("'") && k.endsWith("'") && k.length >= 2)) {
      k = k.substring(1, k.length - 1).trim();
    }
    final lower = k.toLowerCase();
    if (lower.startsWith('your_') ||
        lower.contains('replace_me') ||
        lower == 'null' ||
        lower == 'none') {
      return '';
    }
    return k;
  }
}

class AiPhotoReviewException implements Exception {
  const AiPhotoReviewException(
    this.message, {
    this.statusCode,
    this.detail = '',
    this.model = '',
    this.visitorLimit = false,
  });
  final String message;

  /// HTTP status from the AI service, when it answered.
  final int? statusCode;

  /// The service's own error message, shortened.
  final String detail;

  /// Model the failed request named.
  final String model;

  /// Our review server refused because this visitor used up today's checks.
  final bool visitorLimit;
  @override
  String toString() => 'AiPhotoReviewException: $message';
}
