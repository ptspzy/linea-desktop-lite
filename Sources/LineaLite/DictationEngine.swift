import AVFoundation
import CoreAudio
import Foundation

struct DictationResult {
  let transcript: String
  let audioDuration: TimeInterval
  let recognitionDuration: TimeInterval
  let runtimeSummary: String
}

enum StartedCapture: @unchecked Sendable {
  case live(LiveAudioSession)
  case file(StartedRecording)

  var startedAt: Date {
    switch self {
    case .live(let session): session.startedAt
    case .file(let recording): recording.startedAt
    }
  }

  func discard() {
    switch self {
    case .live(let session):
      _ = session.cancelAndStop()
    case .file(let recording):
      recording.recorder.stop()
      try? FileManager.default.removeItem(at: recording.url)
    }
  }
}

// Ownership moves from the startup task to the main actor without concurrent access.
final class StartedRecording: @unchecked Sendable {
  let recorder: AVAudioRecorder
  let url: URL
  let startedAt: Date

  init(recorder: AVAudioRecorder, url: URL, startedAt: Date) {
    self.recorder = recorder
    self.url = url
    self.startedAt = startedAt
  }
}

final class PreparedRecording: @unchecked Sendable {
  let recorder: AVAudioRecorder
  let url: URL
  let createdAt: Date

  init(recorder: AVAudioRecorder, url: URL, createdAt: Date = Date()) {
    self.recorder = recorder
    self.url = url
    self.createdAt = createdAt
  }

  var isFresh: Bool {
    Date().timeIntervalSince(createdAt) < 300
      && FileManager.default.fileExists(atPath: url.path)
  }

  func start() throws -> StartedRecording {
    guard recorder.record() else {
      discard()
      throw DictationError.noAudio
    }
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    return StartedRecording(recorder: recorder, url: url, startedAt: Date())
  }

  func discard() {
    recorder.stop()
    try? FileManager.default.removeItem(at: url)
  }
}

struct RecordingStartFailure: LocalizedError, Sendable {
  let message: String

  var errorDescription: String? { message }
}

@MainActor
final class DictationEngine {
  private struct InFlightLivePreview {
    let task: Task<String?, Error>
    let committedMark: Int
    let sampleEnd: Int
    let generation: Int
    let hotwordsVersion: Int
  }

  private struct DispatchedChunk {
    let task: Task<String?, Error>
    let samples: [Float]
  }

  private var liveSession: LiveAudioSession?
  private var liveSessionID = UUID()
  private var liveProfile: QwenModelProfile = .qwen0_6B
  private var liveLanguage: QwenRecognitionLanguage = .chinesePrimary
  private var liveCaptureMode: AudioCaptureMode = .defaultMode
  private var liveHotwords: [String] = []
  private var liveHotwordsVersion = 0
  private var liveChunkTasks: [DispatchedChunk] = []
  private var inFlightLivePreview: InFlightLivePreview?
  private var activeTranscriptionSubtasks: [Task<String?, Error>] = []
  private var liveTranscript = LiveTranscriptState()
  private var chunkPollTimer: Timer?
  var livePreviewEnabled = true
  var audioInputSelection: AudioInputSelection = .systemDefault
  var audioCaptureMode: AudioCaptureMode = .defaultMode
  private(set) var lastCaptureDiagnostics: CaptureDiagnostics?
  var onLiveTranscriptUpdate: (@MainActor (String, String) -> Void)?
  var onAudioCaptureInterrupted: (@MainActor (Bool) -> Void)?
  private var preparedLiveEngine: PreparedLiveEngine?
  private var liveEnginePrepID: UUID?
  private var reprepareWorkItem: DispatchWorkItem?
  private var recorder: AVAudioRecorder?
  private var startedAt: Date?
  private var audioURL: URL?
  private var isTranscribing = false
  private var startID: UUID?
  private var cancelled = false
  private var warmupSummary = ""
  private var warmupTask: Task<Void, Never>?
  private var preparedRecording: PreparedRecording?
  private var recorderPreparationID: UUID?
  private var recognitionTask: Task<(String, String), Error>?
  let recovery = CaptureRecovery()
  #if LINEA_UI_TEST
  private var injectedRecording = false
  #endif

  var isRecording: Bool {
    #if LINEA_UI_TEST
    if injectedRecording { return true }
    #endif
    return liveSession != nil || recorder?.isRecording == true
  }

  var isBusy: Bool {
    isRecording || isTranscribing || startID != nil
  }

  var recordingDuration: TimeInterval {
    startedAt.map { Date().timeIntervalSince($0) } ?? 0
  }

  var audioLevel: Double {
    if let liveSession { return liveSession.audioLevel }
    guard let recorder, recorder.isRecording else { return 0 }
    recorder.updateMeters()
    return captureAudioLevel(decibels: recorder.averagePower(forChannel: 0))
  }

  @discardableResult
  func updateLiveHotwords(_ hotwords: [String]) -> Bool {
    guard liveSession != nil || startID != nil else { return false }
    if liveHotwords != hotwords {
      liveHotwords = hotwords
      liveHotwordsVersion += 1
    }
    return true
  }

  func beginFinalDrain() {
    stopChunkPolling()
  }

  func requestAccess(_ completion: @escaping @Sendable @MainActor (Bool) -> Void) {
    AVCaptureDevice.requestAccess(for: .audio) { microphoneAllowed in
      DispatchQueue.main.async {
        completion(microphoneAllowed)
      }
    }
  }

  func start(
    profile: QwenModelProfile,
    language: QwenRecognitionLanguage,
    hotwords: [String],
    _ completion: @escaping @MainActor @Sendable (Result<Void, Error>) -> Void
  ) {
    guard !isTranscribing else {
      completion(.failure(DictationError.busy))
      return
    }

    stopRecording()
    #if LINEA_UI_TEST
    if let path = testArgument("--ui-test-audio") {
      let url = FileManager.default.temporaryDirectory.appendingPathComponent("linea-lite-test-\(UUID().uuidString).wav")
      do {
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: url)
        audioURL = url
        startedAt = Date()
        injectedRecording = true
        completion(.success(()))
      } catch { completion(.failure(error)) }
      return
    }
    #endif
    let id = UUID()
    startID = id
    liveHotwords = hotwords
    liveHotwordsVersion = 0
    let selection = audioInputSelection
    let captureMode = audioCaptureMode
    let preparedEngine = captureMode.usesVoiceProcessing ? nil : takePreparedLiveEngine()
    if captureMode.usesVoiceProcessing {
      invalidatePreparedRecorder()
    }
    // Single coalesced warmup overlapped with audio capture startup (eliminates duplicate qwenServer queue calls).
    warmupTask?.cancel()
    warmupTask = Task.detached(priority: .utility) { [weak self] in
      prepareQwen(profile: profile) { event in
        if case .serverReady(let cold, let seconds) = event {
          let summary = String(format: "Model %@ %@ %.2fs", profile.shortLabel, cold ? "cold start" : "warm", seconds)
          Task { @MainActor [weak self] in self?.warmupSummary = summary }
        }
      }
    }
    Task.detached(priority: .high) { [weak self] in
      do {
        let resolvedDeviceID = selection == .systemDefault
          ? nil
          : resolvedAudioInputDeviceID(selection: selection)
        let capture: StartedCapture
        do {
          let session = try LiveAudioSession.startWithFallback(
            preparedEngine: preparedEngine,
            deviceID: resolvedDeviceID,
            captureMode: captureMode
          )
          capture = .live(session)
        } catch {
          // Fall back cleanly to AVAudioRecorder if AVAudioEngine cannot open an exotic input route.
          let prepared = await self?.takePreparedRecording()
          let recording: StartedRecording
          if let prepared, prepared.isFresh {
            do {
              recording = try prepared.start()
            } catch {
              recording = try Self.makePreparedRecording().start()
            }
          } else {
            prepared?.discard()
            recording = try Self.makePreparedRecording().start()
          }
          capture = .file(recording)
        }
        guard let self else {
          capture.discard()
          return
        }
        guard await self.accept(capture, id: id, profile: profile, language: language, captureMode: captureMode) else {
          await completion(.failure(DictationError.cancelled))
          return
        }
        await completion(.success(()))
      } catch {
        await self?.clearStart(id: id)
        await completion(.failure(RecordingStartFailure(message: error.localizedDescription)))
      }
    }
  }

  func prepareRecorder() {
    #if LINEA_UI_TEST
    return
    #else
    reprepareWorkItem?.cancel()
    reprepareWorkItem = nil
    // Never keep an idle VoiceProcessingIO engine prepared in the background so macOS never
    // holds Bluetooth HFP, audio ducking, or the microphone indicator active while idle.
    guard !audioCaptureMode.usesVoiceProcessing else {
      invalidatePreparedRecorder()
      return
    }
    guard !isRecording, startID == nil,
          AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
    let selection = audioInputSelection
    let existing = preparedLiveEngine
    let prepID = UUID()
    liveEnginePrepID = prepID
    let onInvalidated: @Sendable () -> Void = { [weak self] in
      Task { @MainActor [weak self] in
        self?.scheduleDebouncedReprepare()
      }
    }
    Task.detached(priority: .utility) { [weak self] in
      let targetDeviceID = resolvedAudioInputDeviceID(selection: selection)
      if let existing, existing.isUsable, existing.targetDeviceID == targetDeviceID {
        return
      }
      guard let prepared = try? PreparedLiveEngine.make(
        deviceID: targetDeviceID,
        onInvalidated: onInvalidated
      ) else { return }
      await self?.storePreparedLiveEngine(prepared, prepID: prepID)
    }
    #endif
  }

  func scheduleDebouncedReprepare() {
    #if !LINEA_UI_TEST
    guard !isRecording, startID == nil,
          AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else { return }
    reprepareWorkItem?.cancel()
    let workItem = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.reprepareWorkItem = nil
      self.prepareRecorder()
    }
    reprepareWorkItem = workItem
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: workItem)
    #endif
  }

  private func recycleLiveEngine(_ engine: AVAudioEngine, deviceID: AudioDeviceID?) {
    #if LINEA_UI_TEST
    return
    #else
    reprepareWorkItem?.cancel()
    reprepareWorkItem = nil
    guard !audioCaptureMode.usesVoiceProcessing,
          !isRecording, startID == nil,
          AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
      engine.reset()
      return
    }
    let selection = audioInputSelection
    let prepID = UUID()
    liveEnginePrepID = prepID
    let box = RecycledEngineBox(engine)
    let onInvalidated: @Sendable () -> Void = { [weak self] in
      Task { @MainActor [weak self] in
        self?.scheduleDebouncedReprepare()
      }
    }
    Task.detached(priority: .utility) { [weak self] in
      let currentDeviceID = resolvedAudioInputDeviceID(selection: selection)
      let prepared: PreparedLiveEngine?
      if currentDeviceID == deviceID {
        if let reprepared = try? PreparedLiveEngine.reprepare(
          engine: box.engine,
          deviceID: currentDeviceID,
          onInvalidated: onInvalidated
        ) {
          prepared = reprepared
        } else {
          box.engine.reset()
          prepared = try? PreparedLiveEngine.make(deviceID: currentDeviceID, onInvalidated: onInvalidated)
        }
      } else {
        box.engine.reset()
        prepared = try? PreparedLiveEngine.make(deviceID: currentDeviceID, onInvalidated: onInvalidated)
      }
      guard let prepared else { return }
      await self?.storePreparedLiveEngine(prepared, prepID: prepID)
    }
    #endif
  }

  private func storePreparedLiveEngine(_ prepared: PreparedLiveEngine, prepID: UUID) {
    guard liveEnginePrepID == prepID, !isRecording, startID == nil else {
      prepared.discard()
      return
    }
    preparedLiveEngine?.discard()
    preparedLiveEngine = prepared
  }

  private func takePreparedLiveEngine() -> PreparedLiveEngine? {
    reprepareWorkItem?.cancel()
    reprepareWorkItem = nil
    liveEnginePrepID = nil
    defer { preparedLiveEngine = nil }
    return preparedLiveEngine
  }

  func invalidatePreparedRecorder() {
    reprepareWorkItem?.cancel()
    reprepareWorkItem = nil
    liveEnginePrepID = nil
    preparedLiveEngine?.discard()
    preparedLiveEngine = nil
    recorderPreparationID = nil
    preparedRecording?.discard()
    preparedRecording = nil
  }

  func prepareRecognition(profile: QwenModelProfile) {
    Task.detached(priority: .utility) { prepareQwen(profile: profile) }
  }

  private func takePreparedRecording() -> PreparedRecording? {
    defer { preparedRecording = nil }
    return preparedRecording
  }

  nonisolated private static func makePreparedRecording() throws -> PreparedRecording {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("linea-lite-\(UUID().uuidString).wav")
    let settings: [String: Any] = [
      AVFormatIDKey: Int(kAudioFormatLinearPCM),
      AVSampleRateKey: 16_000,
      AVNumberOfChannelsKey: 1,
      AVLinearPCMBitDepthKey: 16,
      AVLinearPCMIsFloatKey: false,
      AVLinearPCMIsBigEndianKey: false,
    ]

    let recorder = try AVAudioRecorder(url: url, settings: settings)
    recorder.isMeteringEnabled = true
    guard recorder.prepareToRecord() else {
      try? FileManager.default.removeItem(at: url)
      throw DictationError.noAudio
    }
    return PreparedRecording(recorder: recorder, url: url)
  }

  private func clearStart(id: UUID) {
    if startID == id { startID = nil }
  }

  private func accept(
    _ capture: StartedCapture,
    id: UUID,
    profile: QwenModelProfile,
    language: QwenRecognitionLanguage,
    captureMode: AudioCaptureMode
  ) -> Bool {
    guard startID == id else {
      capture.discard()
      return false
    }
    startID = nil
    startedAt = capture.startedAt
    liveProfile = profile
    liveLanguage = language
    liveCaptureMode = captureMode
    liveSessionID = UUID()
    switch profile {
    case .senseVoiceSmall:
      liveTranscript = LiveTranscriptState(
        minInitialPreviewDuration: 0.45,
        minDeltaPreviewDuration: 0.35,
        minCooldownDuration: 0.20
      )
    case .whisperLargeV3Turbo:
      liveTranscript = LiveTranscriptState(
        minInitialPreviewDuration: 0.65,
        minDeltaPreviewDuration: 0.65,
        minCooldownDuration: 0.45
      )
    case .qwen0_6B:
      liveTranscript = LiveTranscriptState(
        minInitialPreviewDuration: 0.50,
        minDeltaPreviewDuration: 0.40,
        minCooldownDuration: 0.25
      )
    case .qwen1_7B:
      // Calmer mid-speech cadence on 1.7B avoids colliding with qwen-asr's serial Metal lock at key release,
      // while pauseFastSettle fires promptly on >=140ms pauses for crisp subtitles & 0ms/in-flight tail reuse.
      liveTranscript = LiveTranscriptState(
        minInitialPreviewDuration: 0.80,
        minDeltaPreviewDuration: 1.05,
        minCooldownDuration: 0.70,
        minCacheTrailingSilenceDuration: 0.10
      )
    }
    cancelLiveChunkTasks()
    cancelLivePreviewTask()
    switch capture {
    case .live(let session):
      session.onConfigurationInterrupted = { [weak self] recovered in
        Task { @MainActor [weak self] in
          self?.onAudioCaptureInterrupted?(recovered)
        }
      }
      liveSession = session
      recorder = nil
      audioURL = nil
      startChunkPolling()
    case .file(let recording):
      liveSession = nil
      recorder = recording.recorder
      audioURL = recording.url
    }
    return true
  }

  private func startChunkPolling() {
    stopChunkPolling()
    let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.pollLiveChunks()
      }
    }
    chunkPollTimer = timer
    RunLoop.main.add(timer, forMode: .common)
  }

  private func stopChunkPolling() {
    chunkPollTimer?.invalidate()
    chunkPollTimer = nil
  }

  private func pollLiveChunks() {
    guard let liveSession else { return }
    let poll = liveSession.pollLiveState()
    let sessionID = liveSessionID
    let profile = liveProfile
    let language = liveLanguage
    let hotwords = liveHotwords
    let useSoftGate = liveCaptureMode.usesNearFieldSoftGate

    if !poll.emittedChunks.isEmpty {
      cancelLivePreviewTask()
      for slice in poll.emittedChunks {
        let chunkIndex = liveTranscript.registerDispatchedChunk(newCommittedSampleCount: poll.committedSampleCount)
        let task = Task.detached(priority: .userInitiated) { [weak self] () throws -> String? in
          do {
            let result = try transcribePCMChunkWithQwen(
              samples: slice,
              sampleRate: 16_000,
              profile: profile,
              hotwords: hotwords,
              language: language,
              nearFieldSoftGate: useSoftGate
            )
            Task { @MainActor [weak self] in
              self?.handleLiveConfirmedChunk(sessionID: sessionID, index: chunkIndex, text: result)
            }
            return result
          } catch {
            Task { @MainActor [weak self] in
              self?.handleLiveConfirmedChunk(sessionID: sessionID, index: chunkIndex, text: nil)
            }
            throw error
          }
        }
        liveChunkTasks.append(DispatchedChunk(task: task, samples: slice))
      }
      return
    }

    guard livePreviewEnabled,
          let request = liveTranscript.beginPreviewIfReady(
            totalSamples: poll.totalSamples,
            speechStartSample: poll.speechStartSample,
            lastSpeechSample: poll.lastSpeechSample
          ) else {
      return
    }
    guard let slice = liveSession.copySampleRange(request.range) else {
      liveTranscript.cancelInFlightPreview(generation: request.generation, currentTotalSamples: poll.totalSamples)
      return
    }
    let sampleEnd = request.range.upperBound
    let committedMark = request.committedMark
    let generation = request.generation
    let previewHotwordsVersion = liveHotwordsVersion
    // Use compact Tier-1 hotwords (<=8) on interim previews to keep prefill fast and avoid echo.
    let previewHotwords = Array(hotwords.prefix(8))
    let previewTask = Task.detached(priority: .userInitiated) { [weak self] () throws -> String? in
      do {
        let text = try transcribePCMChunkWithQwen(
          samples: slice,
          sampleRate: 16_000,
          profile: profile,
          hotwords: previewHotwords,
          language: language,
          nearFieldSoftGate: useSoftGate
        )
        Task { @MainActor [weak self] in
          self?.handleLivePreviewCompleted(
            sessionID: sessionID,
            generation: generation,
            committedMark: committedMark,
            sampleEnd: sampleEnd,
            hotwordsVersion: previewHotwordsVersion,
            text: text
          )
        }
        return text
      } catch {
        Task { @MainActor [weak self] in
          self?.handleLivePreviewAborted(sessionID: sessionID, generation: generation)
        }
        throw error
      }
    }
    inFlightLivePreview = InFlightLivePreview(
      task: previewTask,
      committedMark: committedMark,
      sampleEnd: sampleEnd,
      generation: generation,
      hotwordsVersion: previewHotwordsVersion
    )
  }

  private func handleLiveConfirmedChunk(sessionID: UUID, index: Int, text: String?) {
    guard liveSessionID == sessionID, liveSession != nil else { return }
    liveTranscript.completeConfirmedChunk(index: index, text: text)
    publishLiveTranscript()
  }

  private func handleLivePreviewCompleted(
    sessionID: UUID,
    generation: Int,
    committedMark: Int,
    sampleEnd: Int,
    hotwordsVersion: Int,
    text: String?
  ) {
    guard liveSessionID == sessionID, let liveSession else { return }
    if inFlightLivePreview?.generation == generation {
      inFlightLivePreview = nil
    }
    let updated = liveTranscript.completePreview(
      generation: generation,
      committedMark: committedMark,
      sampleEnd: sampleEnd,
      completedAtTotalSamples: liveSession.sampleCount,
      text: text,
      hotwordsVersion: hotwordsVersion
    )
    if updated {
      publishLiveTranscript()
    }
  }

  private func handleLivePreviewAborted(sessionID: UUID, generation: Int) {
    guard liveSessionID == sessionID, let liveSession else { return }
    if inFlightLivePreview?.generation == generation {
      inFlightLivePreview = nil
    }
    liveTranscript.cancelInFlightPreview(generation: generation, currentTotalSamples: liveSession.sampleCount)
  }

  private func publishLiveTranscript() {
    guard livePreviewEnabled, liveSession != nil else { return }
    let display = liveTranscript.displayText()
    onLiveTranscriptUpdate?(display.confirmed, display.draft)
  }

  private func cancelLiveChunkTasks() {
    for chunk in liveChunkTasks { chunk.task.cancel() }
    liveChunkTasks.removeAll()
  }

  private func cancelLivePreviewTask() {
    inFlightLivePreview?.task.cancel()
    inFlightLivePreview = nil
  }

  private func cancelActiveTranscriptionSubtasks() {
    for task in activeTranscriptionSubtasks { task.cancel() }
    activeTranscriptionSubtasks.removeAll()
  }

  func cancelRecording() {
    startID = nil
    liveSessionID = UUID()
    liveTranscript = LiveTranscriptState()
    stopChunkPolling()
    cancelLiveChunkTasks()
    cancelLivePreviewTask()
    if isTranscribing {
      cancelled = true
      cancelActiveTranscriptionSubtasks()
      recognitionTask?.cancel()
      return
    }
    warmupTask?.cancel()
    let url = audioURL
    stopRecording()
    audioURL = nil
    if let url { try? FileManager.default.removeItem(at: url) }
  }

  func stopAndTranscribe(
    profile: QwenModelProfile,
    language: QwenRecognitionLanguage,
    hotwords: [String],
    appName: String? = nil,
    bundleIdentifier: String? = nil,
    _ completion: @escaping (Result<DictationResult, Error>) -> Void
  ) {
    stopChunkPolling()
    warmupTask?.cancel()
    warmupTask = nil
    liveSessionID = UUID()
    let pendingPreview = inFlightLivePreview
    inFlightLivePreview = nil
    if let session = liveSession, let startedAt {
      let duration = Date().timeIntervalSince(startedAt)
      let snapshot = session.stopAndSnapshot(
        lastPreviewSampleEnd: liveTranscript.liveDraftSampleEnd,
        inFlightPreviewSampleEnd: pendingPreview?.sampleEnd
      )
      let canReusePreview = livePreviewEnabled
        && profile == liveProfile
        && language == liveLanguage
        && hotwords == liveHotwords
      let cachedTail = canReusePreview
        ? liveTranscript.reusableFinalTail(
            totalSamples: snapshot.allSamples.count,
            lastSpeechSample: snapshot.lastSpeechSample,
            trailingAfterPreviewHasSpeech: snapshot.trailingAfterPreviewHasSpeech,
            currentHotwordsVersion: liveHotwordsVersion
          )
        : nil
      let adoptedPreviewTask: Task<String?, Error>?
      if cachedTail == nil,
         canReusePreview,
         let pendingPreview,
         liveTranscript.canReuseInFlightPreview(
           committedMark: pendingPreview.committedMark,
           sampleEnd: pendingPreview.sampleEnd,
           totalSamples: snapshot.allSamples.count,
           lastSpeechSample: snapshot.lastSpeechSample,
           trailingAfterPreviewHasSpeech: snapshot.trailingAfterInFlightPreviewHasSpeech,
           previewHotwordsVersion: pendingPreview.hotwordsVersion,
           currentHotwordsVersion: liveHotwordsVersion
         ) {
        adoptedPreviewTask = pendingPreview.task
      } else {
        pendingPreview?.task.cancel()
        adoptedPreviewTask = nil
      }
      liveTranscript = LiveTranscriptState()
      let chunkTasks = liveChunkTasks
      liveChunkTasks.removeAll()
      liveSession = nil
      self.startedAt = nil
      self.lastCaptureDiagnostics = snapshot.diagnostics
      if let recycled = snapshot.recycledEngine {
        recycleLiveEngine(recycled, deviceID: snapshot.targetDeviceID)
      } else {
        scheduleDebouncedReprepare()
      }
      guard !snapshot.allSamples.isEmpty else {
        for chunk in chunkTasks { chunk.task.cancel() }
        adoptedPreviewTask?.cancel()
        completion(.failure(DictationError.noAudio))
        return
      }
      transcribeLivePCM(
        allSamples: snapshot.allSamples,
        committedSampleCount: snapshot.committedSampleCount,
        tailHasSpeech: snapshot.tailHasSpeech,
        cachedTail: cachedTail,
        adoptedPreviewTask: adoptedPreviewTask,
        chunkTasks: chunkTasks,
        duration: duration,
        profile: profile,
        language: language,
        hotwords: hotwords,
        appName: appName,
        bundleIdentifier: bundleIdentifier,
        completion
      )
      return
    }

    pendingPreview?.task.cancel()
    guard let url = audioURL, let startedAt else {
      completion(.failure(DictationError.noAudio))
      return
    }

    let duration = Date().timeIntervalSince(startedAt)
    stopRecording()
    guard let file = try? AVAudioFile(forReading: url), file.length > 0 else {
      finish(url: url)
      completion(.failure(DictationError.noAudio))
      return
    }
    transcribe(
      url: url,
      duration: duration,
      profile: profile,
      language: language,
      hotwords: hotwords,
      appName: appName,
      bundleIdentifier: bundleIdentifier,
      completion
    )
  }

  private func stopRecording() {
    #if LINEA_UI_TEST
    injectedRecording = false
    #endif
    stopChunkPolling()
    cancelLiveChunkTasks()
    cancelLivePreviewTask()
    liveSessionID = UUID()
    liveTranscript = LiveTranscriptState()
    if let existingSession = liveSession {
      let recycled = existingSession.cancelAndStop()
      let deviceID = existingSession.targetDeviceID
      liveSession = nil
      if let recycled {
        recycleLiveEngine(recycled, deviceID: deviceID)
      } else {
        scheduleDebouncedReprepare()
      }
    }
    recorder?.stop()
    recorder = nil
    startedAt = nil
  }

  private func transcribeLivePCM(
    allSamples: [Float],
    committedSampleCount: Int,
    tailHasSpeech: Bool,
    cachedTail: String?,
    adoptedPreviewTask: Task<String?, Error>?,
    chunkTasks: [DispatchedChunk],
    duration: TimeInterval,
    profile: QwenModelProfile,
    language: QwenRecognitionLanguage,
    hotwords: [String],
    appName: String?,
    bundleIdentifier: String?,
    _ completion: @escaping (Result<DictationResult, Error>) -> Void
  ) {
    isTranscribing = true
    cancelled = false
    let useSoftGate = liveCaptureMode.usesNearFieldSoftGate
    let subtasks = chunkTasks.map(\.task) + (adoptedPreviewTask.map { [$0] } ?? [])
    activeTranscriptionSubtasks = subtasks
    Task { [weak self] in
      guard let self else { return }
      defer {
        self.recognitionTask = nil
        self.activeTranscriptionSubtasks.removeAll()
      }
      do {
        let recognitionStartedAt = ProcessInfo.processInfo.systemUptime
        let task = Task.detached(priority: .userInitiated) { () throws -> (String, String) in
          try await withTaskCancellationHandler {
            var serverSeconds: TimeInterval = 0
            if chunkTasks.isEmpty, let cachedTail {
              if let finalText = try? finalizeQwenChunkedTranscript(parts: [cachedTail]) {
                return (
                  finalText,
                  String(format: "%@, %@, live preview cache hit", profile.shortLabel, language.rawValue)
                )
              }
            }
            if chunkTasks.isEmpty, let adoptedPreviewTask {
              try Task.checkCancellation()
              do {
                if let previewText = try await adoptedPreviewTask.value,
                   !previewText.isEmpty,
                   let finalText = try? finalizeQwenChunkedTranscript(parts: [previewText]) {
                  return (
                    finalText,
                    String(format: "%@, %@, live preview in-flight reuse", profile.shortLabel, language.rawValue)
                  )
                }
              } catch is CancellationError {
                throw CancellationError()
              } catch {
                // Fall through to full-buffer single-shot recovery below.
              }
            }
            if !chunkTasks.isEmpty {
              var parts: [String] = []
              var chunkFailed = false
              for chunk in chunkTasks {
                try Task.checkCancellation()
                do {
                  if let part = try await chunk.task.value, !part.isEmpty {
                    parts.append(part)
                  }
                } catch is CancellationError {
                  throw CancellationError()
                } catch {
                  // Retry only the single failed chunk without hotwords instead of discarding all succeeded chunks.
                  if let retried = try? transcribePCMChunkWithQwen(
                    samples: chunk.samples, sampleRate: 16_000, profile: profile, hotwords: [], language: language,
                    nearFieldSoftGate: useSoftGate
                  ), !retried.isEmpty {
                    parts.append(retried)
                  } else {
                    chunkFailed = true
                    break
                  }
                }
              }
              if !chunkFailed {
                do {
                  var tailSource = "tail"
                  if let cachedTail {
                    parts.append(cachedTail)
                    tailSource = "preview cache"
                  } else if let adoptedPreviewTask {
                    try Task.checkCancellation()
                    if let previewTail = try await adoptedPreviewTask.value, !previewTail.isEmpty {
                      parts.append(previewTail)
                      tailSource = "in-flight preview"
                    } else if committedSampleCount < allSamples.count && (tailHasSpeech || parts.isEmpty) {
                      let tail = Array(allSamples[committedSampleCount...])
                      if let tailText = try transcribePCMChunkWithQwen(
                        samples: tail, sampleRate: 16_000, profile: profile, hotwords: hotwords, language: language,
                        nearFieldSoftGate: useSoftGate
                      ) {
                        parts.append(tailText)
                      }
                    }
                  } else {
                    if committedSampleCount < allSamples.count && (tailHasSpeech || parts.isEmpty) {
                      let tail = Array(allSamples[committedSampleCount...])
                      if let tailText = try transcribePCMChunkWithQwen(
                        samples: tail, sampleRate: 16_000, profile: profile, hotwords: hotwords, language: language,
                        nearFieldSoftGate: useSoftGate
                      ) {
                        parts.append(tailText)
                      }
                    }
                  }
                  let finalText = try finalizeQwenChunkedTranscript(parts: parts)
                  return (
                    finalText,
                    String(format: "%@, %@, live %d pre-chunks + %@", profile.shortLabel, language.rawValue, chunkTasks.count, tailSource)
                  )
                } catch is CancellationError {
                  throw CancellationError()
                } catch {
                  // Fall through to full-buffer single-shot recovery below.
                }
              } else {
                for remaining in subtasks { remaining.cancel() }
              }
            }

            var segments = 0
            var retries = 0
            let text = try transcribePCMWithQwen(
              samples: allSamples, sampleRate: 16_000, profile: profile, hotwords: hotwords, language: language,
              nearFieldSoftGate: useSoftGate
            ) { event in
              switch event {
              case .serverReady(_, let seconds): serverSeconds += seconds
              case .retry: retries += 1
              case .segmentCompleted(_, let total, _, _): segments = total
              case .silentSegmentSkipped(_, let total): segments = total
              case .completed: break
              }
            }
            return (
              text,
              String(format: "%@, %@, %d segments, %d retries, server ready %.2fs (RAM)", profile.shortLabel, language.rawValue, segments, retries, serverSeconds)
            )
          } onCancel: {
            for subtask in subtasks { subtask.cancel() }
          }
        }
        self.recognitionTask = task
        if self.cancelled {
          task.cancel()
          for subtask in subtasks { subtask.cancel() }
        }
        let (text, segmentSummary) = try await task.value
        guard !self.cancelled else {
          self.isTranscribing = false
          completion(.failure(DictationError.cancelled))
          return
        }
        let recognitionDuration = ProcessInfo.processInfo.systemUptime - recognitionStartedAt
        self.isTranscribing = false
        completion(.success(DictationResult(
          transcript: text,
          audioDuration: duration,
          recognitionDuration: recognitionDuration,
          runtimeSummary: "\(self.warmupSummary); \(segmentSummary)"
        )))
      } catch {
        for subtask in subtasks { subtask.cancel() }
        if self.cancelled || error is CancellationError {
          self.isTranscribing = false
          completion(.failure(DictationError.cancelled))
        } else {
          self.isTranscribing = false
          if let recoveryURL = try? writeTemporaryPCM16WAV(samples: allSamples, sampleRate: 16_000) {
            self.recovery.retain(
              url: recoveryURL,
              duration: duration,
              appName: appName,
              bundleIdentifier: bundleIdentifier
            )
          }
          completion(.failure(error))
        }
      }
    }
  }

  private func transcribe(
    url: URL,
    duration: TimeInterval,
    profile: QwenModelProfile,
    language: QwenRecognitionLanguage,
    hotwords: [String],
    appName: String?,
    bundleIdentifier: String?,
    _ completion: @escaping (Result<DictationResult, Error>) -> Void
  ) {
    isTranscribing = true
    cancelled = false
    Task { [weak self] in
      guard let self else { return }
      defer { self.recognitionTask = nil }
      do {
        let recognitionStartedAt = ProcessInfo.processInfo.systemUptime
        let task = Task.detached(priority: .userInitiated) {
          #if LINEA_UI_TEST
          try await Task.sleep(for: .seconds(5))
          let failure = uiTestDirectory.appendingPathComponent("fail-next-recognition")
          if FileManager.default.fileExists(atPath: failure.path) {
            try FileManager.default.removeItem(at: failure)
            throw DictationError.noAudio
          }
          #endif
          var segments = 0
          var retries = 0
          var serverSeconds: TimeInterval = 0
          let text = try transcribeWithQwen(
            audioURL: url, profile: profile, hotwords: hotwords, language: language
          ) { event in
            switch event {
            case .serverReady(_, let seconds): serverSeconds += seconds
            case .retry: retries += 1
            case .segmentCompleted(_, let total, _, _): segments = total
            case .silentSegmentSkipped(_, let total): segments = total
            case .completed: break
            }
          }
          return (text, String(format: "%@, %@, %d segments, %d retries, server ready %.2fs", profile.shortLabel, language.rawValue, segments, retries, serverSeconds))
        }
        self.recognitionTask = task
        if self.cancelled { task.cancel() }
        let (text, segmentSummary) = try await task.value
        guard !self.cancelled else {
          self.finish(url: url)
          completion(.failure(DictationError.cancelled))
          return
        }
        let recognitionDuration = ProcessInfo.processInfo.systemUptime - recognitionStartedAt
        self.finish(url: url)
        completion(.success(DictationResult(
          transcript: text,
          audioDuration: duration,
          recognitionDuration: recognitionDuration,
          runtimeSummary: "\(self.warmupSummary); \(segmentSummary)"
        )))
      } catch {
        if self.cancelled {
          self.finish(url: url)
          completion(.failure(DictationError.cancelled))
        } else {
          self.isTranscribing = false
          self.audioURL = nil
          self.recovery.retain(
            url: url,
            duration: duration,
            appName: appName,
            bundleIdentifier: bundleIdentifier
          )
          self.prepareRecorder()
          completion(.failure(error))
        }
      }
    }
  }

  private func finish(url: URL) {
    isTranscribing = false
    audioURL = nil
    recovery.discard(ifMatching: url)
    try? FileManager.default.removeItem(at: url)
    prepareRecorder()
  }

  func retry(
    profile: QwenModelProfile,
    language: QwenRecognitionLanguage,
    hotwords: [String],
    _ completion: @escaping (Result<DictationResult, Error>) -> Void
  ) {
    guard !isBusy, let recording = recovery.available() else {
      completion(.failure(DictationError.noAudio))
      return
    }
    audioURL = recording.url
    transcribe(
      url: recording.url,
      duration: recording.duration,
      profile: profile,
      language: language,
      hotwords: hotwords,
      appName: recording.appName,
      bundleIdentifier: recording.bundleIdentifier,
      completion
    )
  }

  func shutdown() {
    liveSessionID = UUID()
    liveTranscript = LiveTranscriptState()
    stopChunkPolling()
    cancelLiveChunkTasks()
    cancelLivePreviewTask()
    cancelActiveTranscriptionSubtasks()
    recognitionTask?.cancel()
    warmupTask?.cancel()
    invalidatePreparedRecorder()
    startID = nil
    recovery.discard()
    let activeURL = audioURL
    stopRecording()
    invalidatePreparedRecorder()
    audioURL = nil
    if let activeURL { try? FileManager.default.removeItem(at: activeURL) }
  }
}
