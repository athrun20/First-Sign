import 'dart:async' show unawaited;
import 'dart:math' show max;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:image_picker/image_picker.dart';

import '../legal/cost_copy.dart';
import '../models/analysis_models.dart';
import '../models/capture_models.dart';
import '../models/fire_rules.dart';
import '../models/saved_report.dart';
import '../models/score_comparison.dart';
import '../services/evidence_timeline.dart';
import '../services/exterior_analysis_service.dart';
import '../services/finding_feedback_store.dart';
import '../services/finding_retake_service.dart';
import '../services/quote_submit_service.dart';
import '../services/report_pdf_service.dart';
import '../services/report_store.dart';
import '../services/storage_exception.dart';
import '../widgets/closer_photo_tip.dart';
import '../widgets/digital_twin_house.dart';
import '../widgets/fire_safety_banner.dart';
import '../widgets/photo_thumb.dart';
import '../widgets/score_compare.dart';
import '../widgets/surface_evidence_sheet.dart';
import 'request_quote_screen.dart';

/// Premium report tokens — Apple Health / Tesla calm luxury.
abstract final class _Lux {
  static const bg = Color(0xFFF6F7F9);
  static const surface = Color(0xFFFFFFFF);
  static const border = Color(0xFFE4E8EE);
  static const charcoal = Color(0xFF0F172A);
  static const charcoalMid = Color(0xFF1E293B);
  static const body = Color(0xFF475569);
  static const muted = Color(0xFF94A3B8);
  static const emerald = Color(0xFF059669);
  static const emeraldDeep = Color(0xFF047857);
  static const emeraldMist = Color(0xFFECFDF5);
  static const navy = Color(0xFF0F2744);
  static const navyMist = Color(0xFFEEF2F7);
  static const gold = Color(0xFFD97706);
  static const danger = Color(0xFFB91C1C);

  static List<BoxShadow> softShadow({double intensity = 1}) => [
    BoxShadow(
      color: navy.withValues(alpha: 0.06 * intensity),
      blurRadius: 28,
      offset: const Offset(0, 12),
    ),
    BoxShadow(
      color: navy.withValues(alpha: 0.02 * intensity),
      blurRadius: 6,
      offset: const Offset(0, 2),
    ),
  ];

  static BoxDecoration card({double radius = 22}) => BoxDecoration(
    color: surface,
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: border, width: 1),
    boxShadow: softShadow(intensity: 0.85),
  );
}

/// Excellent · Good · Stable · Needs Attention from overall score.
///
/// 80+ is Good so an 81 with no emergency does not read as "Fair".
String reportHealthLabel(int score) =>
    AnalysisReport.healthLabelForScore(score);

Color reportHealthColor(int score) {
  if (score >= 92) return _Lux.emerald;
  if (score >= 80) return const Color(0xFF0D9488);
  if (score >= 68) return _Lux.emeraldDeep;
  return _Lux.danger;
}

/// True when the report holds a high-priority finding clear enough to act on
/// (not one that only asks for a closer photo).
///
/// One High finding caps the score at 76, which still sits in the Stable band,
/// so the score alone can put "Stable" beside a fix-soon item.
bool reportHasActionableHigh(AnalysisReport report) => report.issues.any(
  (i) => i.severity == 'High' && !i.needsCloserPhoto,
);

/// Header label: [reportHealthLabel], but never calmer than the findings.
String reportHealthLabelFor(AnalysisReport report) => report.isFireMode
    ? report.fireLevel.label
    : report.healthLabel;

/// Header colour that matches [reportHealthLabelFor].
Color reportHealthColorFor(AnalysisReport report) =>
    report.isFireMode || reportHasActionableHigh(report)
    ? _Lux.danger
    : reportHealthColor(report.overallScore);

/// Timeline bucket for a finding (homeowner-friendly).
enum _TimelineBucket { today, days30, months6, months12 }

/// Same rule as the finding's priority line ([AnalysisIssue.timeframe]).
_TimelineBucket _bucketForIssue(AnalysisIssue issue) {
  switch (issue.timeframe) {
    case FindingTimeframe.today:
      return _TimelineBucket.today;
    case FindingTimeframe.within30Days:
      return _TimelineBucket.days30;
    case FindingTimeframe.within6Months:
      return _TimelineBucket.months6;
    case FindingTimeframe.within12Months:
      return _TimelineBucket.months12;
  }
}

String _bucketTitle(_TimelineBucket b) {
  switch (b) {
    case _TimelineBucket.today:
      return 'Today';
    case _TimelineBucket.days30:
      return 'Within 30 Days';
    case _TimelineBucket.months6:
      return '6 Months';
    case _TimelineBucket.months12:
      return '12 Months';
  }
}

String _bucketHint(_TimelineBucket b) {
  switch (b) {
    case _TimelineBucket.today:
      return 'Act now, or take a closer photo if unsure';
    case _TimelineBucket.days30:
      return 'Schedule a look this month';
    case _TimelineBucket.months6:
      return 'Plan with seasonal exterior work';
    case _TimelineBucket.months12:
      return 'Monitor and bundle with maintenance';
  }
}

String _bucketEmptyState(_TimelineBucket b) {
  switch (b) {
    case _TimelineBucket.today:
    case _TimelineBucket.days30:
      return 'No urgent action';
    case _TimelineBucket.months6:
    case _TimelineBucket.months12:
      return 'No planned work';
  }
}

class AnalysisReportScreen extends StatefulWidget {
  final List<CapturePhoto> photos;
  final AnalysisReport report;
  final String? savedReportId;

  const AnalysisReportScreen({
    super.key,
    required this.photos,
    required this.report,
    this.savedReportId,
  });

  @override
  State<AnalysisReportScreen> createState() => _AnalysisReportScreenState();
}

class _AnalysisReportScreenState extends State<AnalysisReportScreen>
    with TickerProviderStateMixin {
  final ReportPdfService _pdfService = ReportPdfService();
  bool _pdfBusy = false;
  bool _reanalyzing = false;

  late List<CapturePhoto> _photos;
  late AnalysisReport _report;
  String? _savedReportId;
  String? _retakeBanner;

  late final AnimationController _entranceController;

  late final Animation<double> _scoreFade;
  late final Animation<double> _statsFade;
  late final Animation<double> _severityFade;
  late final Animation<double> _headerFade;
  late final List<Animation<double>> _issueFades;
  late final Animation<double> _footerFade;

  TwinZone _selectedZone = TwinZone.none;
  bool _overviewExpanded = false;

  final _scrollController = ScrollController();
  final _findingsKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _photos = List<CapturePhoto>.from(widget.photos);
    _report = widget.report.copyWith(
      issues: FindingRetakeService.rebindIssues(
        issues: widget.report.issues,
        photos: _photos,
      ),
    );
    _savedReportId = widget.savedReportId;
    unawaited(
      FindingFeedbackStore.instance.ensureLoaded().then((_) {
        if (mounted) setState(() {});
      }),
    );
    final issueCount = max(1, _report.issues.length);
    final totalSlots = 4 + issueCount + 1;

    _entranceController = AnimationController(
      vsync: this,
      duration: Duration(milliseconds: 520 + totalSlots * 140),
    );

    Animation<double> slot(int index) {
      final start = (index / totalSlots) * 0.85;
      final end = ((index + 1.15) / totalSlots).clamp(0.0, 1.0);
      return CurvedAnimation(
        parent: _entranceController,
        curve: Interval(start, end, curve: Curves.easeOutCubic),
      );
    }

    _scoreFade = slot(0);
    _statsFade = slot(1);
    _severityFade = slot(2);
    _headerFade = slot(3);
    _issueFades = List.generate(issueCount, (i) => slot(4 + i));
    _footerFade = slot(4 + issueCount);

    unawaited(_entranceController.forward());
  }

  @override
  void dispose() {
    _entranceController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  CapturePhoto? _photoForIssue(AnalysisIssue issue, {int? fallbackIndex}) {
    return FindingRetakeService.primaryEvidencePhoto(
      issue: issue,
      photos: _photos,
      fallbackIndex: fallbackIndex,
    );
  }

  void _openSurfaceEvidence(
    AnalysisIssue issue, {
    int? issueIndex,
    int? photoIndex,
    int? focusPhotoIndex,
  }) {
    final shot = _photoForIssue(issue, fallbackIndex: photoIndex);
    final findingIndex = issueIndex != null ? issueIndex + 1 : null;
    final rematchedAway =
        shot != null &&
        issue.photoIndex != null &&
        issue.photoIndex != shot.index;
    final evidenceIssue = rematchedAway
        ? issue.copyWith(clearHighlight: true)
        : issue;

    // Multi-angle: other exterior capture photos in the same session.
    // Primary is always a photo that supports the finding; others may be
    // related context only.
    final relatedPhotos = [
      for (final p in _photos)
        if ((shot == null || p.index != shot.index) &&
            !FindingRetakeService.looksNonExteriorPhoto(p))
          p,
    ].take(4).toList();
    final related = [
      for (final p in relatedPhotos)
        SurfaceEvidenceAngle(
          label: p.label,
          photo: p.file,
          supportsFinding: FindingRetakeService.photoSupportsIssue(issue, p),
        ),
    ];

    var initialAngleIndex = 0;
    if (focusPhotoIndex != null) {
      if (shot != null && shot.index == focusPhotoIndex) {
        initialAngleIndex = 0;
      } else {
        final ri = relatedPhotos.indexWhere((p) => p.index == focusPhotoIndex);
        if (ri >= 0) {
          initialAngleIndex = ri + (shot != null ? 1 : 0);
        }
      }
    }

    unawaited(
      showSurfaceEvidenceSheet(
        context: context,
        issue: evidenceIssue,
        photo: shot?.file,
        findingIndex: findingIndex,
        sourcePhotoLabel: shot?.label ?? issue.sourcePhotoDisplay,
        relatedAngles: related,
        initialAngleIndex: initialAngleIndex,
        timeline: _evidenceTimelineFor(issue),
        onRetake: _reanalyzing || _report.isFireMode
            ? null
            : () {
                Navigator.of(context).pop();
                unawaited(_retakeForIssue(issue));
              },
      ),
    );
  }

  /// Build a prior-scan timeline only when a comparable photo exists.
  SurfaceEvidenceTimeline? _evidenceTimelineFor(AnalysisIssue issue) {
    final prior = _priorSavedReport();
    if (prior == null) return null;

    final match = EvidenceTimelinePairing.matchPriorIssue(
      issue,
      prior.report.issues,
    );
    if (match == null) return null;

    final priorSaved = EvidenceTimelinePairing.priorEvidencePhoto(
      match: match,
      prior: prior,
    );
    if (priorSaved == null || priorSaved.bytes.isEmpty) return null;

    final currentPhoto = _photoForIssue(issue);
    if (!EvidenceTimelinePairing.isComparablePair(
      current: issue,
      currentPhoto: currentPhoto,
      prior: match,
      priorPhoto: priorSaved,
    )) {
      return null;
    }

    // A change in marked area only means something on the same photo slot.
    final areaDelta =
        EvidenceTimelinePairing.isSameSlot(currentPhoto, priorSaved)
        ? _highlightAreaDelta(issue.surfaceHighlight, match.surfaceHighlight)
        : null;

    final d = prior.createdAt;
    final priorDate = '${d.month}/${d.day}/${d.year.toString().substring(2)}';
    final priorHighlight = match.surfaceHighlight == Rect.zero
        ? null
        : match.surfaceHighlight;

    return SurfaceEvidenceTimeline(
      priorLabel: 'Prior scan',
      currentLabel: 'This scan',
      priorPhoto: XFile.fromData(
        priorSaved.bytes,
        name: 'prior_${priorSaved.index}.jpg',
        mimeType: 'image/jpeg',
      ),
      priorHighlight: priorHighlight,
      priorDateLabel: priorDate,
      currentDateLabel: 'Now',
      areaChangePercent: areaDelta,
    );
  }

  /// Report just older than the current saved id, else the second-newest.
  SavedReport? _priorSavedReport() {
    final reports = ReportStore.instance.reports;
    if (reports.length < 2) return null;

    final id = _savedReportId;
    if (id != null) {
      final idx = reports.indexWhere((r) => r.id == id);
      if (idx >= 0 && idx + 1 < reports.length) return reports[idx + 1];
    }
    return reports[1];
  }



  double? _highlightAreaDelta(Rect a, Rect b) {
    if (a == Rect.zero || b == Rect.zero) return null;
    final old = b.width * b.height;
    if (old <= 0.0001) return null;
    final cur = a.width * a.height;
    return ((cur - old) / old) * 100;
  }

  void _openSurfaceEvidenceForPhoto(int photoIndex) {
    if (photoIndex >= 0 &&
        photoIndex < _photos.length &&
        FindingRetakeService.looksNonExteriorPhoto(_photos[photoIndex])) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'This photo is not an exterior surface, so it is not used as evidence.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final issues = _report.issues;
    if (issues.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('No surface findings linked to this photo yet.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
      return;
    }

    final photo = _photos[photoIndex];
    final matched = FindingRetakeService.bestIssueForPhoto(
      photo: photo,
      issues: issues,
    );
    if (matched != null) {
      final issueIndex = issues.indexOf(matched);
      _openSurfaceEvidence(
        matched,
        issueIndex: issueIndex >= 0 ? issueIndex : 0,
        photoIndex: photoIndex,
      );
      return;
    }

    // This frame does not support any listed finding (e.g. a roof photo
    // next to a grade-only drainage note). Open the first finding with
    // this photo as related context — not as proof.
    _openSurfaceEvidence(
      issues.first,
      issueIndex: 0,
      focusPhotoIndex: photoIndex,
    );
  }

  Widget _reveal(Animation<double> animation, Widget child) {
    return AnimatedBuilder(
      animation: animation,
      builder: (context, _) {
        final t = animation.value;
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset(0, 16 * (1 - t)),
            child: Transform.scale(
              scale: 0.97 + (0.03 * t),
              alignment: Alignment.topCenter,
              child: child,
            ),
          ),
        );
      },
    );
  }

  Color _severityColor(String severity) {
    switch (severity) {
      case 'High':
        return _Lux.danger;
      case 'Medium':
        return _Lux.gold;
      default:
        return _Lux.emerald;
    }
  }

  void _requestQuote() {
    if (!QuoteSubmitConfig.isConfigured) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Quote email is not configured in this build. '
            'You can still share a PDF, or save a local pro lead from the form’s offline option.',
          ),
          behavior: SnackBarBehavior.floating,
          duration: Duration(seconds: 5),
        ),
      );
    }
    unawaited(
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) => RequestQuoteScreen(
            report: _report,
            photos: _photos,
            savedReportId: _savedReportId,
          ),
        ),
      ),
    );
  }

  Future<void> _markFindingWrong(AnalysisIssue issue) async {
    await FindingFeedbackStore.instance.markWrong(
      reportId: _savedReportId,
      title: issue.homeownerTitle,
      location: issue.location,
    );
    if (!mounted) return;
    setState(() {});
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'Thanks — marked as looks wrong. Stored only on this device for calibration.',
        ),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: 3),
      ),
    );
  }

  CaptureShotId _slotForIssue(AnalysisIssue issue) {
    return FindingRetakeService.preferredSlot(
      issue,
      boundPhoto: _photoForIssue(issue),
    );
  }

  Future<void> _retakePhotos() async {
    if (_reanalyzing) return;
    final args = <String, dynamic>{
      'seed': _photos,
    };
    if (_report.isSinglePhotoScan) {
      args['singlePhotoMode'] = true;
      if (_photos.isNotEmpty && _photos.first.slotId != null) {
        args['focus'] = _photos.first.slotId;
      }
    }
    await Navigator.of(context).pushNamed('/guided-capture', arguments: args);
  }

  Future<void> _retakeForIssue(AnalysisIssue issue) async {
    if (_reanalyzing) return;
    final focus = _slotForIssue(issue);
    final result = await Navigator.of(context).pushNamed(
      '/guided-capture',
      arguments: {
        'seed': _photos,
        'focus': focus,
        'retakeMode': true,
        'findingTitle': issue.title,
      },
    );
    if (!mounted) return;
    if (result is! List<CapturePhoto> || result.isEmpty) return;
    await _reanalyzeAfterRetake(result, previousIssue: issue);
  }

  Future<void> _reanalyzeAfterRetake(
    List<CapturePhoto> photos, {
    required AnalysisIssue previousIssue,
  }) async {
    if (_reanalyzing) return;
    setState(() {
      _reanalyzing = true;
      _retakeBanner = null;
    });

    final before = _report;
    try {
      final report = await ExteriorAnalysisService().analyzeCapture(photos);
      final saved = await ReportStore.instance.saveFromCapture(
        report: report,
        photos: photos,
        id: _savedReportId,
      );
      if (!mounted) return;
      final summary = FindingRetakeService.changeSummary(
        before: before,
        after: report,
        previousIssue: previousIssue,
      );
      setState(() {
        _photos = photos;
        _report = report.copyWith(
          issues: FindingRetakeService.rebindIssues(
            issues: report.issues,
            photos: photos,
          ),
        );
        _savedReportId = saved.id;
        _retakeBanner = summary;
        _reanalyzing = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(summary),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 6),
        ),
      );
    } on AiCheckUnavailableException catch (e) {
      // The earlier report stays as it was.
      if (!mounted) return;
      setState(() => _reanalyzing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.userMessage),
          backgroundColor: Colors.orange.shade800,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 10),
        ),
      );
    } on NoHomeInPhotosException catch (e) {
      // The earlier report stays as it was.
      if (!mounted) return;
      setState(() => _reanalyzing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.userMessage),
          backgroundColor: Colors.orange.shade800,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 10),
        ),
      );
    } on StorageFullException catch (e) {
      if (!mounted) return;
      setState(() => _reanalyzing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(e.userMessage),
          backgroundColor: Colors.orange.shade800,
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() => _reanalyzing = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Re-analysis failed: $e'),
          backgroundColor: Colors.red,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Future<void> _sharePdf({
    PdfExportAction action = PdfExportAction.share,
  }) async {
    if (_pdfBusy) return;
    setState(() => _pdfBusy = true);
    try {
      await _pdfService.export(_report, action: action, photos: _photos);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(_pdfService.successMessage(action)),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Could not share PDF: $e'),
          backgroundColor: Colors.red,
          behavior: SnackBarBehavior.floating,
        ),
      );
    } finally {
      if (mounted) setState(() => _pdfBusy = false);
    }
  }

  Future<void> _showPdfActions() async {
    if (_pdfBusy) return;
    final choice = await showModalBottomSheet<PdfExportAction>(
      context: context,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Text(
                    'Share screening PDF',
                    style: Theme.of(ctx).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
                ListTile(
                  leading: const Icon(Icons.ios_share_rounded),
                  title: const Text('Share / download PDF'),
                  subtitle: const Text('Send the file or save it to Downloads'),
                  onTap: () => Navigator.pop(ctx, PdfExportAction.share),
                ),
                ListTile(
                  leading: const Icon(Icons.print_outlined),
                  title: const Text('Print / preview'),
                  subtitle: const Text('Open the system print dialog'),
                  onTap: () => Navigator.pop(ctx, PdfExportAction.print),
                ),
                const SizedBox(height: 4),
              ],
            ),
          ),
        );
      },
    );
    if (choice == null || !mounted) return;
    await _sharePdf(action: choice);
  }

  List<AnalysisIssue> get _orderedIssues => _report.issuesByPriority;

  /// Whether picking a house area narrows the findings list. Never in fire
  /// mode: tapping the fire finding would hide the hazards listed after it.
  bool get _listFiltered =>
      _selectedZone != TwinZone.none && !_report.isFireMode;

  List<AnalysisIssue> get _zoneIssues =>
      _orderedIssues
      .where((i) => i.relatedZones.contains(_selectedZone))
      .toList();

  List<AnalysisIssue> get _visibleIssues =>
      _listFiltered ? _zoneIssues : _orderedIssues;

  void _onTwinZoneSelected(TwinZone zone) {
    final next = _selectedZone == zone ? TwinZone.none : zone;
    setState(() => _selectedZone = next);
    if (next == TwinZone.none) return;
    final hasFinding = _orderedIssues.any((i) => i.relatedZones.contains(next));
    if (hasFinding) _scrollToFindings();
  }

  void _highlightZoneForIssue(AnalysisIssue issue) {
    if (issue.twinZone == TwinZone.none) return;
    if (issue.relatedZones.contains(_selectedZone)) return;
    setState(() => _selectedZone = issue.twinZone);
  }

  void _scrollToFindings() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _findingsKey.currentContext;
      if (ctx == null || !ctx.mounted) return;
      unawaited(
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 420),
          curve: Curves.easeOutCubic,
          alignment: 0.08,
        ),
      );
    });
  }

  void _selectFindingFromPlan(AnalysisIssue issue, int issueIndex) {
    setState(() {
      if (issue.twinZone != TwinZone.none) {
        _selectedZone = issue.twinZone;
      }
    });
    _openSurfaceEvidence(issue, issueIndex: issueIndex);
  }

  String _zoneLabel(TwinZone zone) => zone.surfaceLabel;

  ScoreComparison? _scoreComparison() {
    final id = _savedReportId;
    if (id == null) return null;
    return ScoreComparison.forSavedReport(
      reportId: id,
      reports: ReportStore.instance.reports,
      liveScore: _report.overallScore,
    );
  }

  SavedReport? _otherCompareReport(ScoreComparison comparison) {
    final id = _savedReportId;
    if (id == null) return null;
    final reports = ReportStore.instance.reports;
    if (reports.length < 2) return null;
    final idx = reports.indexWhere((r) => r.id == id);
    if (idx < 0) return null;
    if (idx == 0) return reports[1];
    return reports.first;
  }

  Future<void> _openComparedReport(SavedReport other) async {
    if (!mounted) return;
    await Navigator.of(context).pushNamed('/saved-report', arguments: other);
  }

  bool _photoHasFindings(CapturePhoto shot) {
    final shotLabel = shot.label.toLowerCase();
    for (final i in _report.issues) {
      if (i.photoIndex == shot.index) return true;
      final label = i.sourcePhotoLabel.trim().toLowerCase();
      if (label.isNotEmpty && label == shotLabel) return true;
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final report = _report;
    final allIssues = _orderedIssues;
    final issues = _visibleIssues;
    final scoreColor = reportHealthColorFor(report);
    final scoreCompare = _scoreComparison();
    final compareOther = scoreCompare == null
        ? null
        : _otherCompareReport(scoreCompare);
    // Index once so finding cards stay O(n) instead of indexOf each row.
    final globalIndexByIssue = <AnalysisIssue, int>{
      for (var i = 0; i < allIssues.length; i++) allIssues[i]: i,
    };

    return Scaffold(
      backgroundColor: _Lux.bg,
      appBar: AppBar(
        backgroundColor: _Lux.bg.withValues(alpha: 0.92),
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0.5,
        title: Text(
          'Home Health',
          style: GoogleFonts.inter(
            fontWeight: FontWeight.w600,
            fontSize: 17,
            letterSpacing: -0.25,
            color: _Lux.charcoal,
          ),
        ),
        iconTheme: const IconThemeData(color: _Lux.charcoal),
        actionsIconTheme: const IconThemeData(color: _Lux.charcoalMid),
        actions: [
          if (_pdfBusy || _reanalyzing)
            const Padding(
              padding: EdgeInsets.only(right: 16),
              child: Center(
                child: SizedBox(
                  width: 20,
                  height: 20,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            )
          else ...[
            IconButton(
              icon: const Icon(Icons.ios_share_rounded),
              tooltip: 'Share PDF',
              onPressed: () => _sharePdf(action: PdfExportAction.share),
            ),
            IconButton(
              icon: const Icon(Icons.more_vert_rounded),
              tooltip: 'PDF options',
              onPressed: _showPdfActions,
            ),
          ],
        ],
      ),
      // Share and quote stay on screen while the report scrolls, instead of
      // waiting at the very end of a long page.
      bottomNavigationBar: _buildActionBar(),
      body: Stack(
        children: [
          // Ambient depth
          Positioned(
            top: -80,
            right: -60,
            child: IgnorePointer(
              child: Container(
                width: 240,
                height: 240,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      _Lux.emerald.withValues(alpha: 0.08),
                      _Lux.emerald.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          Positioned(
            top: 220,
            left: -100,
            child: IgnorePointer(
              child: Container(
                width: 260,
                height: 260,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  gradient: RadialGradient(
                    colors: [
                      _Lux.navy.withValues(alpha: 0.05),
                      _Lux.navy.withValues(alpha: 0),
                    ],
                  ),
                ),
              ),
            ),
          ),
          SingleChildScrollView(
            controller: _scrollController,
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 56),
            physics: const BouncingScrollPhysics(
              parent: AlwaysScrollableScrollPhysics(),
            ),
            child: Center(
              child: ConstrainedBox(
                // Phones fill the width; on a computer the report stays a
                // readable column instead of stretching across the screen.
                constraints: const BoxConstraints(maxWidth: 720),
                child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_retakeBanner != null) ...[
                  _buildRetakeBanner(),
                  const SizedBox(height: 16),
                ],
                // Safety before the score.
                if (report.isFireMode) ...[
                  const FireSafetyBanner(key: Key('fire-safety-banner')),
                  const SizedBox(height: 16),
                ],
                if (report.fireNotChecked) ...[
                  const FireNotCheckedNotice(key: Key('fire-not-checked')),
                  const SizedBox(height: 16),
                ],
                // House → Health
                _reveal(
                  _scoreFade,
                  _buildPropertyHero(report, scoreColor),
                ),
                if (scoreCompare != null) ...[
                  const SizedBox(height: 14),
                  _reveal(
                    _scoreFade,
                    ScoreCompareStrip(
                      comparison: scoreCompare,
                      onOpenOther: compareOther == null
                          ? null
                          : () => _openComparedReport(compareOther),
                      otherActionLabel: compareOther == null
                          ? null
                          : scoreCompare.toLabel == 'Latest scan'
                          ? 'Open latest scan'
                          : 'Open last scan',
                    ),
                  ),
                ],
                if (report.aiReviewNote.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _reveal(_statsFade, _buildAiReviewNote(report.aiReviewNote)),
                ],
                if (report.usedAiReview) ...[
                  const SizedBox(height: 12),
                  _reveal(
                    _statsFade,
                    _buildCheckedByLine(report.checkedByShortLine),
                  ),
                ],
                if (report.isSinglePhotoScan) ...[
                  const SizedBox(height: 12),
                  _reveal(_statsFade, _buildQuickScanNote()),
                ],
                // Nobody should go back for a closer photo of a burned house.
                if (report.hasLimitedVisibility && !report.isFireMode) ...[
                  const SizedBox(height: 14),
                  _reveal(
                    _statsFade,
                    CloserPhotoTipCard(onRetake: _retakePhotos),
                  ),
                ],
                // What Matters
                const SizedBox(height: 28),
                KeyedSubtree(
                  key: _findingsKey,
                  child: _reveal(
                    _headerFade,
                    _sectionLabel(
                      _listFiltered
                          ? _zoneLabel(_selectedZone)
                          : 'What matters',
                      allIssues.isEmpty ? 'None' : '${issues.length}',
                    ),
                  ),
                ),
                const SizedBox(height: 6),
                _reveal(
                  _headerFade,
                  Text(
                    allIssues.isEmpty
                        ? 'Nothing elevated from this screening pass.'
                        : _listFiltered
                        ? 'Findings on the ${_zoneLabel(_selectedZone).toLowerCase()}.'
                        : 'Each observation, with the photo evidence behind it.',
                    style: GoogleFonts.inter(
                      fontSize: 13.5,
                      height: 1.4,
                      color: _Lux.muted,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                if (allIssues.isEmpty)
                  _reveal(_issueFades.first, _buildEmptyIssuesCard())
                else if (issues.isEmpty)
                  _reveal(_issueFades.first, _buildNoZoneMatchCard())
                else
                  ...List.generate(issues.length, (index) {
                    final issue = issues[index];
                    final globalIndex = globalIndexByIssue[issue] ?? index;
                    final fadeIndex = globalIndex.clamp(
                      0,
                      _issueFades.length - 1,
                    );
                    return _reveal(
                      _issueFades[fadeIndex],
                      _buildFindingCard(issue, globalIndex + 1),
                    );
                  }),
                // Evidence photos
                if (_photos.isNotEmpty) ...[
                  const SizedBox(height: 28),
                  _reveal(_severityFade, _buildPhotoGallery()),
                ],
                // Timeline: only when findings fall in more than one bucket.
                // With one bucket it would just repeat the cards above.
                // In fire mode everything else waits, so there is no schedule.
                if (!report.isFireMode &&
                    _timelineAddsSomething(allIssues)) ...[
                  const SizedBox(height: 28),
                  _reveal(
                    _severityFade,
                    _buildTimelineSection(allIssues, globalIndexByIssue),
                  ),
                ],
                // Planning range — subordinate
                const SizedBox(height: 22),
                _reveal(_footerFade, _buildCostSummary(report)),
                const SizedBox(height: 22),
                _reveal(_footerFade, _buildCollapsibleOverview(report)),
                const SizedBox(height: 16),
                _reveal(_footerFade, _buildDisclaimerCard()),
                if (!QuoteSubmitConfig.isConfigured && kDebugMode) ...[
                  const SizedBox(height: 24),
                  _buildDevQuoteNote(),
                ],
              ],
                ),
              ),
            ),
          ),
          if (_reanalyzing)
            Positioned.fill(
              child: ColoredBox(
                color: Colors.black.withValues(alpha: 0.28),
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 18,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 28,
                          height: 28,
                          child: CircularProgressIndicator(strokeWidth: 2.5),
                        ),
                        const SizedBox(height: 14),
                        Text(
                          'Re-running screening…',
                          style: GoogleFonts.inter(
                            fontWeight: FontWeight.w700,
                            fontSize: 14.5,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _sectionLabel(String title, String badge) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Expanded(
          child: Text(
            title,
            style: GoogleFonts.inter(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: _Lux.charcoal,
              letterSpacing: -0.45,
              height: 1.2,
            ),
          ),
        ),
        Text(
          badge,
          style: GoogleFonts.inter(
            fontSize: 13.5,
            fontWeight: FontWeight.w600,
            color: _Lux.muted,
          ),
        ),
      ],
    );
  }

  Widget _buildRetakeBanner() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
      decoration: BoxDecoration(
        color: _Lux.emeraldMist.withValues(alpha: 0.85),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: _Lux.emerald.withValues(alpha: 0.14),
          width: 0.75,
        ),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 2),
            child: Icon(
              Icons.check_circle_outline_rounded,
              color: _Lux.emerald,
              size: 18,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              _retakeBanner!,
              style: GoogleFonts.inter(
                fontSize: 14,
                height: 1.45,
                fontWeight: FontWeight.w500,
                color: _Lux.emeraldDeep,
              ),
            ),
          ),
          IconButton(
            visualDensity: VisualDensity.compact,
            onPressed: () => setState(() => _retakeBanner = null),
            icon: const Icon(Icons.close, size: 18),
          ),
        ],
      ),
    );
  }

  /// House first, then a restrained health readout.
  Widget _buildPropertyHero(AnalysisReport report, Color scoreColor) {
    final label = reportHealthLabelFor(report);
    final isDemo = report.analysisSource.toLowerCase().contains('demo');
    final marked = report.markedTwinZones;
    final width = MediaQuery.sizeOf(context).width;
    // The house is a filter by area now, not the headline, so it is smaller.
    final twinSize = (width - 56).clamp(180.0, 220.0);
    final ordered = _orderedIssues;
    final worst = ordered.isEmpty ? null : ordered.first;
    final worstPhoto = worst == null ? null : _photoForIssue(worst);
    final cueZones = <TwinZone>[
      TwinZone.roof,
      TwinZone.siding,
      TwinZone.gutters,
      TwinZone.foundation,
      if (marked.contains(TwinZone.windows)) TwinZone.windows,
    ];
    final zoneFindings = _selectedZone == TwinZone.none
        ? const <AnalysisIssue>[]
        : _zoneIssues;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 18, 16, 20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(26),
        border: Border.all(
          color: _Lux.emerald.withValues(alpha: 0.12),
          width: 1,
        ),
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            _Lux.surface,
            _Lux.emeraldMist.withValues(alpha: 0.42),
            _Lux.navyMist.withValues(alpha: 0.32),
          ],
          stops: const [0.0, 0.58, 1.0],
        ),
        boxShadow: _Lux.softShadow(intensity: 1.05),
      ),
      child: Column(
        children: [
          // The answer first: score, what needs doing, and the photo that
          // shows the worst of it.
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      isDemo ? 'Demo · Your home' : 'Your home',
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: _Lux.muted,
                        letterSpacing: 0.4,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: '${report.overallScore}',
                            style: GoogleFonts.inter(
                              fontSize: 40,
                              fontWeight: FontWeight.w700,
                              color: _Lux.charcoal,
                              letterSpacing: -1.2,
                              height: 1.0,
                            ),
                          ),
                          TextSpan(
                            text: '  ',
                            style: GoogleFonts.inter(fontSize: 18),
                          ),
                          TextSpan(
                            text: label,
                            style: GoogleFonts.inter(
                              fontSize: 19,
                              fontWeight: FontWeight.w700,
                              color: scoreColor,
                              letterSpacing: -0.35,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      report.heroVerdict,
                      key: const Key('report-verdict'),
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                        fontSize: 15,
                        height: 1.4,
                        fontWeight: FontWeight.w600,
                        color: _Lux.charcoalMid,
                        letterSpacing: -0.15,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      AnalysisReport.screeningBadge,
                      style: GoogleFonts.inter(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w500,
                        color: _Lux.muted,
                      ),
                    ),
                  ],
                ),
              ),
              if (worst != null && worstPhoto != null) ...[
                const SizedBox(width: 14),
                _heroWorstPhoto(worst, worstPhoto),
              ],
            ],
          ),
          const SizedBox(height: 16),
          Divider(height: 1, color: _Lux.border.withValues(alpha: 0.8)),
          const SizedBox(height: 12),
          DigitalTwinHouse(
            size: twinSize,
            selectedZone: _selectedZone,
            onZoneSelected: _onTwinZoneSelected,
            autoRotate: false,
            showMarkers: marked.isNotEmpty,
            markedZones: marked,
            zoneLevels: _zoneLevels(ordered),
            pins: _pinsFor(ordered),
          ),
          if (_selectedZone == TwinZone.none) ...[
            const SizedBox(height: 6),
            Text(
              TwinZoneCopy.tapHelper,
              key: const Key('twin-tap-helper'),
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 13,
                height: 1.35,
                fontWeight: FontWeight.w500,
                color: _Lux.body,
              ),
            ),
          ],
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            alignment: WrapAlignment.center,
            children: [
              for (final z in cueZones)
                _zoneCueChip(
                  z,
                  marked.contains(z),
                  dotColor: _zoneLevels(ordered)[z]?.color,
                ),
            ],
          ),
          if (ordered.isNotEmpty) ...[
            const SizedBox(height: 10),
            _twinLegend(),
          ],
          if (_selectedZone != TwinZone.none) ...[
            const SizedBox(height: 12),
            _twinFindingBridge(zoneFindings),
          ],
        ],
      ),
    );
  }

  /// What the house colours mean.
  Widget _twinLegend() {
    Widget item(Color c, String label, {bool outline = false}) => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: outline ? Colors.white : c,
            shape: BoxShape.circle,
            border: Border.all(color: c, width: outline ? 1.5 : 0),
          ),
        ),
        const SizedBox(width: 6),
        Text(
          label,
          style: GoogleFonts.inter(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: _Lux.body,
          ),
        ),
      ],
    );
    return Wrap(
      key: const Key('twin-legend'),
      alignment: WrapAlignment.center,
      spacing: 16,
      runSpacing: 6,
      children: [
        item(twinActNowColor, 'Act now'),
        item(twinWatchColor, 'Watch'),
        item(twinFineColor, 'Looks fine', outline: true),
      ],
    );
  }

  /// The photo behind the top finding, beside the score. Tapping it opens
  /// that finding's evidence.
  Widget _heroWorstPhoto(AnalysisIssue issue, CapturePhoto photo) {
    final size = MediaQuery.sizeOf(context).width < 360 ? 84.0 : 104.0;
    return Semantics(
      button: true,
      label: 'Photo of ${issue.homeownerTitle}',
      child: Material(
        key: const Key('report-worst-photo'),
        color: Colors.transparent,
        child: InkWell(
          onTap: () {
            _highlightZoneForIssue(issue);
            _openSurfaceEvidence(issue, issueIndex: 0);
          },
          borderRadius: BorderRadius.circular(18),
          child: Ink(
            width: size,
            height: size,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(18),
              border: Border.all(
                color: _severityColor(issue.severity).withValues(alpha: 0.6),
                width: 2,
              ),
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: PhotoThumb(photo: photo.file),
            ),
          ),
        ),
      ),
    );
  }

  /// [dotColor] matches the area's shade on the house when it has one.
  Widget _zoneCueChip(TwinZone zone, bool hasFinding, {Color? dotColor}) {
    final selected = _selectedZone == zone;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _onTwinZoneSelected(zone),
        borderRadius: BorderRadius.circular(99),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? _Lux.emerald : Colors.transparent,
            borderRadius: BorderRadius.circular(99),
            border: Border.all(
              color: selected
                  ? _Lux.emerald
                  : hasFinding
                  ? _Lux.gold.withValues(alpha: 0.28)
                  : _Lux.border.withValues(alpha: 0.85),
              width: selected ? 1.25 : 1,
            ),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: _Lux.emerald.withValues(alpha: 0.28),
                      blurRadius: 10,
                      offset: const Offset(0, 3),
                    ),
                  ]
                : null,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (hasFinding) ...[
                Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected ? Colors.white : (dotColor ?? _Lux.gold),
                  ),
                ),
                const SizedBox(width: 6),
              ],
              Text(
                _zoneLabel(zone),
                style: GoogleFonts.inter(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: selected
                      ? Colors.white
                      : hasFinding
                      ? _Lux.charcoalMid
                      : _Lux.muted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Compact zone summary under the twin — title + severity, or a calm empty.
  Widget _twinFindingBridge(List<AnalysisIssue> zoneFindings) {
    if (zoneFindings.isEmpty) {
      return Text(
        TwinZoneCopy.noIssuesLine(_selectedZone),
        key: const Key('twin-zone-empty'),
        textAlign: TextAlign.center,
        style: GoogleFonts.inter(
          fontSize: 13,
          height: 1.4,
          fontWeight: FontWeight.w500,
          color: _Lux.muted,
        ),
      );
    }

    final first = zoneFindings.first;
    final extra = zoneFindings.length - 1;
    final sevColor = _severityColor(first.severity);

    return Material(
      key: const Key('twin-zone-summary'),
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          final idx = _orderedIssues.indexOf(first);
          _openSurfaceEvidence(first, issueIndex: idx >= 0 ? idx : 0);
        },
        borderRadius: BorderRadius.circular(14),
        child: Container(
          width: double.infinity,
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          decoration: BoxDecoration(
            color: _Lux.surface.withValues(alpha: 0.92),
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _Lux.border.withValues(alpha: 0.9)),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: sevColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(99),
                    ),
                    child: Text(
                      first.severity,
                      style: GoogleFonts.inter(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: sevColor,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      first.homeownerTitle,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                        color: _Lux.charcoal,
                        height: 1.3,
                      ),
                    ),
                  ),
                ],
              ),
              if (first.twinZone != _selectedZone) ...[
                const SizedBox(height: 6),
                Text(
                  TwinZoneCopy.relatedLine(first.twinZone, _selectedZone),
                  key: const Key('twin-zone-related'),
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    height: 1.35,
                    fontWeight: FontWeight.w500,
                    color: _Lux.body,
                  ),
                ),
              ],
              if (extra > 0) ...[
                const SizedBox(height: 6),
                Text(
                  extra == 1
                      ? '+1 more on ${_zoneLabel(_selectedZone)}'
                      : '+$extra more on ${_zoneLabel(_selectedZone)}',
                  style: GoogleFonts.inter(
                    fontSize: 12,
                    fontWeight: FontWeight.w500,
                    color: _Lux.muted,
                  ),
                ),
              ],
              const SizedBox(height: 6),
              Text(
                first.planningCostLabel,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: GoogleFonts.inter(
                  fontSize: 12,
                  fontWeight: FontWeight.w500,
                  color: _Lux.muted,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                'View evidence →',
                style: GoogleFonts.inter(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                  color: _Lux.emeraldDeep,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Names the AI model that produced this report.
  Widget _buildCheckedByLine(String line) {
    return Row(
      key: const ValueKey('ai-review-checked-by'),
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        const Icon(Icons.verified_outlined, size: 16, color: _Lux.emeraldDeep),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            line,
            style: GoogleFonts.inter(
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
              color: _Lux.emeraldDeep,
            ),
          ),
        ),
      ],
    );
  }

  /// Shown when the AI photo check was on but could not run.
  Widget _buildAiReviewNote(String note) {
    return Container(
      key: const ValueKey('ai-review-note'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFEF2F2),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: const Color(0xFFDC2626).withValues(alpha: 0.25),
          width: 0.75,
        ),
      ),
      child: Text(
        note,
        style: GoogleFonts.inter(
          fontSize: 13,
          height: 1.45,
          color: _Lux.body,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  Widget _buildQuickScanNote() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: _Lux.gold.withValues(alpha: 0.2),
          width: 0.75,
        ),
      ),
      child: Text(
        _report.isFireMode
            ? 'Quick Scan · one photo only. Other sides of the house are not '
                  'covered. Don’t go back for more photos until it is safe.'
            : 'Quick Scan · one photo only. Other elevations are not covered — '
                  'treat findings as a first look. Run a Full Scan for multi-angle confidence.',
        style: GoogleFonts.inter(
          fontSize: 13,
          height: 1.45,
          color: _Lux.body,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  /// "Act now" only for a finding to handle today that needs no closer
  /// photo; everything else is "Watch". The house diagram, its legend and
  /// the card accents all use this.
  TwinLevel _levelFor(AnalysisIssue issue) =>
      issue.isActNow
      ? TwinLevel.actNow
      : TwinLevel.watch;

  Color _urgencyColor(AnalysisIssue issue) => _levelFor(issue).color;

  /// Worst level per area, for shading the house.
  Map<TwinZone, TwinLevel> _zoneLevels(List<AnalysisIssue> issues) {
    final out = <TwinZone, TwinLevel>{};
    for (final i in issues) {
      final l = _levelFor(i);
      for (final z in i.relatedZones) {
        if (z == TwinZone.none) continue;
        if (out[z] != TwinLevel.actNow) out[z] = l;
      }
    }
    return out;
  }

  final Map<int, GlobalKey> _cardKeys = {};
  GlobalKey _cardKey(int number) =>
      _cardKeys.putIfAbsent(number, () => GlobalKey(debugLabel: 'card-$number'));

  /// A pin tap scrolls to that finding's card, showing all findings first
  /// if an area filter would hide it.
  void _scrollToCard(int number) {
    if (_selectedZone != TwinZone.none) {
      setState(() => _selectedZone = TwinZone.none);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _cardKeys[number]?.currentContext;
      if (ctx == null || !ctx.mounted) return;
      unawaited(
        Scrollable.ensureVisible(
          ctx,
          duration: const Duration(milliseconds: 380),
          curve: Curves.easeOutCubic,
          alignment: 0.08,
        ),
      );
    });
  }

  List<TwinPin> _pinsFor(List<AnalysisIssue> ordered) => [
    for (final (i, issue) in ordered.indexed)
      if (issue.twinZone != TwinZone.none)
        TwinPin(
          number: i + 1,
          zone: issue.twinZone,
          level: _levelFor(issue),
          onTap: () => _scrollToCard(i + 1),
        ),
  ];

  /// Confidence is shown on a card only when it is low enough to matter.
  static const _showConfidenceBelow = 80;

  Widget _buildFindingCard(AnalysisIssue issue, int index) {
    final accent = _urgencyColor(issue);
    final photo = _photoForIssue(issue);
    final loc = issue.location.trim();
    final lowerLoc = loc.toLowerCase();
    final where = loc.isEmpty ||
            lowerLoc == 'general area' ||
            lowerLoc == 'capture set'
        ? issue.shortLocation
        : loc;
    final slotLabel = FindingRetakeService.slotCoachLabel(
      _slotForIssue(issue),
    ).toLowerCase();
    final markedWrong = FindingFeedbackStore.instance.isMarkedWrong(
      reportId: _savedReportId,
      title: issue.homeownerTitle,
      location: issue.location,
    );
    final selectedHere =
        _selectedZone != TwinZone.none &&
        issue.relatedZones.contains(_selectedZone);

    return Material(
      key: _cardKey(index),
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          _highlightZoneForIssue(issue);
          _openSurfaceEvidence(issue, issueIndex: index - 1);
        },
        borderRadius: BorderRadius.circular(20),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 220),
          margin: const EdgeInsets.only(bottom: 12),
          decoration: BoxDecoration(
            color: _Lux.surface,
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: selectedHere
                  ? _Lux.emerald.withValues(alpha: 0.35)
                  : _Lux.border,
              width: selectedHere ? 1.25 : 1,
            ),
            boxShadow: _Lux.softShadow(intensity: selectedHere ? 1.05 : 0.85),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                height: 3,
                color: accent.withValues(alpha: 0.85),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 16, 16, 14),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (photo != null) ...[
                          Stack(
                            clipBehavior: Clip.none,
                            children: [
                              ClipRRect(
                                borderRadius: BorderRadius.circular(12),
                                child: SizedBox(
                                  key: const Key('finding-card-photo'),
                                  width: 64,
                                  height: 64,
                                  child: PhotoThumb(photo: photo.file),
                                ),
                              ),
                              Positioned(
                                left: -6,
                                top: -6,
                                child: _numberBadge(index, accent),
                              ),
                            ],
                          ),
                          const SizedBox(width: 12),
                        ] else ...[
                          _numberBadge(index, accent),
                          const SizedBox(width: 10),
                        ],
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                issue.homeownerTitle,
                                softWrap: true,
                                maxLines: 3,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.inter(
                                  fontWeight: FontWeight.w600,
                                  fontSize: 16.5,
                                  color: _Lux.charcoal,
                                  height: 1.28,
                                  letterSpacing: -0.3,
                                ),
                              ),
                              const SizedBox(height: 5),
                              Text(
                                where,
                                softWrap: true,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: GoogleFonts.inter(
                                  color: _Lux.body,
                                  fontSize: 12.5,
                                  height: 1.35,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Text(
                      [
                        if (issue.confidence < _showConfidenceBelow)
                          '${issue.confidence}% sure',
                        issue.planningCostLabel,
                        if (issue.needsCloserPhoto) 'Closer photo helps',
                      ].join('  ·  '),
                      style: GoogleFonts.inter(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                        color: _Lux.muted,
                        height: 1.35,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      issue.companionNextStep,
                      softWrap: true,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.inter(
                        fontSize: 14,
                        height: 1.45,
                        color: _Lux.body,
                        fontWeight: FontWeight.w400,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'View evidence →',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.inter(
                              fontSize: 14.5,
                              fontWeight: FontWeight.w700,
                              color: _Lux.emeraldDeep,
                              letterSpacing: -0.2,
                            ),
                          ),
                        ),
                        // No sending people back to a burned house for photos.
                        if (!_report.isFireMode)
                        Tooltip(
                          message: 'Retake $slotLabel',
                          child: TextButton(
                            onPressed: _reanalyzing
                                ? null
                                : () => _retakeForIssue(issue),
                            style: _findingActionButtonStyle(_Lux.body),
                            child: Text(
                              'Retake',
                              maxLines: 1,
                              style: GoogleFonts.inter(
                                fontSize: 13,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: markedWrong
                              ? null
                              : () => _markFindingWrong(issue),
                          style: _findingActionButtonStyle(_Lux.body),
                          child: Text(
                            markedWrong ? 'Flagged' : 'Looks wrong',
                            maxLines: 1,
                            style: GoogleFonts.inter(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The finding's number, matching its pin on the house.
  Widget _numberBadge(int number, Color color) {
    return Container(
      key: ValueKey('card-number-$number'),
      width: 22,
      height: 22,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: 2),
      ),
      child: Text(
        '$number',
        style: GoogleFonts.inter(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          color: Colors.white,
          height: 1,
        ),
      ),
    );
  }

  ButtonStyle _findingActionButtonStyle(Color foreground) {
    return TextButton.styleFrom(
      foregroundColor: foreground,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
      visualDensity: VisualDensity.compact,
      minimumSize: Size.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
  }

  /// The timeline is worth showing only when findings fall in two or more
  /// buckets; otherwise it repeats the finding cards with empty rows.
  bool _timelineAddsSomething(List<AnalysisIssue> issues) =>
      {for (final i in issues) _bucketForIssue(i)}.length > 1;

  Widget _buildTimelineSection(
    List<AnalysisIssue> issues,
    Map<AnalysisIssue, int> globalIndexByIssue,
  ) {
    final buckets = <_TimelineBucket, List<AnalysisIssue>>{
      for (final b in _TimelineBucket.values) b: [],
    };
    for (final i in issues) {
      buckets[_bucketForIssue(i)]!.add(i);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionLabel('Recommended Timeline', ''),
        const SizedBox(height: 6),
        Text(
          'A maintenance plan for this property — tap an item to see the area and evidence.',
          style: GoogleFonts.inter(
            fontSize: 13.5,
            color: _Lux.muted,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 14),
        for (final b in _TimelineBucket.values)
          if (buckets[b]!.isNotEmpty) ...[
          _timelineRow(
            bucket: b,
            items: buckets[b]!,
            globalIndexByIssue: globalIndexByIssue,
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }

  Widget _timelineRow({
    required _TimelineBucket bucket,
    required List<AnalysisIssue> items,
    required Map<AnalysisIssue, int> globalIndexByIssue,
  }) {
    final accent = switch (bucket) {
      _TimelineBucket.today => _Lux.danger,
      _TimelineBucket.days30 => _Lux.gold,
      _TimelineBucket.months6 => const Color(0xFF0D9488),
      _TimelineBucket.months12 => _Lux.emerald,
    };

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: _Lux.card(radius: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: items.isEmpty ? _Lux.muted.withValues(alpha: 0.55) : accent,
                ),
              ),
              const SizedBox(width: 10),
              Text(
                _bucketTitle(bucket),
                style: GoogleFonts.inter(
                  fontSize: 14.5,
                  fontWeight: FontWeight.w700,
                  color: _Lux.charcoal,
                  letterSpacing: -0.15,
                ),
              ),
              const Spacer(),
              if (items.isNotEmpty)
                Text(
                  '${items.length}',
                  style: GoogleFonts.inter(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: _Lux.muted,
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            items.isEmpty ? _bucketEmptyState(bucket) : _bucketHint(bucket),
            style: GoogleFonts.inter(
              fontSize: 12.5,
              color: _Lux.muted,
              fontWeight: FontWeight.w500,
            ),
          ),
          if (items.isNotEmpty) ...[
            const SizedBox(height: 10),
            for (final issue in items.take(3))
              Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () => _selectFindingFromPlan(
                    issue,
                    globalIndexByIssue[issue] ?? 0,
                  ),
                  borderRadius: BorderRadius.circular(8),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Icon(
                            Icons.circle,
                            size: 5,
                            color: accent.withValues(alpha: 0.7),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            issue.homeownerTitle,
                            style: GoogleFonts.inter(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w500,
                              color: _Lux.charcoalMid,
                              height: 1.3,
                            ),
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 18,
                          color: _Lux.muted.withValues(alpha: 0.8),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (items.length > 3)
              Text(
                '+ ${items.length - 3} more',
                style: GoogleFonts.inter(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: _Lux.muted,
                ),
              ),
          ],
        ],
      ),
    );
  }

  Widget _buildPhotoGallery() {
    final photos = _photos;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _sectionLabel('Photos', '${photos.length}'),
        const SizedBox(height: 6),
        Text(
          'Photos with linked evidence open Surface Evidence.',
          style: GoogleFonts.inter(
            fontSize: 13,
            color: _Lux.muted,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 14),
        SizedBox(
          height: 108,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            itemCount: photos.length,
            separatorBuilder: (_, _) => const SizedBox(width: 12),
            itemBuilder: (context, index) {
              final shot = photos[index];
              final problem = _photoHasFindings(shot);
              final borderColor = problem
                  ? _Lux.emerald.withValues(alpha: 0.55)
                  : _Lux.border;

              return Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: () => _openSurfaceEvidenceForPhoto(shot.index),
                  borderRadius: BorderRadius.circular(16),
                  child: Ink(
                    width: 100,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: borderColor, width: 1.5),
                      boxShadow: _Lux.softShadow(intensity: 0.5),
                    ),
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(14.5),
                      child: Stack(
                        fit: StackFit.expand,
                        children: [
                          PhotoThumb(photo: shot.file),
                          if (problem)
                            Positioned(
                              top: 7,
                              right: 7,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 3,
                                ),
                                decoration: BoxDecoration(
                                  color: _Lux.emeraldDeep.withValues(alpha: 0.92),
                                  borderRadius: BorderRadius.circular(99),
                                ),
                                child: Text(
                                  'Evidence',
                                  style: GoogleFonts.inter(
                                    fontSize: 8.5,
                                    fontWeight: FontWeight.w700,
                                    color: Colors.white,
                                    letterSpacing: 0.15,
                                  ),
                                ),
                              ),
                            ),
                          Positioned(
                            left: 0,
                            right: 0,
                            bottom: 0,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 6,
                                vertical: 5,
                              ),
                              color: Colors.black.withValues(alpha: 0.5),
                              child: Text(
                                shot.shortLabel,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: GoogleFonts.inter(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                  color: Colors.white,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildCostSummary(AnalysisReport report) {
    if (report.isFireMode) return _buildFireEstimate(report);
    final withheld = CostCopy.isWithheldRange(report.estimatedRepairRange);
    final range = withheld
        ? CostCopy.withheld
        : CostCopy.compact(report.estimatedRepairRange);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: _Lux.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _Lux.border, width: 0.75),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            CostCopy.shortLabel,
            style: GoogleFonts.inter(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: _Lux.muted,
              letterSpacing: 0.15,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            range,
            style: GoogleFonts.inter(
              fontSize: 18,
              fontWeight: FontWeight.w600,
              color: _Lux.charcoalMid,
              letterSpacing: -0.35,
              height: 1.2,
            ),
          ),
          const SizedBox(height: 6),
          // One line is enough: the screening notice sits at the top of the
          // report and in the footer.
          Text(
            withheld ? CostCopy.footnote : CostCopy.inlineNote,
            style: GoogleFonts.inter(
              fontSize: 12,
              color: _Lux.muted,
              fontWeight: FontWeight.w500,
              height: 1.4,
            ),
          ),
        ],
      ),
    );
  }

  /// Fire mode: no total, and smaller priced items listed apart.
  Widget _buildFireEstimate(AnalysisReport report) {
    final other = report.fireOtherItems;
    TextStyle small({FontWeight weight = FontWeight.w500, Color? color}) =>
        GoogleFonts.inter(
          fontSize: 13,
          height: 1.4,
          fontWeight: weight,
          color: color ?? _Lux.body,
        );
    return Container(
      key: const Key('fire-estimate'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: _Lux.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _Lux.border, width: 0.75),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Estimate',
            style: small(weight: FontWeight.w600, color: _Lux.muted),
          ),
          const SizedBox(height: 4),
          Text(
            CostCopy.fireNotPriced,
            style: GoogleFonts.inter(
              fontSize: 15,
              fontWeight: FontWeight.w600,
              color: _Lux.charcoalMid,
              height: 1.35,
            ),
          ),
          if (other.isNotEmpty) ...[
            const SizedBox(height: 14),
            Text(
              CostCopy.fireOtherItemsTitle,
              style: small(weight: FontWeight.w700, color: _Lux.charcoal),
            ),
            const SizedBox(height: 6),
            for (final item in other)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: Text(item.title, style: small())),
                    const SizedBox(width: 12),
                    Text(item.range, style: small(weight: FontWeight.w600)),
                  ],
                ),
              ),
            const SizedBox(height: 2),
            Text(
              '${CostCopy.fireOtherItemsNote} ${CostCopy.inlineNote}',
              style: small(color: _Lux.muted),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildEmptyIssuesCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(26, 32, 26, 30),
      decoration: _Lux.card(),
      child: Column(
        children: [
          Container(
            width: 56,
            height: 56,
            decoration: BoxDecoration(
              color: _Lux.emerald.withValues(alpha: 0.1),
              shape: BoxShape.circle,
              border: Border.all(color: _Lux.emerald.withValues(alpha: 0.16)),
            ),
            child: const Icon(
              Icons.verified_rounded,
              color: _Lux.emerald,
              size: 26,
            ),
          ),
          const SizedBox(height: 16),
          Text(
            'Looking solid from these photos',
            textAlign: TextAlign.center,
            style: GoogleFonts.inter(
              fontWeight: FontWeight.w700,
              fontSize: 17,
              color: _Lux.charcoal,
              letterSpacing: -0.3,
            ),
          ),
          const SizedBox(height: 10),
          Text(
            'First Sign did not flag high-priority exterior defects. Keep seasonal maintenance, and re-scan after storms.',
            textAlign: TextAlign.center,
            style: GoogleFonts.inter(
              fontSize: 14.5,
              height: 1.45,
              color: _Lux.body,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNoZoneMatchCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(28),
      decoration: _Lux.card(radius: 20),
      child: Column(
        children: [
          const Icon(
            Icons.filter_alt_off_outlined,
            color: _Lux.muted,
            size: 28,
          ),
          const SizedBox(height: 12),
          Text(
            TwinZoneCopy.noIssuesLine(_selectedZone),
            textAlign: TextAlign.center,
            style: GoogleFonts.inter(
              fontWeight: FontWeight.w600,
              fontSize: 16,
              color: _Lux.charcoal,
            ),
          ),
          TextButton(
            onPressed: () => setState(() => _selectedZone = TwinZone.none),
            style: TextButton.styleFrom(foregroundColor: _Lux.emeraldDeep),
            child: const Text('Show all findings'),
          ),
        ],
      ),
    );
  }

  Widget _buildDisclaimerCard() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      decoration: BoxDecoration(
        color: _Lux.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: _Lux.border, width: 0.75),
      ),
      child: Text(
        AnalysisReport.screeningDisclaimer,
        style: GoogleFonts.inter(
          fontSize: 12.5,
          height: 1.5,
          color: _Lux.muted,
          fontWeight: FontWeight.w400,
        ),
      ),
    );
  }

  Widget _buildCollapsibleOverview(AnalysisReport report) {
    final chapters = report.storyChapters;
    const plainTitles = <String>[
      'Condition',
      'Priority',
      'What to do',
      'Why it matters',
    ];

    return Container(
      width: double.infinity,
      decoration: _Lux.card(),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            onTap: () => setState(() => _overviewExpanded = !_overviewExpanded),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 14, 16),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Full story',
                          style: GoogleFonts.inter(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: _Lux.charcoal,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Optional deeper read',
                          style: GoogleFonts.inter(
                            fontSize: 12.5,
                            color: _Lux.muted,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Icon(
                    _overviewExpanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    color: _Lux.muted,
                  ),
                ],
              ),
            ),
          ),
          if (_overviewExpanded) ...[
            const Divider(height: 1, thickness: 0.75, color: _Lux.border),
            Padding(
              padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (var i = 0; i < chapters.length; i++) ...[
                    if (i > 0) const SizedBox(height: 16),
                    Text(
                      i < plainTitles.length
                          ? plainTitles[i]
                          : chapters[i].title,
                      style: GoogleFonts.inter(
                        fontSize: 13.5,
                        fontWeight: FontWeight.w700,
                        color: _Lux.charcoal,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      chapters[i].body,
                      style: GoogleFonts.inter(
                        fontSize: 14,
                        height: 1.5,
                        color: _Lux.body,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// A note for whoever builds the app, not for homeowners: shown only in
  /// debug builds.
  Widget _buildDevQuoteNote() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _Lux.gold.withValues(alpha: 0.18)),
      ),
      child: Text(
        'Email delivery is not configured in this build. You can still '
        'share a PDF, or save a local contractor lead offline.',
        style: GoogleFonts.inter(
          fontSize: 13,
          height: 1.4,
          color: _Lux.body,
          fontWeight: FontWeight.w500,
        ),
      ),
    );
  }

  /// Pinned bar: get quotes (main action) and share the PDF.
  Widget _barSlot({
    required bool stacked,
    required int flex,
    required Widget child,
  }) => stacked
      ? SizedBox(width: double.infinity, child: child)
      : Expanded(flex: flex, child: child);

  Widget _buildActionBar() {
    final fire = _report.isFireMode;
    return Container(
      key: const Key('report-action-bar'),
      decoration: BoxDecoration(
        color: _Lux.surface,
        border: Border(
          top: BorderSide(color: _Lux.border.withValues(alpha: 0.9)),
        ),
        boxShadow: [
          BoxShadow(
            color: _Lux.charcoal.withValues(alpha: 0.05),
            blurRadius: 14,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
          // heightFactor 1: only as tall as the buttons. A plain Center
          // would stretch the bar over the whole screen.
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: Flex(
                // The fire label is too long to share a row on a phone.
                direction: fire ? Axis.vertical : Axis.horizontal,
                mainAxisSize: fire ? MainAxisSize.min : MainAxisSize.max,
                children: [
                  _barSlot(
                    stacked: fire,
                    flex: 3,
                    child: FilledButton.icon(
                      key: const Key('report-quote-button'),
                      onPressed: _requestQuote,
                      icon: const Icon(Icons.request_quote_rounded, size: 19),
                      label: Text(
                        fire ? FireRules.quoteAction : 'Request a quote',
                        overflow: TextOverflow.ellipsis,
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: _Lux.emeraldDeep,
                        foregroundColor: Colors.white,
                        minimumSize: const Size(0, 48),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        textStyle: GoogleFonts.inter(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  SizedBox(width: fire ? 0 : 10, height: fire ? 8 : 0),
                  _barSlot(
                    stacked: fire,
                    flex: 2,
                    child: OutlinedButton.icon(
                      key: const Key('report-share-button'),
                      onPressed: _pdfBusy
                          ? null
                          : () => _sharePdf(action: PdfExportAction.share),
                      icon: _pdfBusy
                          ? const SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.ios_share_rounded, size: 18),
                      label: Text(
                        _pdfBusy ? 'Preparing…' : 'Share PDF',
                        overflow: TextOverflow.ellipsis,
                      ),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: _Lux.charcoal,
                        minimumSize: const Size(0, 48),
                        side: const BorderSide(color: _Lux.border),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                        textStyle: GoogleFonts.inter(
                          fontSize: 14.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
