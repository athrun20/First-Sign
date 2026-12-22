import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';

import '../models/capture_models.dart';
import '../services/photo_labeling.dart';
import '../theme/app_lux.dart';

/// A photo picked in a batch, with its on-device quality check.
class PickedPhoto {
  const PickedPhoto({required this.file, required this.quality});

  final XFile file;
  final PhotoQualityResult quality;
}

/// Asks which side each picked photo shows, in one sheet.
///
/// Returns one [PhotoTarget] per photo, or null when the homeowner cancels.
/// Quality notes show beside each photo here, so adding a batch never opens
/// a separate dialog per photo.
Future<List<PhotoTarget>?> showLabelPhotosSheet(
  BuildContext context, {
  required List<PickedPhoto> photos,
  required List<CaptureShotDef> checklist,
  required Set<CaptureShotId> filled,
  required List<PhotoTarget> initial,
}) {
  return showModalBottomSheet<List<PhotoTarget>>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: AppLux.surface,
    constraints: const BoxConstraints(maxWidth: 560),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (ctx) => LabelPhotosSheet(
      photos: photos,
      checklist: checklist,
      filled: filled,
      initial: initial,
    ),
  );
}

class LabelPhotosSheet extends StatefulWidget {
  const LabelPhotosSheet({
    super.key,
    required this.photos,
    required this.checklist,
    required this.filled,
    required this.initial,
  });

  final List<PickedPhoto> photos;
  final List<CaptureShotDef> checklist;
  final Set<CaptureShotId> filled;
  final List<PhotoTarget> initial;

  @override
  State<LabelPhotosSheet> createState() => _LabelPhotosSheetState();
}

class _LabelPhotosSheetState extends State<LabelPhotosSheet> {
  late List<PhotoTarget> _targets;
  late final List<Future<Uint8List>> _bytes;

  @override
  void initState() {
    super.initState();
    _targets = [...widget.initial];
    _bytes = [for (final p in widget.photos) p.file.readAsBytes()];
  }

  int get _usedCount =>
      _targets.where((t) => t.kind != PhotoTargetKind.skip).length;

  String _targetLabel(PhotoTarget t) {
    switch (t.kind) {
      case PhotoTargetKind.slot:
        final def = widget.checklist.firstWhere((d) => d.id == t.slotId);
        final notes = <String>[
          if (!def.required) 'optional',
          if (widget.filled.contains(def.id)) 'replaces current photo',
        ];
        return notes.isEmpty ? def.title : '${def.title} (${notes.join(', ')})';
      case PhotoTargetKind.extra:
        return 'Extra close-up';
      case PhotoTargetKind.skip:
        return 'Don’t use this photo';
    }
  }

  List<PhotoTarget> get _choices => [
    for (final d in widget.checklist) PhotoTarget.slot(d.id),
    const PhotoTarget.extra(),
    const PhotoTarget.skip(),
  ];

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.88;
    final used = _usedCount;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 18, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              widget.photos.length == 1
                  ? 'Which side is this photo?'
                  : 'Which side is each photo?',
              style: GoogleFonts.inter(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: AppLux.charcoal,
                letterSpacing: -0.3,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'I made a first guess from the file names and the order you '
              'picked them. Change any that are wrong.',
              style: GoogleFonts.inter(
                fontSize: 13,
                height: 1.4,
                color: AppLux.body,
              ),
            ),
            const SizedBox(height: 14),
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: widget.photos.length,
                separatorBuilder: (_, _) => const SizedBox(height: 12),
                itemBuilder: (context, i) => _row(i),
              ),
            ),
            const SizedBox(height: 16),
            FilledButton(
              key: const Key('label-photos-confirm'),
              onPressed: used == 0
                  ? null
                  : () => Navigator.of(context).pop(_targets),
              style: FilledButton.styleFrom(
                backgroundColor: AppLux.tealDeep,
                foregroundColor: Colors.white,
                minimumSize: const Size(double.infinity, 50),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: Text(
                used == 0
                    ? 'No photos chosen'
                    : 'Add $used photo${used == 1 ? '' : 's'}',
              ),
            ),
            const SizedBox(height: 4),
            TextButton(
              onPressed: () => Navigator.of(context).pop(),
              child: const Text('Cancel'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _row(int i) {
    final photo = widget.photos[i];
    final quality = photo.quality;
    final note = quality.warnings.isEmpty ? null : quality.warnings.first;
    final hardFail = !quality.ok;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 72,
          height: 72,
          decoration: BoxDecoration(
            color: AppLux.cardFill,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: AppLux.border),
          ),
          clipBehavior: Clip.antiAlias,
          child: FutureBuilder<Uint8List>(
            future: _bytes[i],
            builder: (context, snap) {
              final data = snap.data;
              if (data == null) {
                return const Center(
                  child: SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                );
              }
              return Image.memory(
                data,
                fit: BoxFit.cover,
                gaplessPlayback: true,
                errorBuilder: (_, _, _) => const Icon(
                  Icons.image_not_supported_outlined,
                  color: AppLux.muted,
                ),
              );
            },
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              DropdownButton<PhotoTarget>(
                key: Key('label-photo-$i'),
                value: _targets[i],
                isExpanded: true,
                underline: Container(height: 1, color: AppLux.border),
                style: GoogleFonts.inter(
                  fontSize: 14,
                  fontWeight: FontWeight.w600,
                  color: AppLux.charcoal,
                ),
                items: [
                  for (final c in _choices)
                    DropdownMenuItem<PhotoTarget>(
                      value: c,
                      child: Text(
                        _targetLabel(c),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                ],
                onChanged: (choice) {
                  if (choice == null) return;
                  setState(() {
                    _targets = reassignPhotoTarget(_targets, i, choice);
                  });
                },
              ),
              if (note != null) ...[
                const SizedBox(height: 6),
                Text(
                  hardFail && _targets[i].kind == PhotoTargetKind.skip
                      ? '$note Left out for now; pick a side to use it anyway.'
                      : note,
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    height: 1.35,
                    color: hardFail ? AppLux.danger : AppLux.warning,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}
