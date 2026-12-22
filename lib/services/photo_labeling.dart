import '../models/capture_models.dart';

/// Where a photo picked in a batch goes in the guided checklist.
enum PhotoTargetKind { slot, extra, skip }

/// One choice in the "Which side is this?" list for a picked photo.
class PhotoTarget {
  const PhotoTarget.slot(CaptureShotId this.slotId) : kind = PhotoTargetKind.slot;
  const PhotoTarget.extra() : kind = PhotoTargetKind.extra, slotId = null;
  const PhotoTarget.skip() : kind = PhotoTargetKind.skip, slotId = null;

  final PhotoTargetKind kind;
  final CaptureShotId? slotId;

  bool get isSlot => kind == PhotoTargetKind.slot;

  @override
  bool operator ==(Object other) =>
      other is PhotoTarget && other.kind == kind && other.slotId == slotId;

  @override
  int get hashCode => Object.hash(kind, slotId);

  @override
  String toString() => switch (kind) {
    PhotoTargetKind.slot => 'PhotoTarget.slot(${slotId!.name})',
    PhotoTargetKind.extra => 'PhotoTarget.extra()',
    PhotoTargetKind.skip => 'PhotoTarget.skip()',
  };
}

/// File-name words that hint at which side a photo shows.
const Map<CaptureShotId, List<String>> _nameHints = {
  CaptureShotId.front: ['front'],
  CaptureShotId.left: ['left'],
  CaptureShotId.right: ['right'],
  CaptureShotId.rear: ['rear', 'back'],
  CaptureShotId.roof: ['roof', 'gutter', 'gutters', 'eave', 'eaves'],
  CaptureShotId.problemCloseup: ['closeup', 'damage'],
};

CaptureShotId? _hintFromName(String name) {
  final words = name
      .toLowerCase()
      .replaceAll('close-up', 'closeup')
      .replaceAll('close_up', 'closeup')
      .replaceAll('close up', 'closeup')
      .split(RegExp('[^a-z]+'))
      .where((w) => w.isNotEmpty)
      .toSet();
  for (final entry in _nameHints.entries) {
    if (entry.value.any(words.contains)) return entry.key;
  }
  return null;
}

/// First guess at where each picked photo goes, before the homeowner checks.
///
/// - A photo that failed the quality check (very dark, very small) starts
///   as skipped, so a bad shot never fills a slot without a choice.
/// - A file name that names a side ("front.jpg", "back yard 2.jpg") claims
///   that slot when it is still empty.
/// - The rest fill empty slots in checklist order: required sides first,
///   then optional ones, then extra close-ups.
///
/// [checklist] is the guided slot order; [filled] holds slots that already
/// have a photo. [names] and [hardFails] line up with the picked photos.
List<PhotoTarget> suggestPhotoTargets({
  required List<CaptureShotDef> checklist,
  required Set<CaptureShotId> filled,
  required List<String> names,
  required List<bool> hardFails,
}) {
  final count = names.length;
  final result = List<PhotoTarget?>.filled(count, null);
  final taken = <CaptureShotId>{...filled};

  for (var i = 0; i < count; i++) {
    if (i < hardFails.length && hardFails[i]) {
      result[i] = const PhotoTarget.skip();
    }
  }

  // Names first, so "rear.jpg" picked before "front.jpg" still lands right.
  for (var i = 0; i < count; i++) {
    if (result[i] != null) continue;
    final hint = _hintFromName(names[i]);
    if (hint == null || taken.contains(hint)) continue;
    if (!checklist.any((d) => d.id == hint)) continue;
    result[i] = PhotoTarget.slot(hint);
    taken.add(hint);
  }

  final order = [
    ...checklist.where((d) => d.required),
    ...checklist.where((d) => !d.required),
  ];
  for (var i = 0; i < count; i++) {
    if (result[i] != null) continue;
    CaptureShotDef? next;
    for (final d in order) {
      if (!taken.contains(d.id)) {
        next = d;
        break;
      }
    }
    if (next == null) {
      result[i] = const PhotoTarget.extra();
    } else {
      result[i] = PhotoTarget.slot(next.id);
      taken.add(next.id);
    }
  }
  return [for (final t in result) t!];
}

/// When one photo takes a slot that another picked photo already had, the
/// other photo moves to skipped, so two photos never claim the same side.
List<PhotoTarget> reassignPhotoTarget(
  List<PhotoTarget> current,
  int index,
  PhotoTarget choice,
) {
  final next = [...current];
  next[index] = choice;
  if (choice.isSlot) {
    for (var i = 0; i < next.length; i++) {
      if (i != index && next[i] == choice) {
        next[i] = const PhotoTarget.skip();
      }
    }
  }
  return next;
}
