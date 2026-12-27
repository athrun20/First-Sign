import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:image/image.dart' as img;

import 'storage_exception.dart';

/// Compress / downscale images for local persistence (reports, drafts, leads)
/// and for the AI check.
class ImageCodecUtil {
  ImageCodecUtil._();

  /// Tried in order. Photos stay sharp at 85; below 60 they turn blocky, so
  /// after that the photo gets smaller instead.
  static const _qualities = [85, 72, 60];
  static const _minSide = 320;

  /// Scale + re-encode as JPEG so the long side ≤ [maxSide] and size ≤
  /// [maxBytes]. A photo already within both is returned as it is.
  static Future<Uint8List> compressForStorage(
    Uint8List input, {
    int? maxSide,
    int? maxBytes,
  }) async {
    if (input.isEmpty) return input;

    var side = maxSide ?? StorageLimits.maxPhotoSide(isWeb: kIsWeb);
    final budget = maxBytes ?? StorageLimits.maxPhotoBytes(isWeb: kIsWeb);

    ui.Image? image;
    try {
      final codec = await ui.instantiateImageCodec(input);
      image = (await codec.getNextFrame()).image;
      codec.dispose();
      if (input.lengthInBytes <= budget &&
          math.max(image.width, image.height) <= side) {
        return input;
      }
      while (true) {
        final pixels = await _scaled(image, side);
        late Uint8List out;
        for (final quality in _qualities) {
          out = img.encodeJpg(pixels, quality: quality);
          if (out.lengthInBytes <= budget) return out;
        }
        if (side <= _minSide) return out;
        side = math.max(_minSide, (side * 0.8).round());
      }
    } catch (_) {
      // Can't be read. Keep it only when it's small, so callers skip the
      // photo rather than store multi-MB garbage.
      return input.lengthInBytes > budget * 4 ? Uint8List(0) : input;
    } finally {
      image?.dispose();
    }
  }

  static Future<img.Image> _scaled(ui.Image image, int maxSide) async {
    final scale = math.min(1.0, maxSide / math.max(image.width, image.height));
    final w = math.max(1, (image.width * scale).round());
    final h = math.max(1, (image.height * scale).round());

    final recorder = ui.PictureRecorder();
    final target = ui.Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    ui.Canvas(recorder)
      // JPEG has no transparency.
      ..drawRect(target, ui.Paint()..color = const ui.Color(0xFFFFFFFF))
      ..drawImageRect(
        image,
        ui.Rect.fromLTWH(
          0,
          0,
          image.width.toDouble(),
          image.height.toDouble(),
        ),
        target,
        ui.Paint()..filterQuality = ui.FilterQuality.medium,
      );
    final picture = recorder.endRecording();
    final scaled = await picture.toImage(w, h);
    picture.dispose();
    final data = await scaled.toByteData();
    scaled.dispose();
    if (data == null) throw StateError('no pixels');
    return img.Image.fromBytes(
      width: w,
      height: h,
      bytes: data.buffer,
      numChannels: 4,
    );
  }
}
