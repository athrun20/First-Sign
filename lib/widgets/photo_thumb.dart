import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

/// Shared thumbnail for capture / report photo grids.
///
/// Reads the photo once and keeps the bytes, so a rebuild (tapping an area,
/// scrolling) does not flash a loading spinner.
///
/// The photo is decoded small. At full size one phone photo takes about 50 MB
/// of graphics memory, and a phone browser that runs out starts to flicker.
class PhotoThumb extends StatefulWidget {
  final XFile photo;

  /// Longest side to decode, in real pixels.
  final int maxSide;

  const PhotoThumb({super.key, required this.photo, this.maxSide = 640});

  @override
  State<PhotoThumb> createState() => _PhotoThumbState();
}

class _PhotoThumbState extends State<PhotoThumb> {
  late Future<Uint8List> _bytes;

  @override
  void initState() {
    super.initState();
    _bytes = widget.photo.readAsBytes();
  }

  @override
  void didUpdateWidget(covariant PhotoThumb oldWidget) {
    super.didUpdateWidget(oldWidget);
    final path = widget.photo.path;
    // Photos made from bytes can all have an empty path.
    if (!identical(oldWidget.photo, widget.photo) &&
        (path.isEmpty || oldWidget.photo.path != path)) {
      _bytes = widget.photo.readAsBytes();
    }
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List>(
      future: _bytes,
      builder: (context, snapshot) {
        if (snapshot.hasError) return const _Unreadable();
        if (!snapshot.hasData) {
          return Container(
            color: const Color(0xFFE2E8F0),
            child: const Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          );
        }
        return Image(
          image: ResizeImage(
            MemoryImage(snapshot.data!),
            width: widget.maxSide,
            height: widget.maxSide,
            policy: ResizeImagePolicy.fit,
          ),
          fit: BoxFit.cover,
          width: double.infinity,
          height: double.infinity,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => const _Unreadable(),
        );
      },
    );
  }
}

class _Unreadable extends StatelessWidget {
  const _Unreadable();

  @override
  Widget build(BuildContext context) => const Center(
    child: Icon(Icons.image_not_supported_outlined, color: Color(0xFF94A3B8)),
  );
}
