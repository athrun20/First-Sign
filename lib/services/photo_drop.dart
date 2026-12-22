/// Drag-and-drop of photo files from the computer into the browser window.
///
/// Only the web build listens; other platforms get null from
/// [listenForPhotoDrops] and show no drop hint.
library;

export 'photo_drop/photo_drop_stub.dart'
    if (dart.library.js_interop) 'photo_drop/photo_drop_web.dart';
