import 'dart:async' show Timer, unawaited;

import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import '../models/analysis_stage.dart';
import '../models/capture_models.dart';
import '../services/capture_draft_store.dart';
import '../services/exterior_analysis_service.dart';
import '../services/report_store.dart';
import '../services/storage_exception.dart';
import '../theme/app_lux.dart';
import '../widgets/closer_photo_tip.dart';
import '../widgets/photo_thumb.dart';
import 'analysis_report_screen.dart';

class PhotoReviewScreen extends StatefulWidget {
  final List<CapturePhoto> photos;

  /// Soft pre-analysis hint when a dark / low-detail frame was accepted.
  final bool lowDetailHint;

  const PhotoReviewScreen({
    super.key,
    required this.photos,
    this.lowDetailHint = false,
  });

  @override
  State<PhotoReviewScreen> createState() => _PhotoReviewScreenState();
}

class _PhotoReviewScreenState extends State<PhotoReviewScreen> {
  bool _analyzing = false;

  /// Bumped on every run and on Cancel, so a late answer from a cancelled
  /// run is ignored instead of opening a report.
  int _runId = 0;
  AnalysisStage? _stage;
  DateTime? _startedAt;

  /// Why the last run stopped, shown on the screen until the next try.
  String? _error;

  bool get _isQuickScan => widget.photos.length == 1;

  Future<void> _runAnalysis() async {
    if (_analyzing) return;
    final runId = ++_runId;
    setState(() {
      _analyzing = true;
      _error = null;
      _stage = AnalysisStage.readingPhotos;
      _startedAt = DateTime.now();
    });

    void onStage(AnalysisStage stage) {
      if (!mounted || runId != _runId) return;
      setState(() => _stage = stage);
    }

    try {
      final report = await ExteriorAnalysisService().analyzeCapture(
        widget.photos,
        onStage: onStage,
      );
      if (!mounted || runId != _runId) return;
      // Persist for homeowner history (photos compressed).
      final saved = await ReportStore.instance.saveFromCapture(
        report: report,
        photos: widget.photos,
      );
      // Analysis finished — drop in-progress capture draft.
      await CaptureDraftStore.instance.clear();
      if (!mounted) return;
      if (runId != _runId) return;

      final route = PageRouteBuilder<void>(
        transitionDuration: Duration(milliseconds: _isQuickScan ? 480 : 320),
        reverseTransitionDuration: const Duration(milliseconds: 280),
        pageBuilder: (context, animation, secondaryAnimation) {
          return AnalysisReportScreen(
            photos: widget.photos,
            report: report,
            savedReportId: saved.id,
          );
        },
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          final curved = CurvedAnimation(
            parent: animation,
            curve: Curves.easeOutCubic,
          );
          return FadeTransition(
            opacity: curved,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: Offset(0, _isQuickScan ? 0.04 : 0.02),
                end: Offset.zero,
              ).animate(curved),
              child: child,
            ),
          );
        },
      );
      unawaited(Navigator.push(context, route));
    } on AiCheckUnavailableException catch (e) {
      // No report and nothing saved: the photos and draft stay so the
      // homeowner can run the same scan again.
      _showError(runId, e.userMessage);
    } on NoHomeInPhotosException catch (e) {
      _showError(runId, e.userMessage);
    } on StorageFullException catch (e) {
      _showError(runId, e.userMessage);
    } catch (e) {
      _showError(
        runId,
        'Something went wrong while checking your photos, so there’s no '
        'result yet. Your photos are still here. Details: $e',
      );
    } finally {
      if (mounted && runId == _runId) {
        setState(() {
          _analyzing = false;
          _stage = null;
        });
      }
    }
  }

  void _showError(int runId, String message) {
    if (!mounted || runId != _runId) return;
    setState(() => _error = message);
  }

  /// Stops waiting. The request may still finish in the background, but its
  /// answer is ignored and nothing is saved.
  void _cancelAnalysis() {
    if (!_analyzing) return;
    setState(() {
      _runId++;
      _analyzing = false;
      _stage = null;
    });
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Stopped. Your photos are still here.'),
        behavior: SnackBarBehavior.floating,
      ),
    );
  }

  Widget _buildErrorCard() {
    return Container(
      key: const Key('scan-error-card'),
      margin: const EdgeInsets.fromLTRB(20, 8, 20, 4),
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFFF7ED),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppLux.warning.withValues(alpha: 0.45)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(
            Icons.error_outline_rounded,
            color: AppLux.warning,
            size: 22,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'No result yet',
                  style: GoogleFonts.inter(
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                    color: AppLux.charcoal,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  _error ?? '',
                  style: GoogleFonts.inter(
                    fontSize: 12.5,
                    height: 1.4,
                    color: AppLux.body,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final count = widget.photos.length;
    final quick = _isQuickScan;
    final shot = quick ? widget.photos.first : null;

    return Scaffold(
      backgroundColor: AppLux.bg,
      appBar: AppBar(
        backgroundColor: quick ? AppLux.bg : null,
        surfaceTintColor: Colors.transparent,
        elevation: quick ? 0 : null,
        title: Text(
          quick ? 'Review Quick Scan' : 'Review photos',
          style: GoogleFonts.inter(
            fontWeight: FontWeight.w700,
            fontSize: quick ? 17 : null,
            letterSpacing: quick ? -0.2 : null,
            color: quick ? AppLux.charcoal : null,
          ),
        ),
        iconTheme: quick ? const IconThemeData(color: AppLux.charcoal) : null,
      ),
      body: Stack(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_error != null) _buildErrorCard(),
              if (quick && shot != null)
                Expanded(child: _buildQuickScanReview(shot))
              else ...[
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 8, 20, 4),
                  child: Text(
                    '$count photo${count == 1 ? '' : 's'} ready with checklist labels. '
                    'Go back to retake any shot.',
                    style: GoogleFonts.inter(
                      fontSize: 13.5,
                      color: AppLux.body,
                      height: 1.35,
                    ),
                  ),
                ),
                if (widget.lowDetailHint)
                  const Padding(
                    padding: EdgeInsets.fromLTRB(20, 10, 20, 4),
                    child: CloserPhotoCaptureHint(),
                  ),
                Expanded(
                  child: GridView.builder(
                    padding: const EdgeInsets.all(16),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 3,
                          crossAxisSpacing: 8,
                          mainAxisSpacing: 8,
                        ),
                    itemCount: count,
                    itemBuilder: (context, index) {
                      final photo = widget.photos[index];
                      return ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: Stack(
                          fit: StackFit.expand,
                          children: [
                            PhotoThumb(photo: photo.file),
                            Positioned(
                              left: 0,
                              right: 0,
                              bottom: 0,
                              child: Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 6,
                                  vertical: 4,
                                ),
                                color: Colors.black.withValues(alpha: 0.55),
                                child: Text(
                                  photo.shortLabel,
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
                      );
                    },
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.all(20),
                  child: SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _analyzing ? null : _runAnalysis,
                      style: AppLux.primaryButton(minHeight: 52),
                      child: Text(
                        _analyzing
                            ? 'Analyzing…'
                            : _error != null
                            ? 'Try again'
                            : 'Analyze with AI',
                        style: GoogleFonts.inter(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
          if (_analyzing)
            AnalysisWaitOverlay(
              photoCount: count,
              stage: _stage,
              startedAt: _startedAt ?? DateTime.now(),
              onCancel: _cancelAnalysis,
            ),
        ],
      ),
    );
  }

  Widget _buildQuickScanReview(CapturePhoto shot) {
    final bottom = MediaQuery.paddingOf(context).bottom;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(22, 8, 22, 12),
            children: [
              Text(
                'Confirm this photo, then run a focused screening.',
                style: GoogleFonts.inter(
                  fontSize: 14,
                  height: 1.5,
                  color: AppLux.body,
                  letterSpacing: 0.05,
                ),
              ),
              const SizedBox(height: 18),
              // Hero photo card
              Container(
                decoration: BoxDecoration(
                  color: AppLux.surface,
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: AppLux.border, width: 0.75),
                  boxShadow: [
                    BoxShadow(
                      color: AppLux.charcoal.withValues(alpha: 0.04),
                      blurRadius: 24,
                      offset: const Offset(0, 12),
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    AspectRatio(
                      aspectRatio: 4 / 3,
                      child: PhotoThumb(photo: shot.file, maxSide: 1280),
                    ),
                    Padding(
                      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'AREA',
                            style: GoogleFonts.inter(
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                              color: AppLux.teal,
                              letterSpacing: 1.2,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            shot.label,
                            style: GoogleFonts.inter(
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                              color: AppLux.charcoal,
                              letterSpacing: -0.3,
                              height: 1.2,
                            ),
                          ),
                          const SizedBox(height: 10),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              color: AppLux.tealMist,
                              borderRadius: BorderRadius.circular(20),
                              border: Border.all(
                                color: AppLux.teal.withValues(alpha: 0.18),
                                width: 0.6,
                              ),
                            ),
                            child: Text(
                              'Quick Scan · single photo',
                              style: GoogleFonts.inter(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: AppLux.teal,
                                letterSpacing: 0.15,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                decoration: BoxDecoration(
                  color: AppLux.goldSoft.withValues(alpha: 0.65),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: const Color(0xFFE8D5A8),
                    width: 0.65,
                  ),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(
                      Icons.info_outline_rounded,
                      size: 18,
                      color: AppLux.gold,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Single-angle screening is faster and still useful for a first look. '
                        'A Full Scan of the four sides usually raises confidence across the home.',
                        style: GoogleFonts.inter(
                          fontSize: 12.5,
                          height: 1.5,
                          color: const Color(0xFF78350F),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.lowDetailHint) ...[
                const SizedBox(height: 12),
                const CloserPhotoCaptureHint(),
              ],
              const SizedBox(height: 12),
              TextButton(
                onPressed: _analyzing
                    ? null
                    : () => Navigator.of(context).pop(),
                style: TextButton.styleFrom(foregroundColor: AppLux.body),
                child: Text(
                  'Retake or change area tag',
                  style: GoogleFonts.inter(fontWeight: FontWeight.w600),
                ),
              ),
            ],
          ),
        ),
        Container(
          padding: EdgeInsets.fromLTRB(22, 12, 22, 12 + bottom),
          decoration: const BoxDecoration(
            color: AppLux.surface,
            border: Border(top: BorderSide(color: AppLux.border, width: 0.75)),
          ),
          child: SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _analyzing ? null : _runAnalysis,
              style: FilledButton.styleFrom(
                backgroundColor: AppLux.teal,
                disabledBackgroundColor: AppLux.teal.withValues(alpha: 0.45),
                foregroundColor: Colors.white,
                minimumSize: const Size(double.infinity, 54),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                elevation: 0,
              ),
              child: Text(
                _analyzing
                    ? 'Screening…'
                    : _error != null
                    ? 'Try again'
                    : 'Run Quick Scan analysis',
                style: GoogleFonts.inter(
                  fontWeight: FontWeight.w700,
                  fontSize: 15.5,
                  letterSpacing: -0.1,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// What the homeowner sees while a scan runs: the real stage, how long it
/// has taken, and a way out.
///
/// Replaces the old overlay, whose steps advanced on a timer and then sat on
/// the last one for as long as the AI service took.
class AnalysisWaitOverlay extends StatefulWidget {
  const AnalysisWaitOverlay({
    super.key,
    required this.photoCount,
    required this.stage,
    required this.startedAt,
    required this.onCancel,
  });

  final int photoCount;
  final AnalysisStage? stage;
  final DateTime startedAt;
  final VoidCallback onCancel;

  /// After this long, the screen says the AI service is slow.
  static const slowAfter = Duration(seconds: 45);

  static String stageLabel(AnalysisStage? stage) {
    switch (stage) {
      case null:
      case AnalysisStage.readingPhotos:
        return 'Getting your photos ready';
      case AnalysisStage.preparingPhotos:
        return 'Shrinking the photos to send';
      case AnalysisStage.waitingForAi:
        return 'Waiting for the AI check';
      case AnalysisStage.aiBusyRetrying:
        return 'The AI service is busy, so the app is asking again';
      case AnalysisStage.onDeviceCheck:
        return 'Checking the photos on this device';
    }
  }

  static String hint(AnalysisStage? stage, Duration elapsed) {
    final waitingOnAi =
        stage == AnalysisStage.waitingForAi ||
        stage == AnalysisStage.aiBusyRetrying;
    if (waitingOnAi && elapsed >= slowAfter) {
      return 'The AI service is slow right now. It can take a few minutes, '
          'or you can cancel and try again later.';
    }
    return 'This usually takes under a minute.';
  }

  static String formatElapsed(Duration d) {
    final m = d.inMinutes;
    final s = d.inSeconds % 60;
    return '$m:${s.toString().padLeft(2, '0')}';
  }

  @override
  State<AnalysisWaitOverlay> createState() => _AnalysisWaitOverlayState();
}

class _AnalysisWaitOverlayState extends State<AnalysisWaitOverlay> {
  Timer? _ticker;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    var elapsed = DateTime.now().difference(widget.startedAt);
    if (elapsed.isNegative) elapsed = Duration.zero;
    final count = widget.photoCount;
    return Container(
      key: const Key('analysis-wait-overlay'),
      color: AppLux.stoneDeep.withValues(alpha: 0.52),
      alignment: Alignment.center,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 420),
        margin: const EdgeInsets.symmetric(horizontal: 28),
        padding: const EdgeInsets.fromLTRB(24, 26, 24, 18),
        decoration: BoxDecoration(
          color: AppLux.surface,
          borderRadius: BorderRadius.circular(AppLux.radiusHero),
          border: Border.all(color: AppLux.border, width: AppLux.borderWidth),
          boxShadow: AppLux.softShadow(intensity: 1.2),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 34,
              height: 34,
              child: CircularProgressIndicator(
                strokeWidth: 3,
                color: AppLux.teal,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              count == 1 ? 'Checking your photo' : 'Checking your $count photos',
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: AppLux.charcoal,
                letterSpacing: -0.3,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              AnalysisWaitOverlay.stageLabel(widget.stage),
              key: const Key('analysis-wait-stage'),
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: AppLux.teal,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              AnalysisWaitOverlay.formatElapsed(elapsed),
              key: const Key('analysis-wait-elapsed'),
              style: GoogleFonts.inter(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: AppLux.muted,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
            const SizedBox(height: 12),
            Text(
              AnalysisWaitOverlay.hint(widget.stage, elapsed),
              textAlign: TextAlign.center,
              style: GoogleFonts.inter(
                fontSize: 12.5,
                height: 1.45,
                color: AppLux.body,
              ),
            ),
            const SizedBox(height: 16),
            OutlinedButton(
              key: const Key('analysis-wait-cancel'),
              onPressed: widget.onCancel,
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(160, 44),
              ),
              child: const Text('Cancel'),
            ),
          ],
        ),
      ),
    );
  }
}
