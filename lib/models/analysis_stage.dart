/// Where a scan is while the homeowner waits, so the waiting screen can say
/// what is really happening instead of cycling through made-up steps.
enum AnalysisStage {
  /// Reading the photos from the device.
  readingPhotos,

  /// Shrinking photos before they are sent to the AI check.
  preparingPhotos,

  /// The photos are sent; waiting for the AI service to answer.
  waitingForAi,

  /// The AI service said it was busy; waiting a few seconds to ask again.
  aiBusyRetrying,

  /// No AI service is set up; checking the photos on the device.
  onDeviceCheck,
}

/// Reports [AnalysisStage] changes during a scan.
typedef AnalysisStageCallback = void Function(AnalysisStage stage);
