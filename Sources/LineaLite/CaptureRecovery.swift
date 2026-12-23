import Foundation

final class CaptureRecovery: @unchecked Sendable {
  struct Recording: Sendable {
    let url: URL
    let duration: TimeInterval
    let expiresAt: Date
    let appName: String?
    let bundleIdentifier: String?
  }

  private let lock = NSLock()
  private var recording: Recording?
  static let lifetime: TimeInterval = 10 * 60

  func available(at now: Date = Date()) -> Recording? {
    lock.lock()
    defer { lock.unlock() }
    guard let recording else { return nil }
    guard recording.expiresAt > now, FileManager.default.fileExists(atPath: recording.url.path) else {
      try? FileManager.default.removeItem(at: recording.url)
      self.recording = nil
      return nil
    }
    return recording
  }

  func retain(
    url: URL,
    duration: TimeInterval,
    now: Date = Date(),
    appName: String? = nil,
    bundleIdentifier: String? = nil
  ) {
    lock.lock()
    defer { lock.unlock() }
    if let existing = recording, existing.url != url {
      try? FileManager.default.removeItem(at: existing.url)
      recording = nil
    }
    try? FileManager.default.setAttributes([.posixPermissions: 0o600, .modificationDate: now], ofItemAtPath: url.path)
    recording = Recording(
      url: url,
      duration: duration,
      expiresAt: now.addingTimeInterval(Self.lifetime),
      appName: appName,
      bundleIdentifier: bundleIdentifier
    )
  }

  func discard() {
    lock.lock()
    defer { lock.unlock() }
    if let recording { try? FileManager.default.removeItem(at: recording.url) }
    recording = nil
  }

  func discard(ifMatching url: URL) {
    lock.lock()
    defer { lock.unlock() }
    if let existing = recording, existing.url == url {
      try? FileManager.default.removeItem(at: existing.url)
      recording = nil
    }
  }
}
