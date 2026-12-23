import AVFoundation
import Foundation

private let maximumCaptureDuration: TimeInterval = 10 * 60

enum CapturePermissionAction: Equatable {
  case start
  case request
  case deny
}

func capturePermissionAction(for status: AVAuthorizationStatus) -> CapturePermissionAction {
  switch status {
  case .authorized:
    .start
  case .notDetermined:
    .request
  case .denied, .restricted:
    .deny
  @unknown default:
    .deny
  }
}

func captureAudioLevel(decibels: Float) -> Double {
  guard decibels > -60 else { return 0 }
  let amplitude = pow(10, Double(decibels) / 20)
  return pow(min(amplitude * 3.2, 1), 0.55)
}

func captureShouldAutomaticallyStop(duration: TimeInterval) -> Bool {
  duration >= maximumCaptureDuration
}

func removeStaleCaptureFiles(
  in directory: URL = FileManager.default.temporaryDirectory,
  now: Date = Date()
) {
  guard let files = try? FileManager.default.contentsOfDirectory(
    at: directory,
    includingPropertiesForKeys: [.contentModificationDateKey],
    options: .skipsHiddenFiles
  ) else { return }

  for file in files where file.lastPathComponent.hasPrefix("linea-lite-")
    && (["wav", "log"].contains(file.pathExtension) || file.lastPathComponent.hasSuffix(".log.stderr")) {
    guard let modifiedAt = try? file.resourceValues(
      forKeys: [.contentModificationDateKey]
    ).contentModificationDate,
      now.timeIntervalSince(modifiedAt) > CaptureRecovery.lifetime else { continue }
    try? FileManager.default.removeItem(at: file)
  }
}

/// Converts a Quartz/Accessibility top-left screen rectangle into AppKit bottom-left coordinates.
func appKitRect(fromQuartzRect quartz: CGRect, primaryScreenHeight: CGFloat) -> CGRect? {
  guard primaryScreenHeight > 0, primaryScreenHeight.isFinite,
        quartz.origin.x.isFinite, quartz.origin.y.isFinite,
        quartz.size.width.isFinite, quartz.size.height.isFinite,
        quartz.size.width >= 0, quartz.size.height >= 0 else {
    return nil
  }
  return CGRect(
    x: quartz.origin.x,
    y: primaryScreenHeight - quartz.origin.y - quartz.size.height,
    width: quartz.size.width,
    height: quartz.size.height
  )
}

/// Selects a clean AppKit anchor rectangle near the active text caret or compact input box.
/// Ignores whole-window editor canvases so the live subtitle cleanly falls back to the bottom HUD.
func usableFocusedAnchorRect(
  caretQuartzRect: CGRect?,
  elementQuartzRect: CGRect?,
  primaryScreenHeight: CGFloat
) -> CGRect? {
  if let caret = caretQuartzRect,
     caret.size.height > 0, caret.size.height <= 200,
     caret.size.width >= 0, caret.size.width <= 1200,
     let converted = appKitRect(fromQuartzRect: caret, primaryScreenHeight: primaryScreenHeight) {
    return converted
  }
  if let element = elementQuartzRect,
     element.size.width >= 40, element.size.width <= 2400,
     element.size.height >= 16, element.size.height <= 220,
     let converted = appKitRect(fromQuartzRect: element, primaryScreenHeight: primaryScreenHeight) {
    return converted
  }
  return nil
}
