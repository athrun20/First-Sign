/// Zones on the interactive digital twin and analysis mapping.
enum TwinZone { none, roof, siding, windows, foundation, gutters }

extension TwinZoneLabel on TwinZone {
  /// Homeowner surface name shared by chips, empty copy, and findings.
  String get surfaceLabel {
    switch (this) {
      case TwinZone.roof:
        return 'Roof';
      case TwinZone.siding:
        return 'Siding';
      case TwinZone.windows:
        return 'Windows';
      case TwinZone.foundation:
        return 'Foundation';
      case TwinZone.gutters:
        return 'Gutters';
      case TwinZone.none:
        return 'All zones';
    }
  }
}

/// Presentation copy for the digital twin — no analysis logic.
abstract final class TwinZoneCopy {
  static const tapHelper = 'Tap a surface to see findings for that area.';

  /// Shown when a finding from [source] also affects the picked [zone].
  static String relatedLine(TwinZone source, TwinZone zone) => source ==
          TwinZone.none
      ? 'This can affect the ${zone.surfaceLabel.toLowerCase()}.'
      : 'Found at the ${source.surfaceLabel.toLowerCase()}, but it can affect '
            'the ${zone.surfaceLabel.toLowerCase()}.';

  static String noIssuesLine(TwinZone zone) =>
      'No issues flagged on ${zone.surfaceLabel} from these photos.';
}
