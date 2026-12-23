import AVFoundation
import CoreAudio
import Foundation

@inline(never)
private func liveExpect(
  _ condition: @autoclosure () -> Bool,
  _ message: @autoclosure () -> String,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  guard condition() else {
    fputs("LIVE_CAPTURE_FAIL: \(message()) (\(file):\(line))\n", stderr)
    exit(1)
  }
}

private func runOneLiveCycle(
  label: String,
  mode: AudioCaptureMode,
  preparedEngine: PreparedLiveEngine? = nil,
  deviceID: AudioDeviceID? = nil,
  durationSeconds: TimeInterval = 0.50,
  expectRecycledEngine: Bool? = nil
) throws -> LiveAudioSession.LiveStopSnapshot {
  let session = try LiveAudioSession.startWithFallback(
    preparedEngine: preparedEngine,
    deviceID: deviceID,
    captureMode: mode
  )
  let minDeadline = Date().addingTimeInterval(durationSeconds)
  // Bluetooth HFP headsets (e.g. AirPods) can need ~400-700ms after a VPIO teardown before the first SCO buffer arrives.
  let maxFirstFrameDeadline = minDeadline.addingTimeInterval(0.85)
  var maxLevel = 0.0
  var pollCount = 0
  while Date() < minDeadline || (session.sampleCount == 0 && Date() < maxFirstFrameDeadline) {
    Thread.sleep(forTimeInterval: 0.05)
    _ = session.pollLiveState()
    maxLevel = max(maxLevel, session.audioLevel)
    pollCount += 1
  }
  let snapshot = session.stopAndSnapshot(lastPreviewSampleEnd: 0)
  print("LIVE_CAPTURE [\(label)]: \(snapshot.diagnostics.summaryLine) cfgChanged=\(snapshot.diagnostics.configurationChanged) recycled=\(snapshot.recycledEngine != nil) polls=\(pollCount) maxLevel=\(String(format: "%.3f", maxLevel))")
  let issues = snapshot.diagnostics.integrityIssues(maxSampleCountDriftRatio: 0.12)
  liveExpect(issues.isEmpty, "\(label): \(issues.joined(separator: "; "))")
  liveExpect(snapshot.allSamples.count == snapshot.diagnostics.outputSampleCount, "\(label): allSamples count must match diagnostics")
  liveExpect(snapshot.allSamples.allSatisfy(\.isFinite), "\(label): allSamples must be finite")
  if let expectRecycledEngine {
    if expectRecycledEngine {
      if !snapshot.diagnostics.configurationChanged {
        liveExpect(snapshot.recycledEngine != nil, "\(label): expected reusable recycledEngine when configurationChanged=false")
      }
    } else {
      liveExpect(snapshot.recycledEngine == nil, "\(label): VPIO mode must never recycle audio engine")
    }
  }
  return snapshot
}

let requireLive = ProcessInfo.processInfo.environment["LINEA_REQUIRE_LIVE_CAPTURE"] == "1"
let authStatus = AVCaptureDevice.authorizationStatus(for: .audio)
let devices = availableAudioInputDevices()

guard authStatus == .authorized, !devices.isEmpty else {
  let reason = "microphone authorization=\(authStatus.rawValue), inputDevices=\(devices.count)"
  if requireLive {
    fputs("LIVE_CAPTURE_FAIL: Hardware live capture required (LINEA_REQUIRE_LIVE_CAPTURE=1), but unavailable (\(reason)).\n", stderr)
    exit(1)
  }
  print("LIVE_CAPTURE_SKIP: Real hardware mic test skipped (\(reason)). Set LINEA_REQUIRE_LIVE_CAPTURE=1 to enforce.")
  exit(0)
}

print("LIVE_CAPTURE: Detected \(devices.count) input device(s): \(devices.map { "\($0.name)\($0.isDefault ? " [default]" : "")\($0.isBuiltIn ? " [built-in]" : "")" }.joined(separator: ", "))")

do {
  let defaultIsBluetooth = devices.first(where: \.isDefault)?.isBluetooth == true
  let builtInID = resolvedAudioInputDeviceID(selection: .builtInPreferred)
  // When a Bluetooth HFP headset (e.g. AirPods) is the system default, macOS bluetoothaudiod
  // throttles rapid consecutive SCO open/close cycles; run the rapid warm-recycle & mode-switch
  // stress loops against the built-in mic when available, while still verifying default-route VPIO.
  let rapidCycleDeviceID: AudioDeviceID? = defaultIsBluetooth ? builtInID : nil

  // 1. VPIO capture on the system default audio route.
  let vpioSnap = try runOneLiveCycle(
    label: "mode.nearFieldFocus",
    mode: .nearFieldFocus,
    durationSeconds: 0.55,
    expectRecycledEngine: false
  )
  _ = vpioSnap

  // 2. Warm PreparedLiveEngine -> softGateOnly -> recycle -> reprepare -> standard.
  let prepared = try PreparedLiveEngine.make(deviceID: rapidCycleDeviceID)
  liveExpect(prepared.isUsable, "PreparedLiveEngine should be usable immediately after make()")
  let softSnap = try runOneLiveCycle(
    label: "mode.softGateOnly.warm",
    mode: .softGateOnly,
    preparedEngine: prepared,
    deviceID: rapidCycleDeviceID,
    durationSeconds: 0.45,
    expectRecycledEngine: true
  )
  if let recycledEngine = softSnap.recycledEngine {
    let reprepared = try PreparedLiveEngine.reprepare(engine: recycledEngine, deviceID: rapidCycleDeviceID)
    liveExpect(reprepared.isUsable, "reprepared engine must be usable")
    let stdRecycledSnap = try runOneLiveCycle(
      label: "mode.standard.recycled",
      mode: .standard,
      preparedEngine: reprepared,
      deviceID: rapidCycleDeviceID,
      durationSeconds: 0.45,
      expectRecycledEngine: true
    )
    stdRecycledSnap.recycledEngine?.reset()
  }

  // 3. Explicit built-in device binding (if a built-in mic exists) under BOTH VPIO and standard mode.
  if let builtInID {
    _ = try runOneLiveCycle(
      label: "explicitBuiltIn.nearFieldFocus",
      mode: .nearFieldFocus,
      deviceID: builtInID,
      durationSeconds: 0.45,
      expectRecycledEngine: false
    )
    let builtInStd = try runOneLiveCycle(
      label: "explicitBuiltIn.standard",
      mode: .standard,
      deviceID: builtInID,
      durationSeconds: 0.40,
      expectRecycledEngine: true
    )
    builtInStd.recycledEngine?.reset()
  }

  // 4. Rapid back-to-back VPIO sessions + rapid mid-stream cancel (catches VPAUAggregateAudioDevice teardown races).
  for cycle in 1...3 {
    _ = try runOneLiveCycle(
      label: "vpio.backToBack.\(cycle)",
      mode: .nearFieldFocus,
      durationSeconds: 0.35,
      expectRecycledEngine: false
    )
  }
  do {
    let cancelSession = try LiveAudioSession.startWithFallback(
      preparedEngine: nil,
      deviceID: nil,
      captureMode: .nearFieldFocus
    )
    Thread.sleep(forTimeInterval: 0.15)
    let recycledAfterCancel = cancelSession.cancelAndStop()
    liveExpect(recycledAfterCancel == nil, "cancelled VPIO session must not recycle engine")
    liveExpect(cancelSession.sampleCount == 0, "cancelled session clears samples")
    print("LIVE_CAPTURE [vpio.rapidCancel]: PASS")
  }

  // 5. Mode-switching round-trip: nearFieldFocus -> softGateOnly -> standard -> nearFieldFocus.
  for (idx, mode) in [AudioCaptureMode.nearFieldFocus, .softGateOnly, .standard, .nearFieldFocus].enumerated() {
    let snap = try runOneLiveCycle(
      label: "modeSwitch.\(idx + 1).\(mode.rawValue)",
      mode: mode,
      deviceID: mode.usesVoiceProcessing ? nil : rapidCycleDeviceID,
      durationSeconds: 0.35,
      expectRecycledEngine: !mode.usesVoiceProcessing
    )
    snap.recycledEngine?.reset()
  }

  print("LIVE_CAPTURE_PASS: All real-hardware macOS capture checks succeeded.")
} catch {
  fputs("LIVE_CAPTURE_FAIL: Unexpected error: \(error.localizedDescription)\n", stderr)
  exit(1)
}
