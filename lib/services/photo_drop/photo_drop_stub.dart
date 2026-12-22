import 'photo_drop_types.dart';

export 'photo_drop_types.dart';

/// Drag-and-drop is a browser feature; nothing to listen for here.
PhotoDropListener? listenForPhotoDrops({
  required PhotoDragHover onHover,
  required PhotoDropHandler onDrop,
}) => null;
