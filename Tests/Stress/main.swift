import AVFoundation
import Darwin
import Foundation

private enum StressError: LocalizedError {
  case failed(String)
  var errorDescription: String? {
    switch self {
    case .failed(let message): message
    }
  }
}

private struct FixtureCase: Sendable {
  let filename: String
  let samples: [Float]
  let sampleRate: Double
  let durationSeconds: Double
  let requiredTerms: [String]
  let contextWindow: String
}

private final class DiagnosticCounters: @unchecked Sendable {
  private let lock = NSLock()
  var coldStarts = 0
  var warmHits = 0
  var retries = 0
  var serverReadySeconds: Double = 0

  func record(_ event: QwenRuntimeDiagnostic) {
    lock.lock()
    defer { lock.unlock() }
    switch event {
    case .serverReady(let cold, let seconds):
      if cold { coldStarts += 1 } else { warmHits += 1 }
      serverReadySeconds += seconds
    case .retry:
      retries += 1
    case .silentSegmentSkipped, .segmentCompleted, .completed:
      break
    }
  }

  func snapshot() -> (coldStarts: Int, warmHits: Int, retries: Int, serverReadySeconds: Double) {
    lock.lock()
    defer { lock.unlock() }
    return (coldStarts, warmHits, retries, serverReadySeconds)
  }
}

private struct ProcessSnapshot {
  let qwenPIDs: [Int32]
  let qwenRSSMB: Double
  let qwenOpenFDs: Int
  let hostOpenFDs: Int
}

private func runTool(executable: String, arguments: [String]) -> String {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: executable)
  process.arguments = arguments
  let outPipe = Pipe()
  process.standardOutput = outPipe
  process.standardError = FileHandle.nullDevice
  defer {
    try? outPipe.fileHandleForReading.close()
    try? outPipe.fileHandleForWriting.close()
  }
  do {
    try process.run()
    try? outPipe.fileHandleForWriting.close()
    let data = outPipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self)
  } catch {
    return ""
  }
}

private func childQwenProcesses(rootPID: Int32 = getpid()) -> [(pid: Int32, rssKB: Int)] {
  let output = runTool(executable: "/bin/ps", arguments: ["-axo", "pid=,ppid=,rss=,comm="])
  var childrenByParent: [Int32: [(pid: Int32, rssKB: Int, comm: String)]] = [:]
  for line in output.split(whereSeparator: \.isNewline) {
    let trimmed = line.trimmingCharacters(in: .whitespaces)
    guard !trimmed.isEmpty else { continue }
    let parts = trimmed.split(maxSplits: 3, omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
    guard parts.count == 4,
          let pid = Int32(parts[0]),
          let ppid = Int32(parts[1]),
          let rssKB = Int(parts[2]) else { continue }
    let comm = String(parts[3])
    childrenByParent[ppid, default: []].append((pid, rssKB, comm))
  }
  var queue: [Int32] = [rootPID]
  var visited: Set<Int32> = [rootPID]
  var matches: [(pid: Int32, rssKB: Int)] = []
  while !queue.isEmpty {
    let current = queue.removeFirst()
    for child in childrenByParent[current] ?? [] {
      guard visited.insert(child.pid).inserted else { continue }
      queue.append(child.pid)
      if child.comm.contains("qwen-asr") {
        matches.append((child.pid, child.rssKB))
      }
    }
  }
  return matches
}

private func countOpenFDs(for pid: Int32) -> Int {
  let output = runTool(executable: "/usr/sbin/lsof", arguments: ["-n", "-P", "-p", String(pid)])
  var count = 0
  for (index, line) in output.split(whereSeparator: \.isNewline).enumerated() {
    if index == 0 { continue }
    let columns = line.split(omittingEmptySubsequences: true, whereSeparator: \.isWhitespace)
    guard columns.count >= 4 else { continue }
    // Numeric FD column (e.g. "0r", "3u", "12w") excludes mapped libraries ("txt"), "cwd", "rtd".
    if let first = columns[3].first, first.isNumber {
      count += 1
    }
  }
  return count
}

private func hostOpenFDCount() -> Int {
  (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
}

private func sampleProcessSnapshot() -> ProcessSnapshot {
  let qwenChildren = childQwenProcesses()
  let totalRSSKB = qwenChildren.reduce(0) { $0 + $1.rssKB }
  let totalFDs = qwenChildren.reduce(0) { $0 + countOpenFDs(for: $1.pid) }
  return ProcessSnapshot(
    qwenPIDs: qwenChildren.map(\.pid),
    qwenRSSMB: Double(totalRSSKB) / 1024.0,
    qwenOpenFDs: totalFDs,
    hostOpenFDs: hostOpenFDCount()
  )
}

private func loadFixture(at url: URL, requiredTerms: [String], contextWindow: String) throws -> FixtureCase {
  let input = try AVAudioFile(forReading: url, commonFormat: .pcmFormatFloat32, interleaved: false)
  guard input.length > 0 else {
    throw StressError.failed("Empty fixture audio: \(url.lastPathComponent)")
  }
  let buffer = try readRecognitionAudioFrames(input, count: AVAudioFrameCount(input.length))
  guard let channel = buffer.floatChannelData?[0] else {
    throw StressError.failed("Could not read float PCM samples for \(url.lastPathComponent)")
  }
  let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
  let sampleRate = input.processingFormat.sampleRate
  return FixtureCase(
    filename: url.lastPathComponent,
    samples: samples,
    sampleRate: sampleRate,
    durationSeconds: Double(samples.count) / sampleRate,
    requiredTerms: requiredTerms,
    contextWindow: contextWindow
  )
}

private func percentile(_ sorted: [Double], p: Double) -> Double {
  guard !sorted.isEmpty else { return 0 }
  let rank = Int(ceil(p * Double(sorted.count))) - 1
  return sorted[max(0, min(sorted.count - 1, rank))]
}

private func formatLatencyLine(_ label: String, samplesMs: [Double]) -> String {
  guard !samplesMs.isEmpty else { return "\(label): n=0" }
  let sorted = samplesMs.sorted()
  let mean = sorted.reduce(0, +) / Double(sorted.count)
  return String(
    format: "%@ (n=%d): min=%.1fms P50=%.1fms P95=%.1fms max=%.1fms mean=%.1fms",
    label,
    sorted.count,
    sorted.first ?? 0,
    percentile(sorted, p: 0.50),
    percentile(sorted, p: 0.95),
    sorted.last ?? 0,
    mean
  )
}

private func runWithWatchdog<T: Sendable>(
  label: String,
  timeoutSeconds: Double,
  operation: @escaping @Sendable () async throws -> T
) async throws -> T {
  let watchdog = DispatchWorkItem {
    fputs("FAIL: HANG WATCHDOG triggered on \(label) after \(String(format: "%.1f", timeoutSeconds))s\n", stderr)
    for child in childQwenProcesses() {
      kill(child.pid, SIGKILL)
    }
    _exit(124)
  }
  DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds, execute: watchdog)
  defer { watchdog.cancel() }
  return try await operation()
}

private func runStressSuite() async throws {
  let env = ProcessInfo.processInfo.environment
  guard let runtimePath = env["LINEA_QWEN_RUNTIME"],
        let modelPath = env["LINEA_MODEL_PATH"],
        let fixturesDirPath = env["LINEA_FIXTURES_DIR"],
        let architecture = QwenRuntimeConfiguration.Architecture(rawValue: env["LINEA_RUNTIME_ARCH"] ?? "")
  else {
    throw StressError.failed("Set LINEA_QWEN_RUNTIME, LINEA_MODEL_PATH, LINEA_FIXTURES_DIR, and LINEA_RUNTIME_ARCH.")
  }

  let totalRuns = max(1, Int(env["LINEA_STRESS_RUNS"] ?? "100") ?? 100)
  let maxRunSeconds = max(5.0, Double(env["LINEA_STRESS_MAX_RUN_SECONDS"] ?? "45") ?? 45.0)
  let maxRSSGrowthMB = Double(env["LINEA_STRESS_MAX_RSS_GROWTH_MB"] ?? "512") ?? 512.0
  let maxFDGrowth = Int(env["LINEA_STRESS_MAX_FD_GROWTH"] ?? "32") ?? 32
  let enablePreviews = (env["LINEA_STRESS_ENABLE_PREVIEWS"] ?? "1") != "0"
  let enableCancels = (env["LINEA_STRESS_ENABLE_CANCELS"] ?? "1") != "0"
  let modelProfileLabel = env["LINEA_MODEL_PROFILE"] ?? "custom"

  let runtime = QwenRuntimeConfiguration(
    runtimeURL: URL(fileURLWithPath: runtimePath),
    modelURL: URL(fileURLWithPath: modelPath),
    architecture: architecture
  )
  let fixturesDir = URL(fileURLWithPath: fixturesDirPath, isDirectory: true)
  let fixtureSpecs: [(String, [String], String)] = [
    ("reference-004.wav", ["Qwen3-ASR", "0.6B", "4-bit", "MLX"], "Cursor — Qwen3-ASR 0.6B MLX benchmark"),
    ("developer-branch.wav", ["dev/1.1"], "Terminal — git checkout dev/1.1"),
    ("spoken-decimal.wav", ["3.14159263"], "Notes — constant precision check"),
    ("developer-list.wav", ["1. 修复登录", "2. 补充测试", "3. 发布版本"], "Notes — release checklist"),
    ("developer-paragraphs.wav", ["接口已经修复", "接下来补测试", "最后发布版本"], "Cursor — release notes"),
    ("developer-spelled-branch.wav", ["dev/1.1"], "Terminal — branch dev/1.1"),
  ]
  let fixtures: [FixtureCase] = try fixtureSpecs.map { name, terms, windowTitle in
    try loadFixture(
      at: fixturesDir.appendingPathComponent(name),
      requiredTerms: terms,
      contextWindow: windowTitle
    )
  }

  // Keep server warm throughout the endurance run so idle timeout never interferes.
  setQwenIdlePolicy(.alwaysWarm)
  defer {
    stopQwen()
  }

  let syntheticExtraVocab = (1...120).map { idx in
    WorkspaceVocabularyEntry(canonical: "StressNode\(idx)", aliases: ["Stress Node \(idx)"])
  }
  let fullPostVocab = defaultDeveloperVocabulary + defaultTechLexicon + syntheticExtraVocab
  let recentTracker = RecentVocabularyTracker(ttl: 900, limit: 32)
  let diag = DiagnosticCounters()

  var allFinalLatenciesMs: [Double] = []
  var warmFinalLatenciesMs: [Double] = []
  var previewLatenciesMs: [Double] = []
  var cancelDrainLatenciesMs: [Double] = []
  var postProcessLatenciesMs: [Double] = []
  allFinalLatenciesMs.reserveCapacity(totalRuns)
  warmFinalLatenciesMs.reserveCapacity(max(0, totalRuns - 1))

  var passed = 0
  var failed = 0
  var failureMessages: [String] = []
  var previewsExecuted = 0
  var previewFailures = 0
  var cancelBurstsExecuted = 0
  var cancelledTasksExecuted = 0
  var cancelFailures = 0

  var startSnapshot: ProcessSnapshot?
  var midSnapshot: ProcessSnapshot?
  var endSnapshot: ProcessSnapshot?
  var peakQwenRSSMB: Double = 0
  var peakQwenOpenFDs = 0
  let midRun = max(1, totalRuns / 2)

  fputs(
    "Starting \(totalRuns)-run real ASR endurance test | profile=\(modelProfileLabel) model=\(URL(fileURLWithPath: modelPath).lastPathComponent) arch=\(architecture.rawValue) previews=\(enablePreviews) cancels=\(enableCancels)\n",
    stderr
  )

  let suiteStarted = ProcessInfo.processInfo.systemUptime

  for runIndex in 1...totalRuns {
    let fixture = fixtures[(runIndex - 1) % fixtures.count]

    // Dynamic hotwords selection (production pipeline, rotating context per run)
    let hotwordsStarted = ProcessInfo.processInfo.systemUptime
    let context = CapturedContextSnapshot(
      appName: runIndex % 2 == 0 ? "Cursor" : "Terminal",
      windowTitle: fixture.contextWindow,
      surroundingText: "排查 StressNode\((runIndex % 120) + 1) 在 dev/1.1 分支的接口状态"
    )
    let dynamicHotwords = selectDynamicRecognitionHotwords(
      context: context,
      recentTerms: recentTracker.activeTerms(),
      branchHotwords: defaultBranchHotwords,
      personalEntries: syntheticExtraVocab,
      workspaceEntries: [],
      techLexiconEntries: defaultTechLexicon,
      maxCount: qwenPromptHotwordLimit
    )
    let hotwordsMs = (ProcessInfo.processInfo.systemUptime - hotwordsStarted) * 1000.0
    // Keep fixture benchmark terms plus rotating dynamic terms (avoiding standalone "Qwen" splitting "Qwen3-ASR" on 0.6B).
    let hotwords = defaultRecognitionHotwords + dynamicHotwords.filter {
      let lower = $0.lowercased()
      return lower != "qwen" && !defaultRecognitionHotwords.contains($0)
    }.prefix(8)

    // 1. Interleaved live-preview call on ~55% audio prefix (every 3rd run, when not a cancel burst)
    if enablePreviews && runIndex % 3 == 0 && (!enableCancels || runIndex % 5 != 0) {
      let prefixCount = max(8_000, Int(Double(fixture.samples.count) * 0.55))
      let prefixSamples = Array(fixture.samples.prefix(prefixCount))
      let previewStarted = ProcessInfo.processInfo.systemUptime
      do {
        _ = try await runWithWatchdog(label: "run \(runIndex) live-preview", timeoutSeconds: maxRunSeconds) {
          try await Task.detached(priority: .userInitiated) {
            try transcribePCMChunkWithQwen(
              samples: prefixSamples,
              sampleRate: fixture.sampleRate,
              runtime: runtime,
              hotwords: hotwords,
              language: .chinesePrimary
            )
          }.value
        }
        previewsExecuted += 1
        previewLatenciesMs.append((ProcessInfo.processInfo.systemUptime - previewStarted) * 1000.0)
      } catch {
        previewFailures += 1
        failureMessages.append("Run \(runIndex) live-preview failed (\(fixture.filename)): \(error.localizedDescription)")
      }
    }

    // 2. Simulated cancellation bursts (overlapping production key-release race & rapid 3x bursts)
    var overlappingCancelTask: Task<Double, Never>? = nil
    if enableCancels && runIndex % 20 == 0 {
      // Rapid 3x back-to-back cancel burst
      cancelBurstsExecuted += 1
      let burstSamples = fixture.samples
      for burstStep in 0..<3 {
        let cancelTask = Task.detached(priority: .userInitiated) {
          _ = try? transcribePCMChunkWithQwen(
            samples: burstSamples,
            sampleRate: fixture.sampleRate,
            runtime: runtime,
            hotwords: hotwords,
            language: .chinesePrimary
          )
        }
        try? await Task.sleep(nanoseconds: UInt64((10 + burstStep * 8) * 1_000_000))
        let cancelStarted = ProcessInfo.processInfo.systemUptime
        cancelTask.cancel()
        _ = try await runWithWatchdog(label: "run \(runIndex) cancel-burst-\(burstStep)", timeoutSeconds: 20.0) {
          await cancelTask.value
        }
        cancelDrainLatenciesMs.append((ProcessInfo.processInfo.systemUptime - cancelStarted) * 1000.0)
        cancelledTasksExecuted += 1
      }
    } else if enableCancels && runIndex % 5 == 0 {
      // Single live-preview cancelled right before final transcribePCMWithQwen (exact key-release race)
      cancelBurstsExecuted += 1
      let raceSamples = Array(fixture.samples.prefix(max(8_000, Int(Double(fixture.samples.count) * 0.70))))
      let delayMs: UInt64 = [15, 30, 45, 70][(runIndex / 5) % 4]
      let inFlightPreview = Task.detached(priority: .userInitiated) {
        _ = try? transcribePCMChunkWithQwen(
          samples: raceSamples,
          sampleRate: fixture.sampleRate,
          runtime: runtime,
          hotwords: hotwords,
          language: .chinesePrimary
        )
      }
      try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
      let cancelStarted = ProcessInfo.processInfo.systemUptime
      inFlightPreview.cancel()
      cancelledTasksExecuted += 1
      overlappingCancelTask = Task {
        await inFlightPreview.value
        return (ProcessInfo.processInfo.systemUptime - cancelStarted) * 1000.0
      }
    }

    // 3. Final recognition through production transcribePCMWithQwen
    let finalStarted = ProcessInfo.processInfo.systemUptime
    let samples = fixture.samples
    let sampleRate = fixture.sampleRate
    do {
      let rawTranscript = try await runWithWatchdog(label: "run \(runIndex) final ASR (\(fixture.filename))", timeoutSeconds: maxRunSeconds) {
        try await Task.detached(priority: .userInitiated) {
          try transcribePCMWithQwen(
            samples: samples,
            sampleRate: sampleRate,
            runtime: runtime,
            hotwords: hotwords,
            language: .chinesePrimary,
            diagnostics: { event in diag.record(event) }
          )
        }.value
      }
      let asrMs = (ProcessInfo.processInfo.systemUptime - finalStarted) * 1000.0
      allFinalLatenciesMs.append(asrMs)
      if runIndex > 1 {
        warmFinalLatenciesMs.append(asrMs)
      }

      if let overlappingCancelTask {
        let drainMs = try await runWithWatchdog(label: "run \(runIndex) cancel-drain", timeoutSeconds: 15.0) {
          await overlappingCancelTask.value
        }
        cancelDrainLatenciesMs.append(drainMs)
      }

      // 4. Production post-processing pipeline
      let postStarted = ProcessInfo.processInfo.systemUptime
      let normalized = applyWorkspaceVocabulary(to: rawTranscript, entries: fullPostVocab)
      let formatted = formattedTranscript(normalized, paragraphBreaks: true)
      recentTracker.recordMatches(in: formatted, entries: defaultDeveloperVocabulary)
      let postMs = hotwordsMs + (ProcessInfo.processInfo.systemUptime - postStarted) * 1000.0
      postProcessLatenciesMs.append(postMs)

      let missing = fixture.requiredTerms.filter { !formatted.contains($0) }
      if formatted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !missing.isEmpty {
        failed += 1
        failureMessages.append(
          "Run \(runIndex) (\(fixture.filename)) missing terms \(missing); got: \(formatted)"
        )
      } else {
        passed += 1
      }
    } catch {
      failed += 1
      if overlappingCancelTask != nil {
        cancelFailures += 1
      }
      failureMessages.append("Run \(runIndex) (\(fixture.filename)) hotwords=\(hotwords) threw: \(error.localizedDescription)")
    }

    // 5. Resource telemetry snapshots at start (run 1), mid, end, and periodic progress
    if runIndex == 1 || runIndex == midRun || runIndex == totalRuns || runIndex % 10 == 0 {
      let snap = sampleProcessSnapshot()
      if snap.qwenRSSMB > peakQwenRSSMB { peakQwenRSSMB = snap.qwenRSSMB }
      if snap.qwenOpenFDs > peakQwenOpenFDs { peakQwenOpenFDs = snap.qwenOpenFDs }
      if runIndex == 1 { startSnapshot = snap }
      if runIndex == midRun { midSnapshot = snap }
      if runIndex == totalRuns { endSnapshot = snap }
      if runIndex == 1 || runIndex % 10 == 0 || runIndex == totalRuns {
        let lastMs = allFinalLatenciesMs.last ?? 0
        fputs(
          String(
            format: "[%d/%d] ok=%d fail=%d fixture=%@ asr=%.0fms qwen_pids=%@ qwen_rss=%.1fMB qwen_fds=%d host_fds=%d\n",
            runIndex, totalRuns, passed, failed, fixture.filename, lastMs,
            snap.qwenPIDs.map(String.init).joined(separator: ","),
            snap.qwenRSSMB, snap.qwenOpenFDs, snap.hostOpenFDs
          ),
          stderr
        )
      }
    }
  }

  let totalElapsed = ProcessInfo.processInfo.systemUptime - suiteStarted

  // Explicitly shut down Qwen server and verify zero orphan qwen-asr children remain.
  stopQwen()
  var remainingOrphans = childQwenProcesses()
  for _ in 0..<20 where !remainingOrphans.isEmpty {
    try? await Task.sleep(nanoseconds: 100_000_000)
    remainingOrphans = childQwenProcesses()
  }

  let counters = diag.snapshot()
  let sStart = startSnapshot ?? ProcessSnapshot(qwenPIDs: [], qwenRSSMB: 0, qwenOpenFDs: 0, hostOpenFDs: hostOpenFDCount())
  let sMid = midSnapshot ?? sStart
  let sEnd = endSnapshot ?? sMid
  let rssGrowthMB = sEnd.qwenRSSMB - sStart.qwenRSSMB
  let qwenFDGrowth = sEnd.qwenOpenFDs - sStart.qwenOpenFDs
  let hostFDGrowth = sEnd.hostOpenFDs - sStart.hostOpenFDs

  print("=== Linea Lite \(totalRuns)-Run ASR Endurance Report ===")
  print("Profile: \(modelProfileLabel) | Model: \(URL(fileURLWithPath: modelPath).lastPathComponent) | Arch: \(architecture.rawValue)")
  print(String(format: "Completions: %d/%d passed (%d failed) in %.1fs", passed, totalRuns, failed, totalElapsed))
  print("Live previews: \(previewsExecuted) ok, \(previewFailures) failed | Cancel bursts: \(cancelBurstsExecuted) (\(cancelledTasksExecuted) cancelled tasks, \(cancelFailures) post-cancel failures)")
  print(String(format: "Server events: cold_starts=%d warm_hits=%d retries=%d total_server_ready=%.3fs", counters.coldStarts, counters.warmHits, counters.retries, counters.serverReadySeconds))
  print(formatLatencyLine("ASR final (all)", samplesMs: allFinalLatenciesMs))
  if !warmFinalLatenciesMs.isEmpty {
    print(formatLatencyLine("ASR final (warm 2..N)", samplesMs: warmFinalLatenciesMs))
  }
  if !previewLatenciesMs.isEmpty {
    print(formatLatencyLine("ASR live-preview", samplesMs: previewLatenciesMs))
  }
  if !cancelDrainLatenciesMs.isEmpty {
    print(formatLatencyLine("Cancel drain", samplesMs: cancelDrainLatenciesMs))
  }
  print(formatLatencyLine("Post-processing (hotwords+vocab+format)", samplesMs: postProcessLatenciesMs))
  print(String(format: "qwen-asr RSS: start=%.1fMB mid=%.1fMB end=%.1fMB peak=%.1fMB delta=%+.1fMB (limit %.1fMB)", sStart.qwenRSSMB, sMid.qwenRSSMB, sEnd.qwenRSSMB, peakQwenRSSMB, rssGrowthMB, maxRSSGrowthMB))
  print("qwen-asr open FDs: start=\(sStart.qwenOpenFDs) mid=\(sMid.qwenOpenFDs) end=\(sEnd.qwenOpenFDs) peak=\(peakQwenOpenFDs) delta=\(qwenFDGrowth >= 0 ? "+\(qwenFDGrowth)" : "\(qwenFDGrowth)") (limit \(maxFDGrowth))")
  print("qwen-asr PIDs: start=\(sStart.qwenPIDs) mid=\(sMid.qwenPIDs) end=\(sEnd.qwenPIDs)")
  print("Host open FDs: start=\(sStart.hostOpenFDs) mid=\(sMid.hostOpenFDs) end=\(sEnd.hostOpenFDs) delta=\(hostFDGrowth >= 0 ? "+\(hostFDGrowth)" : "\(hostFDGrowth)") (limit \(maxFDGrowth))")
  print("Orphan qwen-asr children after stopQwen(): \(remainingOrphans.count)")

  var gateErrors: [String] = []
  if passed != totalRuns || failed != 0 {
    gateErrors.append("Expected \(totalRuns)/\(totalRuns) completions, got \(passed)/\(totalRuns) (\(failed) failed).")
  }
  if previewFailures > 0 {
    gateErrors.append("Encountered \(previewFailures) live-preview failures.")
  }
  if cancelFailures > 0 {
    gateErrors.append("Encountered \(cancelFailures) post-cancel recognition failures.")
  }
  if !remainingOrphans.isEmpty {
    gateErrors.append("Found \(remainingOrphans.count) orphan qwen-asr child processes: \(remainingOrphans.map(\.pid)).")
  }
  if sStart.qwenRSSMB > 0 && rssGrowthMB > maxRSSGrowthMB {
    gateErrors.append(String(format: "qwen-asr RSS grew by %.1fMB (exceeds %.1fMB ceiling).", rssGrowthMB, maxRSSGrowthMB))
  }
  if sStart.qwenOpenFDs > 0 && qwenFDGrowth > maxFDGrowth {
    gateErrors.append("qwen-asr open FDs grew by \(qwenFDGrowth) (exceeds \(maxFDGrowth) ceiling).")
  }
  if sStart.hostOpenFDs > 0 && hostFDGrowth > maxFDGrowth {
    gateErrors.append("Host open FDs grew by \(hostFDGrowth) (exceeds \(maxFDGrowth) ceiling).")
  }

  for msg in failureMessages.prefix(20) {
    fputs("  DETAIL: \(msg)\n", stderr)
  }
  if !gateErrors.isEmpty {
    for err in gateErrors {
      fputs("GATE FAIL: \(err)\n", stderr)
    }
    throw StressError.failed(gateErrors.joined(separator: " "))
  }
  print("PASS: \(totalRuns)/\(totalRuns) real ASR endurance stability gates passed")
}

do {
  try await runStressSuite()
} catch {
  fputs("Stress suite failed: \(error.localizedDescription)\n", stderr)
  exit(1)
}
