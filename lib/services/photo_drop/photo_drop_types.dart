import 'package:image_picker/image_picker.dart';

/// Called while files are dragged over the window (true) and when they
/// leave or drop (false).
typedef PhotoDragHover = void Function(bool hovering);

/// Called with the image files dropped on the window, and how many dropped
/// files were not images.
typedef PhotoDropHandler = void Function(List<XFile> images, int skipped);

/// Stops listening when the screen that asked for drops closes.
abstract class PhotoDropListener {
  void dispose();
}
