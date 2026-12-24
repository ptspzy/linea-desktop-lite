import AVFoundation
import CoreAudio
import Foundation

enum DictationError: LocalizedError {
  case busy
  case noAudio
  case cancelled

  var errorDescription: String? {
    switch self {
    case .busy:
      "Still working."
    case .noAudio:
      "No audio was recorded."
    case .cancelled:
      "已取消"
    }
  }
}

final class RecycledEngineBox: @unchecked Sendable {
  let engine: AVAudioEngine

  init(_ engine: AVAudioEngine) {
    self.engine = engine
  }
}

/// Telemetry captured during a `LiveAudioSession` run (contains purely numeric audio pipeline stats, never speech text).
struct CaptureDiagnostics: Sendable, Equatable {
  let captureMode: AudioCaptureMode
  let voiceProcessingRequested: Bool
  let voiceProcessingActive: Bool
  let inputSampleRate: Double
  let inputChannelCount: Int
  let targetSampleRate: Double
  let tapCallbackCount: Int
  let inputFrameCount: Int
  let outputSampleCount: Int
  let nonZeroOutputSamples: Int
  let inputPeak: Float
  let inputSumSquares: Double
  let outputPeak: Float
  let outputSumSquares: Double
  let nonFiniteOutputSamples: Int
  let configurationChanged: Bool

  var inputRMS: Double {
    guard inputFrameCount > 0 else { return 0 }
    return sqrt(inputSumSquares / Double(inputFrameCount))
  }

  var outputRMS: Double {
    guard outputSampleCount > 0 else { return 0 }
    return sqrt(outputSumSquares / Double(outputSampleCount))
  }

  var expectedOutputSamples: Double {
    guard inputSampleRate > 0 else { return 0 }
    return Double(inputFrameCount) * (targetSampleRate / inputSampleRate)
  }

  var summaryLine: String {
    String(
      format: "%@ (%@) %dch %.0fHz->%.0fHz taps=%d in=%d out=%d (exp=%.0f) inRMS=%.5f outRMS=%.5f peak=%.4f",
      captureMode.rawValue,
      voiceProcessingActive ? "VPIO=on" : "VPIO=off",
      inputChannelCount,
      inputSampleRate,
      targetSampleRate,
      tapCallbackCount,
      inputFrameCount,
      outputSampleCount,
      expectedOutputSamples,
      inputRMS,
      outputRMS,
      outputPeak
    )
  }

  /// Validates audio pipeline integrity (catches silent zeroing bugs, frame-drop bugs, and non-finite corruption).
  func integrityIssues(
    requireTapData: Bool = true,
    maxSampleCountDriftRatio: Double = 0.10,
    minOutputToInputRMSRatio: Double = 0.25
  ) -> [String] {
    var issues: [String] = []
    if requireTapData {
      if tapCallbackCount == 0 || inputFrameCount == 0 {
        issues.append("No audio frames arrived from input tap (taps=\(tapCallbackCount), inFrames=\(inputFrameCount)).")
      }
      if outputSampleCount == 0 {
        issues.append("Resampler produced 0 output samples from \(inputFrameCount) input frames.")
      }
    }
    if nonFiniteOutputSamples > 0 {
      issues.append("Output contained \(nonFiniteOutputSamples) non-finite (NaN/Inf) samples.")
    }
    if inputFrameCount > 0, expectedOutputSamples >= 1_600 {
      let drift = abs(Double(outputSampleCount) - expectedOutputSamples) / expectedOutputSamples
      if drift > maxSampleCountDriftRatio {
        issues.append(
          String(
            format: "Sample-rate frame count drift %.1f%% exceeded %.0f%% (out=%d, expected=%.0f).",
            drift * 100.0,
            maxSampleCountDriftRatio * 100.0,
            outputSampleCount,
            expectedOutputSamples
          )
        )
      }
    }
    // Critical anti-silent-zero guard: if the raw input had non-zero energy (even subtle ambient thermal noise),
    // resampled output must NOT collapse to digital zero (catches macOS VPIO 9ch AVAudioConverter silent-zero bug).
    if inputPeak > 1e-6, inputRMS > 1e-6 {
      if nonZeroOutputSamples == 0 || outputPeak <= 1e-7 {
        issues.append(
          String(
            format: "Silent zero-output bug: raw input had energy (inPeak=%.5f, inRMS=%.5f) but output was all zeroes.",
            inputPeak,
            inputRMS
          )
        )
      } else if outputRMS < inputRMS * minOutputToInputRMSRatio {
        issues.append(
          String(
            format: "Severe amplitude collapse: outRMS=%.5f < %.2f * inRMS=%.5f.",
            outputRMS,
            minOutputToInputRMSRatio,
            inputRMS
          )
        )
      }
    }
    return issues
  }
}

// Holds a prepared-but-stopped AVAudioEngine so hotkey startup takes ~25–55 ms instead of
// 350–1,089 ms, without activating the microphone or showing the orange privacy dot while idle.
final class PreparedLiveEngine: @unchecked Sendable {
  private let lock = NSLock()
  private var engine: AVAudioEngine?
  private var configObserver: NSObjectProtocol?
  private var onInvalidated: (@Sendable () -> Void)?
  private var invalidated = false
  let targetDeviceID: AudioDeviceID?

  init(
    engine: AVAudioEngine,
    targetDeviceID: AudioDeviceID?,
    onInvalidated: (@Sendable () -> Void)? = nil
  ) {
    self.engine = engine
    self.targetDeviceID = targetDeviceID
    self.onInvalidated = onInvalidated
    self.configObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange,
      object: engine,
      queue: nil
    ) { [weak self] _ in
      self?.invalidate()
    }
  }

  deinit {
    discard()
  }

  static func make(
    deviceID: AudioDeviceID?,
    onInvalidated: (@Sendable () -> Void)? = nil
  ) throws -> PreparedLiveEngine {
    let engine = AVAudioEngine()
    try configureAndPrepare(engine: engine, deviceID: deviceID)
    return PreparedLiveEngine(engine: engine, targetDeviceID: deviceID, onInvalidated: onInvalidated)
  }

  static func reprepare(
    engine: AVAudioEngine,
    deviceID: AudioDeviceID?,
    onInvalidated: (@Sendable () -> Void)? = nil
  ) throws -> PreparedLiveEngine {
    if engine.isRunning { engine.stop() }
    try configureAndPrepare(engine: engine, deviceID: deviceID)
    return PreparedLiveEngine(engine: engine, targetDeviceID: deviceID, onInvalidated: onInvalidated)
  }

  private static func configureAndPrepare(engine: AVAudioEngine, deviceID: AudioDeviceID?) throws {
    let inputNode = engine.inputNode
    if let deviceID, let audioUnit = inputNode.audioUnit {
      var currentDevice: AudioDeviceID = 0
      var size = UInt32(MemoryLayout<AudioDeviceID>.size)
      let getStatus = AudioUnitGetProperty(
        audioUnit,
        kAudioOutputUnitProperty_CurrentDevice,
        kAudioUnitScope_Global,
        0,
        &currentDevice,
        &size
      )
      if getStatus != noErr || currentDevice != deviceID {
        var dev = deviceID
        let status = AudioUnitSetProperty(
          audioUnit,
          kAudioOutputUnitProperty_CurrentDevice,
          kAudioUnitScope_Global,
          0,
          &dev,
          UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        guard status == noErr else { throw DictationError.noAudio }
      }
    }
    let inputFormat = inputNode.outputFormat(forBus: 0)
    guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
      throw DictationError.noAudio
    }
    engine.prepare()
  }

  var isUsable: Bool {
    lock.lock()
    defer { lock.unlock() }
    return !invalidated && engine != nil && engine?.isRunning == false
  }

  func takeEngine() -> AVAudioEngine? {
    lock.lock()
    let observer = configObserver
    configObserver = nil
    onInvalidated = nil
    let ready = !invalidated ? engine : nil
    let stale = invalidated ? engine : nil
    engine = nil
    lock.unlock()
    if let observer { NotificationCenter.default.removeObserver(observer) }
    if let stale {
      if stale.isRunning { stale.stop() }
      stale.reset()
    }
    guard let ready, !ready.isRunning else { return nil }
    return ready
  }

  func invalidate() {
    lock.lock()
    let callback: (@Sendable () -> Void)?
    if !invalidated {
      invalidated = true
      callback = onInvalidated
      onInvalidated = nil
    } else {
      callback = nil
    }
    lock.unlock()
    callback?()
  }

  func discard() {
    lock.lock()
    invalidated = true
    onInvalidated = nil
    let observer = configObserver
    configObserver = nil
    let engineToStop = engine
    engine = nil
    lock.unlock()
    if let observer { NotificationCenter.default.removeObserver(observer) }
    if let engineToStop {
      if engineToStop.isRunning { engineToStop.stop() }
      engineToStop.reset()
    }
  }
}

// Dual-lock live 16 kHz mono PCM recorder backed by AVAudioEngine.
// Keeps the real-time CoreAudio tap strictly isolated to a tiny staging buffer (`tapLock`)
// so MainActor polling and chunking never cause priority inversion or audio dropouts.
final class LiveAudioSession: @unchecked Sendable {
  private let tapLock = NSLock()
  private let lock = NSLock()
  private var audioEngine: AVAudioEngine?
  private let usedPreparedEngine: Bool
  let targetDeviceID: AudioDeviceID?
  let captureMode: AudioCaptureMode
  private var resampler: MonoPCMResampler?
  private var conversionScratch: [Float] = []
  private var stagingSamples: [Float] = []
  private var samples: [Float] = []
  private var latestLevel: Double = 0
  private var chunker = LivePauseChunker(configuration: .relaxedDictation)
  private var configObserver: NSObjectProtocol?
  private var configurationChanged = false
  private var isTapInstalled = false
  private var isStopped = false
  private var isSyntheticRunning = false
  private var _startedAt: Date = Date()

  // Capture telemetry (protected by `tapLock` while running, merged with `lock` on snapshot).
  private var voiceProcessingActive = false
  private var recordedInputSampleRate: Double = 0
  private var recordedInputChannelCount: Int = 0
  private var tapCallbackCount: Int = 0
  private var inputFrameCount: Int = 0
  private var outputSampleCount: Int = 0
  private var nonZeroOutputSamples: Int = 0
  private var inputPeak: Float = 0
  private var inputSumSquares: Double = 0
  private var outputPeak: Float = 0
  private var outputSumSquares: Double = 0
  private var nonFiniteOutputSamples: Int = 0
  private var drainScratch: [Float] = []
  private var isRecoveringConfigChange = false
  private var _onConfigurationInterrupted: (@Sendable (Bool) -> Void)?
  /// Invoked when CoreAudio posts `.AVAudioEngineConfigurationChange` mid-recording:
  /// `true` when capture recovered seamlessly on a rebuilt engine, `false` if recovery failed.
  var onConfigurationInterrupted: (@Sendable (Bool) -> Void)? {
    get {
      lock.lock()
      defer { lock.unlock() }
      return _onConfigurationInterrupted
    }
    set {
      lock.lock()
      _onConfigurationInterrupted = newValue
      lock.unlock()
    }
  }

  var startedAt: Date {
    lock.lock()
    defer { lock.unlock() }
    return _startedAt
  }

  init(
    preparedEngine: AVAudioEngine? = nil,
    deviceID: AudioDeviceID? = nil,
    captureMode: AudioCaptureMode = .standard,
    createAudioEngine: Bool = true
  ) {
    if let preparedEngine {
      self.audioEngine = preparedEngine
      self.usedPreparedEngine = true
    } else if createAudioEngine {
      self.audioEngine = AVAudioEngine()
      self.usedPreparedEngine = false
    } else {
      self.audioEngine = nil
      self.usedPreparedEngine = false
    }
    self.targetDeviceID = deviceID
    self.captureMode = captureMode
    stagingSamples.reserveCapacity(16_000 * 2)
    drainScratch.reserveCapacity(16_000 * 2)
    samples.reserveCapacity(16_000 * 15)
    conversionScratch.reserveCapacity(4_096)
  }

  deinit {
    _ = cancelAndStop()
  }

  /// Starts a live capture session using the production fallback cascade:
  /// 1. Warm prepared engine (non-VPIO modes, matching device) -> fresh engine retry on failure.
  /// 2. Fresh VPIO engine (nearFieldFocus) -> automatic fallback to `.softGateOnly` if VPIO fails to start.
  static func startWithFallback(
    preparedEngine: PreparedLiveEngine?,
    deviceID: AudioDeviceID?,
    captureMode: AudioCaptureMode
  ) throws -> LiveAudioSession {
    if !captureMode.usesVoiceProcessing,
       let preparedEngine,
       preparedEngine.targetDeviceID == deviceID,
       let warmEngine = preparedEngine.takeEngine() {
      do {
        let warmSession = LiveAudioSession(
          preparedEngine: warmEngine, deviceID: deviceID, captureMode: captureMode
        )
        try warmSession.start()
        return warmSession
      } catch {
        warmEngine.reset()
        let freshSession = LiveAudioSession(
          preparedEngine: nil, deviceID: deviceID, captureMode: captureMode
        )
        try freshSession.start()
        return freshSession
      }
    }
    preparedEngine?.discard()
    do {
      let freshSession = LiveAudioSession(
        preparedEngine: nil, deviceID: deviceID, captureMode: captureMode
      )
      try freshSession.start()
      return freshSession
    } catch where captureMode.usesVoiceProcessing {
      let fallbackSession = LiveAudioSession(
        preparedEngine: nil, deviceID: deviceID, captureMode: .softGateOnly
      )
      try fallbackSession.start()
      return fallbackSession
    }
  }

  /// Starts a hardware-free synthetic capture session backed by the exact same `MonoPCMResampler`,
  /// dual-lock staging buffer, `LivePauseChunker`, and `CaptureDiagnostics` path as real CoreAudio taps.
  func startSynthetic(inputSampleRate: Double, inputChannelCount: Int) throws {
    guard inputSampleRate > 0, inputChannelCount > 0 else {
      throw DictationError.noAudio
    }
    guard let localResampler = MonoPCMResampler(inputSampleRate: inputSampleRate, targetSampleRate: 16_000) else {
      throw DictationError.noAudio
    }
    lock.lock()
    tapLock.lock()
    resampler = localResampler
    recordedInputSampleRate = inputSampleRate
    recordedInputChannelCount = inputChannelCount
    voiceProcessingActive = captureMode.usesVoiceProcessing
    isStopped = false
    isSyntheticRunning = true
    _startedAt = Date()
    tapLock.unlock()
    lock.unlock()
  }

  func start() throws {
    guard let audioEngine else { throw DictationError.noAudio }
    let inputNode = audioEngine.inputNode
    var vpActive = false
    let overridesNonDefaultDevice: Bool = {
      guard let deviceID = targetDeviceID else { return false }
      var defaultID: AudioDeviceID = 0
      var propSize = UInt32(MemoryLayout<AudioDeviceID>.size)
      var address = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
      )
      guard AudioObjectGetPropertyData(
        AudioObjectID(kAudioObjectSystemObject),
        &address,
        0,
        nil,
        &propSize,
        &defaultID
      ) == noErr else {
        return true
      }
      return defaultID != deviceID
    }()
    // macOS VPIO creates an internal VPAUAggregateAudioDevice tied to the default route;
    // overriding CurrentDevice to a non-default mic (e.g. Built-in Mic while AirPods are default)
    // triggers an async AVAudioEngineConfigurationChange that silently halts the tap (0 frames).
    // Keep the explicit non-default mic on standard HAL I/O while preserving near-field soft gating.
    if !usedPreparedEngine, captureMode.usesVoiceProcessing, !overridesNonDefaultDevice {
      do {
        try inputNode.setVoiceProcessingEnabled(true)
        inputNode.isVoiceProcessingBypassed = false
        // Disable VPIO AGC so distant speakers are NOT boosted up during the primary user's pauses.
        inputNode.isVoiceProcessingAGCEnabled = false
        if #available(macOS 14.0, *) {
          inputNode.voiceProcessingOtherAudioDuckingConfiguration =
            AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
              enableAdvancedDucking: false,
              duckingLevel: .min
            )
        }
        vpActive = true
      } catch {
        try? inputNode.setVoiceProcessingEnabled(false)
      }
    }
    // When VPIO is active, `!overridesNonDefaultDevice` already proved `targetDeviceID` is the system default
    // input that VPIO's aggregate device tracks; re-binding CurrentDevice on VPIO corrupts or disables it.
    if !usedPreparedEngine, !vpActive, let deviceID = targetDeviceID {
      func bindDevice(_ id: AudioDeviceID) -> OSStatus {
        guard let audioUnit = inputNode.audioUnit else { return -1 }
        var currentDevice: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let getStatus = AudioUnitGetProperty(
          audioUnit,
          kAudioOutputUnitProperty_CurrentDevice,
          kAudioUnitScope_Global,
          0,
          &currentDevice,
          &size
        )
        if getStatus == noErr && currentDevice == id {
          return noErr
        }
        var dev = id
        return AudioUnitSetProperty(
          audioUnit,
          kAudioOutputUnitProperty_CurrentDevice,
          kAudioUnitScope_Global,
          0,
          &dev,
          UInt32(MemoryLayout<AudioDeviceID>.size)
        )
      }
      var status = bindDevice(deviceID)
      if status != noErr && vpActive {
        // Some virtual/multi-channel USB devices reject CurrentDevice on VPIO; fall back to standard unit + soft gate.
        try? inputNode.setVoiceProcessingEnabled(false)
        vpActive = false
        status = bindDevice(deviceID)
      }
      guard status == noErr else { throw DictationError.noAudio }
    }
    let inputFormat = inputNode.outputFormat(forBus: 0)
    guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
      throw DictationError.noAudio
    }
    guard let localResampler = MonoPCMResampler(inputSampleRate: inputFormat.sampleRate, targetSampleRate: 16_000) else {
      throw DictationError.noAudio
    }
    lock.lock()
    tapLock.lock()
    resampler = localResampler
    voiceProcessingActive = vpActive
    recordedInputSampleRate = inputFormat.sampleRate
    recordedInputChannelCount = Int(inputFormat.channelCount)
    tapLock.unlock()
    lock.unlock()

    let tapBufferFrames = AVAudioFrameCount(max(256, min(2_048, Int((inputFormat.sampleRate * 0.02).rounded()))))
    // Pass `format: nil` so CoreAudio always delivers the bus's live native format without stalling across HFP rate transitions.
    inputNode.installTap(onBus: 0, bufferSize: tapBufferFrames, format: nil) { [weak self] buffer, _ in
      self?.ingestTapBuffer(buffer)
    }
    lock.lock()
    isTapInstalled = true
    lock.unlock()
    if !usedPreparedEngine {
      audioEngine.prepare()
    }
    // Register configuration-change observer BEFORE `audioEngine.start()` so startup HFP transitions are never missed.
    let observer = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange,
      object: audioEngine,
      queue: nil
    ) { [weak self] _ in
      self?.handleEngineConfigurationChange()
    }
    lock.lock()
    configObserver = observer
    lock.unlock()
    do {
      try audioEngine.start()
      lock.lock()
      _startedAt = Date()
      lock.unlock()
    } catch {
      _ = cancelAndStop()
      throw error
    }
  }

  private func handleEngineConfigurationChange() {
    lock.lock()
    configurationChanged = true
    let alreadyStopped: Bool = tapLock.withLock {
      latestLevel = 0
      return isStopped
    }
    let shouldRecover = !alreadyStopped && !isRecoveringConfigChange
    if shouldRecover {
      isRecoveringConfigChange = true
    }
    lock.unlock()
    guard shouldRecover else { return }

    // macOS stops AVAudioEngine automatically before posting AVAudioEngineConfigurationChange
    // (e.g., AirPods A2DP<->HFP switch, USB mic unplug). Rebuild cleanly off the notification thread
    // while preserving all already-recorded PCM samples.
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      self?.attemptMidRecordingRecovery()
    }
  }

  private func attemptMidRecordingRecovery() {
    lock.lock()
    let stopped = tapLock.withLock { isStopped }
    if stopped {
      isRecoveringConfigChange = false
      lock.unlock()
      return
    }
    let oldEngine = audioEngine
    let oldTapInstalled = isTapInstalled
    let oldObserver = configObserver
    isTapInstalled = false
    configObserver = nil
    audioEngine = nil
    lock.unlock()

    if let oldObserver {
      NotificationCenter.default.removeObserver(oldObserver)
    }
    if oldTapInstalled {
      oldEngine?.inputNode.removeTap(onBus: 0)
    }
    if oldEngine?.isRunning == true {
      oldEngine?.stop()
    }
    oldEngine?.reset()

    // Brief settle for CoreAudio route switch (e.g. AirPods HFP or fallback to built-in mic).
    Thread.sleep(forTimeInterval: 0.12)

    lock.lock()
    let stoppedDuringSettle = tapLock.withLock { isStopped }
    let callback = _onConfigurationInterrupted
    if stoppedDuringSettle {
      isRecoveringConfigChange = false
      lock.unlock()
      return
    }
    lock.unlock()

    let rebuilt = AVAudioEngine()
    let inputNode = rebuilt.inputNode
    let format = inputNode.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0,
          let updatedResampler = MonoPCMResampler(inputSampleRate: format.sampleRate, targetSampleRate: 16_000) else {
      lock.lock()
      isRecoveringConfigChange = false
      lock.unlock()
      callback?(false)
      return
    }

    let tapBufferFrames = AVAudioFrameCount(max(256, min(2_048, Int((format.sampleRate * 0.02).rounded()))))
    inputNode.installTap(onBus: 0, bufferSize: tapBufferFrames, format: nil) { [weak self] buffer, _ in
      self?.ingestTapBuffer(buffer)
    }
    rebuilt.prepare()
    let newObserver = NotificationCenter.default.addObserver(
      forName: .AVAudioEngineConfigurationChange,
      object: rebuilt,
      queue: nil
    ) { [weak self] _ in
      self?.handleEngineConfigurationChange()
    }

    do {
      try rebuilt.start()
      lock.lock()
      let stoppedAfterStart = tapLock.withLock { isStopped }
      if stoppedAfterStart {
        isRecoveringConfigChange = false
        lock.unlock()
        NotificationCenter.default.removeObserver(newObserver)
        rebuilt.inputNode.removeTap(onBus: 0)
        rebuilt.stop()
        rebuilt.reset()
        return
      }
      tapLock.lock()
      resampler = updatedResampler
      recordedInputSampleRate = format.sampleRate
      recordedInputChannelCount = Int(format.channelCount)
      voiceProcessingActive = false
      tapLock.unlock()
      audioEngine = rebuilt
      isTapInstalled = true
      configObserver = newObserver
      isRecoveringConfigChange = false
      lock.unlock()
      callback?(true)
    } catch {
      NotificationCenter.default.removeObserver(newObserver)
      rebuilt.inputNode.removeTap(onBus: 0)
      rebuilt.stop()
      rebuilt.reset()
      lock.lock()
      isRecoveringConfigChange = false
      lock.unlock()
      callback?(false)
    }
  }

  /// Processes one CoreAudio tap buffer (used identically by `installTap` and by synthetic/E2E capture tests).
  func ingestTapBuffer(_ buffer: AVAudioPCMBuffer) {
    guard buffer.frameLength > 0 else { return }
    tapLock.lock()
    if isStopped {
      tapLock.unlock()
      return
    }
    tapCallbackCount += 1
    let bufferRate = buffer.format.sampleRate
    if bufferRate > 0, abs(bufferRate - recordedInputSampleRate) > 1.0,
       let updated = MonoPCMResampler(inputSampleRate: bufferRate, targetSampleRate: 16_000) {
      resampler = updated
      recordedInputSampleRate = bufferRate
      recordedInputChannelCount = Int(buffer.format.channelCount)
    }
    guard let resampler else {
      tapLock.unlock()
      return
    }
    resampler.process(buffer, into: &conversionScratch)
    inputFrameCount += resampler.lastInputFrameCount
    if resampler.lastInputPeak > inputPeak { inputPeak = resampler.lastInputPeak }
    inputSumSquares += resampler.lastInputSumSquares
    guard !conversionScratch.isEmpty else {
      tapLock.unlock()
      return
    }
    var sumSquares: Double = 0
    for sample in conversionScratch {
      if sample.isFinite {
        let a = abs(sample)
        if a > outputPeak { outputPeak = a }
        if a > 1e-7 { nonZeroOutputSamples += 1 }
        sumSquares += Double(sample) * Double(sample)
      } else {
        nonFiniteOutputSamples += 1
      }
    }
    outputSampleCount += conversionScratch.count
    outputSumSquares += sumSquares
    let rms = sqrt(sumSquares / Double(max(1, conversionScratch.count)))
    let decibels = Float(20.0 * log10(max(rms, 1e-6)))
    let level = captureAudioLevel(decibels: decibels)
    stagingSamples.append(contentsOf: conversionScratch)
    latestLevel = level
    tapLock.unlock()
  }

  struct LivePollResult: Sendable {
    let emittedChunks: [[Float]]
    let committedSampleCount: Int
    let totalSamples: Int
    let speechStartSample: Int?
    let lastSpeechSample: Int?
  }

  struct LiveStopSnapshot: @unchecked Sendable {
    let allSamples: [Float]
    let committedSampleCount: Int
    let tailHasSpeech: Bool
    let lastSpeechSample: Int?
    let trailingAfterPreviewHasSpeech: Bool
    let trailingAfterInFlightPreviewHasSpeech: Bool
    let recycledEngine: AVAudioEngine?
    let targetDeviceID: AudioDeviceID?
    let diagnostics: CaptureDiagnostics
  }

  var audioLevel: Double {
    tapLock.lock()
    defer { tapLock.unlock() }
    return latestLevel
  }

  func diagnosticsSnapshot() -> CaptureDiagnostics {
    lock.lock()
    defer { lock.unlock() }
    tapLock.lock()
    defer { tapLock.unlock() }
    return makeDiagnosticsLocked()
  }

  private func makeDiagnosticsLocked() -> CaptureDiagnostics {
    CaptureDiagnostics(
      captureMode: captureMode,
      voiceProcessingRequested: captureMode.usesVoiceProcessing,
      voiceProcessingActive: voiceProcessingActive,
      inputSampleRate: recordedInputSampleRate,
      inputChannelCount: recordedInputChannelCount,
      targetSampleRate: 16_000,
      tapCallbackCount: tapCallbackCount,
      inputFrameCount: inputFrameCount,
      outputSampleCount: outputSampleCount,
      nonZeroOutputSamples: nonZeroOutputSamples,
      inputPeak: inputPeak,
      inputSumSquares: inputSumSquares,
      outputPeak: outputPeak,
      outputSumSquares: outputSumSquares,
      nonFiniteOutputSamples: nonFiniteOutputSamples,
      configurationChanged: configurationChanged
    )
  }

  @discardableResult
  private func drainStagingLocked() -> Bool {
    drainScratch.removeAll(keepingCapacity: true)
    tapLock.lock()
    let stopped = isStopped
    if !stagingSamples.isEmpty {
      // O(1) buffer swap under tapLock so multi-MB `samples` reallocations never stall CoreAudio's tap thread.
      swap(&stagingSamples, &drainScratch)
    }
    tapLock.unlock()
    if !drainScratch.isEmpty {
      samples.append(contentsOf: drainScratch)
      drainScratch.removeAll(keepingCapacity: true)
    }
    return stopped
  }

  var sampleCount: Int {
    lock.lock()
    defer { lock.unlock() }
    drainStagingLocked()
    return samples.count
  }

  func pollLiveState() -> LivePollResult {
    lock.lock()
    defer { lock.unlock() }
    let stopped = drainStagingLocked()
    guard !stopped, !samples.isEmpty else {
      return LivePollResult(
        emittedChunks: [],
        committedSampleCount: chunker.committedSampleCount,
        totalSamples: 0,
        speechStartSample: nil,
        lastSpeechSample: nil
      )
    }
    let ranges = chunker.consume(samples: samples)
    let emitted = ranges.map { Array(samples[$0]) }
    return LivePollResult(
      emittedChunks: emitted,
      committedSampleCount: chunker.committedSampleCount,
      totalSamples: samples.count,
      speechStartSample: chunker.speechStartedInSegmentAt,
      lastSpeechSample: chunker.lastSpeechSampleInSegment
    )
  }

  func copySampleRange(_ range: Range<Int>) -> [Float]? {
    lock.lock()
    defer { lock.unlock() }
    let stopped = drainStagingLocked()
    guard !stopped, range.lowerBound >= 0, range.upperBound <= samples.count, !range.isEmpty else {
      return nil
    }
    return Array(samples[range])
  }

  func stopAndSnapshot(
    lastPreviewSampleEnd: Int,
    inFlightPreviewSampleEnd: Int? = nil
  ) -> LiveStopSnapshot {
    let wasRunning = stopEngine()
    lock.lock()
    drainStagingLocked()
    let countBeforeFlush = samples.count
    resampler?.flush(into: &samples)
    let flushedCount = samples.count - countBeforeFlush
    resampler = nil
    conversionScratch.removeAll(keepingCapacity: false)
    if flushedCount > 0 {
      tapLock.lock()
      for sample in samples[countBeforeFlush...] {
        if sample.isFinite {
          let a = abs(sample)
          if a > outputPeak { outputPeak = a }
          if a > 1e-7 { nonZeroOutputSamples += 1 }
          outputSumSquares += Double(sample) * Double(sample)
        } else {
          nonFiniteOutputSamples += 1
        }
      }
      outputSampleCount += flushedCount
      tapLock.unlock()
    }
    let committed = chunker.committedSampleCount
    _ = chunker.consume(samples: samples, allowCutting: false)
    let all = samples
    let tailSpeech = committed < all.count ? chunker.tailHasPotentialSpeech(samples: all[committed...]) : false
    let lastSpeech = chunker.lastSpeechSampleInSegment
    let trailingAfterPreview: Bool
    if lastPreviewSampleEnd > committed && lastPreviewSampleEnd <= all.count {
      trailingAfterPreview = chunker.hasAudioAboveSilenceFloor(samples: all[lastPreviewSampleEnd...])
    } else {
      trailingAfterPreview = true
    }
    let trailingAfterInFlight: Bool
    if let inFlightEnd = inFlightPreviewSampleEnd,
       inFlightEnd > committed && inFlightEnd <= all.count {
      trailingAfterInFlight = chunker.hasAudioAboveSilenceFloor(samples: all[inFlightEnd...])
    } else {
      trailingAfterInFlight = true
    }
    let canRecycle = wasRunning && audioEngine != nil && !configurationChanged && !captureMode.usesVoiceProcessing && !all.isEmpty
    tapLock.lock()
    let diagnostics = makeDiagnosticsLocked()
    stagingSamples.removeAll(keepingCapacity: false)
    latestLevel = 0
    tapLock.unlock()
    let recycled: AVAudioEngine? = canRecycle ? audioEngine : nil
    let engineToTearDown: AVAudioEngine? = canRecycle ? nil : audioEngine
    audioEngine = nil
    samples.removeAll(keepingCapacity: false)
    drainScratch.removeAll(keepingCapacity: false)
    lock.unlock()
    if let engineToTearDown {
      let box = RecycledEngineBox(engineToTearDown)
      DispatchQueue.global(qos: .utility).async {
        box.engine.reset()
      }
    }
    return LiveStopSnapshot(
      allSamples: all,
      committedSampleCount: committed,
      tailHasSpeech: tailSpeech,
      lastSpeechSample: lastSpeech,
      trailingAfterPreviewHasSpeech: trailingAfterPreview,
      trailingAfterInFlightPreviewHasSpeech: trailingAfterInFlight,
      recycledEngine: recycled,
      targetDeviceID: targetDeviceID,
      diagnostics: diagnostics
    )
  }

  @discardableResult
  func cancelAndStop() -> AVAudioEngine? {
    let wasRunning = stopEngine()
    lock.lock()
    resampler = nil
    conversionScratch.removeAll(keepingCapacity: false)
    samples.removeAll(keepingCapacity: false)
    drainScratch.removeAll(keepingCapacity: false)
    tapLock.lock()
    let hadTapFrames = tapCallbackCount > 0
    stagingSamples.removeAll(keepingCapacity: false)
    latestLevel = 0
    tapLock.unlock()
    let canRecycle = wasRunning && hadTapFrames && audioEngine != nil && !configurationChanged && !captureMode.usesVoiceProcessing
    let recycled: AVAudioEngine? = canRecycle ? audioEngine : nil
    let engineToTearDown: AVAudioEngine? = canRecycle ? nil : audioEngine
    audioEngine = nil
    lock.unlock()
    if let engineToTearDown {
      let box = RecycledEngineBox(engineToTearDown)
      DispatchQueue.global(qos: .utility).async {
        box.engine.reset()
      }
    }
    return recycled
  }

  private func stopEngine() -> Bool {
    tapLock.lock()
    isStopped = true
    let wasSynthetic = isSyntheticRunning
    isSyntheticRunning = false
    tapLock.unlock()
    lock.lock()
    let shouldRemoveTap = isTapInstalled
    isTapInstalled = false
    let observer = configObserver
    configObserver = nil
    let currentEngine = audioEngine
    lock.unlock()
    if let observer {
      NotificationCenter.default.removeObserver(observer)
    }
    if shouldRemoveTap {
      currentEngine?.inputNode.removeTap(onBus: 0)
    }
    let wasRunning = currentEngine?.isRunning ?? false
    if wasRunning {
      currentEngine?.stop()
    }
    return wasRunning || wasSynthetic
  }
}
