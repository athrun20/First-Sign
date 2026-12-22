import 'dart:js_interop';

import 'package:image_picker/image_picker.dart';
import 'package:web/web.dart' as web;

import 'photo_drop_types.dart';

export 'photo_drop_types.dart';

/// Listens on the whole browser window, so a photo dropped anywhere on the
/// capture screen is taken instead of the browser opening it in a new tab.
PhotoDropListener? listenForPhotoDrops({
  required PhotoDragHover onHover,
  required PhotoDropHandler onDrop,
}) => _WebPhotoDropListener(onHover, onDrop);

class _WebPhotoDropListener implements PhotoDropListener {
  _WebPhotoDropListener(this._onHover, this._onDrop) {
    _enter = _handleEnter.toJS;
    _over = _handleOver.toJS;
    _leave = _handleLeave.toJS;
    _dropFn = _handleDrop.toJS;
    // Capture phase: the window hears each drag event before the page's
    // own elements do, so the Flutter view can't swallow it first.
    web.window.addEventListener('dragenter', _enter, _capture);
    web.window.addEventListener('dragover', _over, _capture);
    web.window.addEventListener('dragleave', _leave, _capture);
    web.window.addEventListener('drop', _dropFn, _capture);
  }

  static final JSBoolean _capture = true.toJS;

  final PhotoDragHover _onHover;
  final PhotoDropHandler _onDrop;

  late final JSFunction _enter;
  late final JSFunction _over;
  late final JSFunction _leave;
  late final JSFunction _dropFn;

  /// dragenter/dragleave fire for every element crossed, so count them.
  int _depth = 0;
  bool _disposed = false;

  bool _carriesFiles(web.DragEvent e) {
    final transfer = e.dataTransfer;
    if (transfer == null) return false;
    // Some browsers list no types until the drop; treat an empty list as
    // possibly files rather than ignoring the drag.
    final types = transfer.types.toDart;
    return types.isEmpty || types.any((t) => t.toDart == 'Files');
  }

  void _handleEnter(web.DragEvent e) {
    if (_disposed || !_carriesFiles(e)) return;
    e.preventDefault();
    _depth++;
    if (_depth == 1) _onHover(true);
  }

  void _handleOver(web.DragEvent e) {
    if (_disposed || !_carriesFiles(e)) return;
    // Required for the browser to allow a drop here.
    e.preventDefault();
    e.dataTransfer?.dropEffect = 'copy';
  }

  void _handleLeave(web.DragEvent e) {
    if (_disposed || !_carriesFiles(e)) return;
    _depth = _depth > 0 ? _depth - 1 : 0;
    if (_depth == 0) _onHover(false);
  }

  void _handleDrop(web.DragEvent e) {
    if (_disposed) return;
    final files = e.dataTransfer?.files;
    if (files == null || files.length == 0) return;
    e.preventDefault();
    e.stopPropagation();
    _depth = 0;
    _onHover(false);

    final images = <XFile>[];
    var skipped = 0;
    for (var i = 0; i < files.length; i++) {
      final file = files.item(i);
      if (file == null) continue;
      if (!file.type.startsWith('image/')) {
        skipped++;
        continue;
      }
      // Same shape image_picker uses on the web: an object URL the app
      // reads with XFile.readAsBytes().
      images.add(
        XFile(
          web.URL.createObjectURL(file),
          name: file.name,
          mimeType: file.type,
          length: file.size,
          lastModified: DateTime.fromMillisecondsSinceEpoch(file.lastModified),
        ),
      );
    }
    _onDrop(images, skipped);
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    web.window.removeEventListener('dragenter', _enter, _capture);
    web.window.removeEventListener('dragover', _over, _capture);
    web.window.removeEventListener('dragleave', _leave, _capture);
    web.window.removeEventListener('drop', _dropFn, _capture);
  }
}
