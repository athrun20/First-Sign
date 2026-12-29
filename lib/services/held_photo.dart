import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';

/// A picked photo whose bytes are kept in memory.
///
/// On the web a picked file is only a link to the file on the device. If the
/// device changes, moves or closes that file before the scan starts (Android
/// does this with some gallery and camera photos), the link stops working for
/// good. So the photo is read once, as soon as it is picked.
class HeldPhoto extends XFile {
  HeldPhoto(this._source, this._bytes) : super(_source.path);

  final XFile _source;
  final Uint8List _bytes;

  @override
  String get path => _source.path;

  @override
  String get name => _source.name;

  @override
  String? get mimeType => _source.mimeType;

  @override
  Future<DateTime> lastModified() => _source.lastModified();

  @override
  Future<int> length() async => _bytes.length;

  @override
  Future<Uint8List> readAsBytes() async => _bytes;

  @override
  Stream<Uint8List> openRead([int? start, int? end]) =>
      Stream.value(Uint8List.sublistView(_bytes, start ?? 0, end));

  /// Reads every photo into memory. [failed] counts those that couldn't be
  /// opened, which are left out.
  static Future<({List<XFile> photos, int failed})> holdAll(
    List<XFile> files,
  ) async {
    final photos = <XFile>[];
    var failed = 0;
    for (final file in files) {
      if (file is HeldPhoto) {
        photos.add(file);
        continue;
      }
      try {
        photos.add(HeldPhoto(file, await file.readAsBytes()));
      } catch (_) {
        failed++;
      }
    }
    return (photos: photos, failed: failed);
  }

  /// What the homeowner reads when [failed] photos couldn't be opened.
  static String failedMessage(int failed) => failed == 1
      ? 'One photo couldn’t be opened, so it wasn’t added. If it’s stored in '
            'the cloud, download it to this device, then add it again.'
      : '$failed photos couldn’t be opened, so they weren’t added. If they’re '
            'stored in the cloud, download them to this device, then add them '
            'again.';
}
