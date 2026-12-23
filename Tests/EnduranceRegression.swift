import AppKit
import Foundation

private func enduranceExpect(
  _ condition: @autoclosure () -> Bool,
  _ message: @autoclosure () -> String,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  guard condition() else {
    fputs("FAIL: endurance regression: \(message()) (\(file):\(line))\n", stderr)
    exit(1)
  }
}

func runEnduranceRegressionTests() throws {
  try runLivePauseChunkerEndurance()
  runLiveTranscriptStateEndurance()
  runDictationShortcutStateEndurance()
  try runHistoryStoreEndurance()
  runRecentVocabularyTrackerEndurance()
  runDynamicHotwordSelectionEndurance()
  runWorkspaceVocabularyEndurance()
  runFormattedTranscriptEndurance()
  runQwenRuntimeHelperEndurance()
  print("PASS: 100-cycle in-process endurance tests (chunker, preview, shortcut, history, tracker, hotwords, vocabulary, formatter, runtime helpers)")
}

private func runLivePauseChunkerEndurance() throws {
  let sampleRate = 16_000
  let batchSize = 1_600 // 100 ms tap batches
  var config = LivePauseChunker.Configuration()
  config.sampleRate = sampleRate
  config.minSpeechBeforeCut = 1.2
  config.pauseDuration = 0.40
  config.maxContinuousChunk = 4.0
  config.forcedCutSearchWindow = 1.0
  config.forcedCutOverlap = 0.25

  for cycle in 0..<100 {
    var chunker = LivePauseChunker(configuration: config)
    let roomFloor: Float = (cycle % 2 == 0) ? 0.0008 : 0.0040
    let speechAmp: Float = (cycle % 3 == 0) ? 0.14 : 0.09
    var pcm: [Float] = []
    pcm.reserveCapacity(sampleRate * 8)
    var emittedRanges: [Range<Int>] = []

    func appendFrames(count: Int, amplitude: Float, phaseOffset: Int) {
      for i in 0..<count {
        let angle = Double(phaseOffset + i) * 0.08
        pcm.append(amplitude * Float(sin(angle)))
      }
      emittedRanges.append(contentsOf: chunker.consume(samples: pcm))
    }

    // 1. Ambient intro (0.3s) + voiced segment (1.6s) + natural pause (0.6s)
    var offset = 0
    for _ in 0..<3 {
      appendFrames(count: batchSize, amplitude: roomFloor, phaseOffset: offset)
      offset += batchSize
    }
    for _ in 0..<16 {
      appendFrames(count: batchSize, amplitude: speechAmp, phaseOffset: offset)
      offset += batchSize
    }
    for _ in 0..<6 {
      appendFrames(count: batchSize, amplitude: roomFloor, phaseOffset: offset)
      offset += batchSize
    }
    enduranceExpect(
      emittedRanges.count == 1,
      "cycle \(cycle): expected 1 natural-pause chunk, got \(emittedRanges.count)"
    )
    let firstChunk = emittedRanges[0]
    enduranceExpect(
      firstChunk.lowerBound == 0 && firstChunk.upperBound == chunker.committedSampleCount,
      "cycle \(cycle): natural pause chunk must align with committedSampleCount"
    )

    // 2. Continuous speech past maxContinuousChunk (4.5s) to exercise forced-cut overlap fallback
    let beforeForcedCount = emittedRanges.count
    for _ in 0..<45 {
      appendFrames(count: batchSize, amplitude: speechAmp, phaseOffset: offset)
      offset += batchSize
    }
    enduranceExpect(
      emittedRanges.count > beforeForcedCount,
      "cycle \(cycle): continuous speech must emit forced fallback cut"
    )
    let forcedChunk = emittedRanges.last!
    enduranceExpect(
      forcedChunk.upperBound - chunker.committedSampleCount == config.forcedOverlapSamples,
      "cycle \(cycle): forced fallback cut must preserve exact overlap"
    )

    // 3. Final tail behavior: voiced vs room-floor silence
    if cycle % 2 == 0 {
      for _ in 0..<4 {
        appendFrames(count: batchSize, amplitude: speechAmp, phaseOffset: offset)
        offset += batchSize
      }
      guard let tail = chunker.finalTailRange(totalSamples: pcm.count) else {
        enduranceExpect(false, "cycle \(cycle): expected non-nil voiced tail range")
        return
      }
      enduranceExpect(
        chunker.tailHasPotentialSpeech(samples: pcm[tail]),
        "cycle \(cycle): voiced tail must report potential speech"
      )
      enduranceExpect(
        chunker.hasAudioAboveSilenceFloor(samples: pcm[tail]),
        "cycle \(cycle): voiced tail must be above silence floor"
      )
    } else {
      // Pure silence tail check on fresh post-pause slice
      let quietTail = [Float](repeating: roomFloor * 0.5, count: sampleRate / 2)
      enduranceExpect(
        !chunker.tailHasPotentialSpeech(samples: quietTail[...]),
        "cycle \(cycle): room-floor tail must not trigger speech"
      )
      enduranceExpect(
        !chunker.hasAudioAboveSilenceFloor(samples: quietTail[...]),
        "cycle \(cycle): room-floor tail must stay at silence floor"
      )
    }

    // Verify monotonic upper bounds across all emitted chunks
    for idx in 1..<emittedRanges.count {
      enduranceExpect(
        emittedRanges[idx].upperBound > emittedRanges[idx - 1].upperBound,
        "cycle \(cycle): chunk upper bounds must strictly advance"
      )
    }
  }
}

private func runLiveTranscriptStateEndurance() {
  for cycle in 0..<100 {
    var state = LiveTranscriptState(
      sampleRate: 16_000,
      minInitialPreviewDuration: 0.50,
      minDeltaPreviewDuration: 0.35,
      minCooldownDuration: 0.20,
      trailingSettleDuration: 0.22,
      minCacheTrailingSilenceDuration: 0.18
    )

    // Initial speech below threshold must not trigger preview
    enduranceExpect(
      state.beginPreviewIfReady(totalSamples: 6_000, speechStartSample: 0, lastSpeechSample: 6_000) == nil,
      "cycle \(cycle): preview must wait for minInitialPreviewDuration"
    )

    // First valid live preview
    guard let firstReq = state.beginPreviewIfReady(
      totalSamples: 12_000, speechStartSample: 0, lastSpeechSample: 11_000
    ) else {
      enduranceExpect(false, "cycle \(cycle): first preview should begin")
      return
    }
    enduranceExpect(state.isPreviewInFlight, "cycle \(cycle): preview should be in flight")
    // Single-flight gate must block concurrent requests
    enduranceExpect(
      state.beginPreviewIfReady(totalSamples: 20_000, speechStartSample: 0, lastSpeechSample: 19_000) == nil,
      "cycle \(cycle): single-flight gate must reject overlapping preview"
    )

    // Cancel and recover on even cycles; complete normally on odd cycles
    if cycle % 2 == 0 {
      state.cancelInFlightPreview(generation: firstReq.generation, currentTotalSamples: 14_000)
      enduranceExpect(!state.isPreviewInFlight, "cycle \(cycle): cancelled preview must clear in-flight flag")
      // Stale completion for cancelled generation must be ignored after a new request starts
      guard let retryReq = state.beginPreviewIfReady(
        totalSamples: 22_000, speechStartSample: 0, lastSpeechSample: 18_000
      ) else {
        enduranceExpect(false, "cycle \(cycle): retry preview should begin after cancel")
        return
      }
      enduranceExpect(
        !state.completePreview(
          generation: firstReq.generation,
          committedMark: firstReq.committedMark,
          sampleEnd: firstReq.range.upperBound,
          completedAtTotalSamples: 22_000,
          text: "stale draft"
        ),
        "cycle \(cycle): stale generation completion must be rejected"
      )
      enduranceExpect(
        state.completePreview(
          generation: retryReq.generation,
          committedMark: retryReq.committedMark,
          sampleEnd: retryReq.range.upperBound,
          completedAtTotalSamples: 23_000,
          text: "第一段草稿 \(cycle)"
        ),
        "cycle \(cycle): active preview completion must apply"
      )
    } else {
      enduranceExpect(
        state.completePreview(
          generation: firstReq.generation,
          committedMark: firstReq.committedMark,
          sampleEnd: firstReq.range.upperBound,
          completedAtTotalSamples: 12_500,
          text: "第一段草稿 \(cycle)"
        ),
        "cycle \(cycle): first preview completion must apply"
      )
    }

    // Dispatch a finalized background pause chunk -> invalidates in-flight previews
    let chunkIdx = state.registerDispatchedChunk(newCommittedSampleCount: 24_000)
    enduranceExpect(chunkIdx == 0, "cycle \(cycle): first chunk index must be 0")
    enduranceExpect(
      state.beginPreviewIfReady(totalSamples: 36_000, speechStartSample: 24_000, lastSpeechSample: 35_000) == nil,
      "cycle \(cycle): pending confirmed chunk must pause new draft previews"
    )
    // Previous draft stays visible during pending chunk to prevent HUD flicker
    enduranceExpect(!state.displayText().draft.isEmpty, "cycle \(cycle): previous draft should remain visible while chunk is pending")

    state.completeConfirmedChunk(index: chunkIdx, text: "已确认的第一句")
    enduranceExpect(state.pendingConfirmedCount == 0, "cycle \(cycle): pendingConfirmedCount should drain to 0")
    enduranceExpect(state.displayText().confirmed == "已确认的第一句", "cycle \(cycle): confirmed text mismatch")
    enduranceExpect(state.displayText().draft.isEmpty, "cycle \(cycle): stale draft must clear after confirmed chunk completes")

    // New tail preview with trailing silence for lossless reusableFinalTail check
    guard let tailReq = state.beginPreviewIfReady(
      totalSamples: 40_000, speechStartSample: 25_000, lastSpeechSample: 35_000
    ) else {
      enduranceExpect(false, "cycle \(cycle): tail preview should begin after confirmed chunk")
      return
    }
    enduranceExpect(
      state.completePreview(
        generation: tailReq.generation,
        committedMark: tailReq.committedMark,
        sampleEnd: tailReq.range.upperBound,
        completedAtTotalSamples: 40_500,
        text: "第二句尾巴"
      ),
      "cycle \(cycle): tail preview completion must apply"
    )

    // Reusable tail cache hit when trailing silence is clean, miss when speech follows
    enduranceExpect(
      state.reusableFinalTail(
        totalSamples: 41_000,
        lastSpeechSample: 35_000,
        trailingAfterPreviewHasSpeech: false
      ) == "第二句尾巴",
      "cycle \(cycle): clean trailing silence should allow lossless tail reuse"
    )
    enduranceExpect(
      state.reusableFinalTail(
        totalSamples: 41_000,
        lastSpeechSample: 35_000,
        trailingAfterPreviewHasSpeech: true
      ) == nil,
      "cycle \(cycle): trailing speech after preview must invalidate cache reuse"
    )

    // In-flight preview reuse gate: adopt when trailing silence is clean, reject when speech followed
    enduranceExpect(
      state.canReuseInFlightPreview(
        committedMark: tailReq.committedMark,
        sampleEnd: tailReq.range.upperBound,
        totalSamples: 41_000,
        lastSpeechSample: 35_000,
        trailingAfterPreviewHasSpeech: false
      ),
      "cycle \(cycle): in-flight preview covering trailing silence should be adoptable"
    )
    enduranceExpect(
      !state.canReuseInFlightPreview(
        committedMark: tailReq.committedMark,
        sampleEnd: tailReq.range.upperBound,
        totalSamples: 41_000,
        lastSpeechSample: 35_000,
        trailingAfterPreviewHasSpeech: true
      ),
      "cycle \(cycle): trailing speech must block in-flight preview adoption"
    )

    // Caption compaction must strictly bound long text
    let compacted = compactLiveCaption(
      confirmed: String(repeating: "确认内容", count: 30),
      draft: "最新实时尾部 \(cycle)",
      maxCharacters: 64
    )
    enduranceExpect(
      compacted.confirmed.count + compacted.draft.count <= 65,
      "cycle \(cycle): compactLiveCaption exceeded budget"
    )
  }
}

private func runDictationShortcutStateEndurance() {
  var shortcut = DictationShortcutState()
  var ptt = PushToTalkState()
  var customState = CustomShortcutState()
  let customShortcut = CustomShortcut(
    keyCode: 2,
    modifiers: NSEvent.ModifierFlags([.control, .option]).rawValue,
    keyLabel: "D"
  )

  var t = 0.0
  for cycle in 0..<100 {
    switch cycle % 4 {
    case 0:
      // Tap to latch, then tap again to stop
      enduranceExpect(shortcut.press(at: t) == .start, "cycle \(cycle): tap start")
      enduranceExpect(shortcut.wantsRecording, "cycle \(cycle): wantsRecording after press")
      t += 0.12
      enduranceExpect(shortcut.release(at: t) == .continueRecording, "cycle \(cycle): tap release latches")
      enduranceExpect(shortcut.isLatched, "cycle \(cycle): should be latched")
      t += 0.80
      enduranceExpect(shortcut.press(at: t) == .stop, "cycle \(cycle): second tap stops")
      enduranceExpect(!shortcut.wantsRecording && !shortcut.isLatched, "cycle \(cycle): unlatched after stop")
      t += 0.08
      enduranceExpect(shortcut.release(at: t) == nil, "cycle \(cycle): release after stop is no-op")
    case 1:
      // Deliberate hold >= 0.6s
      enduranceExpect(shortcut.press(at: t) == .start, "cycle \(cycle): hold start")
      t += 0.95
      enduranceExpect(shortcut.release(at: t) == .stop, "cycle \(cycle): hold release stops")
      enduranceExpect(!shortcut.wantsRecording && !shortcut.isLatched, "cycle \(cycle): idle after hold")
    case 2:
      // Rapid back-to-back press + Esc reset mid-recording
      enduranceExpect(shortcut.press(at: t) == .start, "cycle \(cycle): rapid start")
      t += 0.03
      shortcut.reset()
      enduranceExpect(!shortcut.wantsRecording && !shortcut.isLatched, "cycle \(cycle): reset clears state")
      t += 0.02
      enduranceExpect(shortcut.release(at: t) == nil, "cycle \(cycle): release after reset is no-op")
    default:
      // Latched + Esc reset mid-flight + immediate re-press (<50ms)
      enduranceExpect(shortcut.press(at: t) == .start, "cycle \(cycle): latch-cancel start")
      t += 0.10
      enduranceExpect(shortcut.release(at: t) == .continueRecording, "cycle \(cycle): latch-cancel latched")
      t += 0.04
      shortcut.reset()
      enduranceExpect(!shortcut.wantsRecording && !shortcut.isLatched, "cycle \(cycle): latch-cancel reset")
      t += 0.03
      enduranceExpect(shortcut.press(at: t) == .start, "cycle \(cycle): immediate re-press starts")
      t += 0.70
      enduranceExpect(shortcut.release(at: t) == .stop, "cycle \(cycle): immediate re-press stops cleanly")
    }
    t += 0.05

    // Exercise PushToTalkState & CustomShortcutState alongside
    enduranceExpect(ptt.transition(to: true) == .pressed, "cycle \(cycle): ptt press")
    enduranceExpect(ptt.transition(to: true) == nil, "cycle \(cycle): ptt duplicate press ignored")
    enduranceExpect(ptt.transition(to: false) == .released, "cycle \(cycle): ptt release")
    enduranceExpect(ptt.transition(to: false) == nil, "cycle \(cycle): ptt duplicate release ignored")

    enduranceExpect(
      customState.transition(
        keyCode: 2, type: .keyDown, flags: customShortcut.flags, isRepeat: false, shortcut: customShortcut
      ) == .pressed,
      "cycle \(cycle): custom shortcut press"
    )
    enduranceExpect(
      customState.transition(
        keyCode: 2, type: .keyUp, flags: customShortcut.flags, isRepeat: false, shortcut: customShortcut
      ) == .released,
      "cycle \(cycle): custom shortcut release"
    )
  }
  enduranceExpect(!shortcut.wantsRecording && !shortcut.isLatched, "shortcut state must finish idle")
  enduranceExpect(!ptt.isPressed && !customState.isPressed, "ptt and custom states must finish idle")
}

private func runHistoryStoreEndurance() throws {
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("linea-lite-endurance-history-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: dir) }
  let fileURL = dir.appendingPathComponent("history.json")
  let limit = 50
  let store = HistoryStore(url: fileURL, limit: limit)
  let baseTime = Date(timeIntervalSince1970: 1_800_000_000)

  for cycle in 0..<120 {
    let timestamp = baseTime.addingTimeInterval(Double(cycle * 60))
    let entry = HistoryEntry(
      id: "endurance-\(cycle)",
      createdAt: timestamp,
      text: "第 \(cycle) 次识别结果：检查 TypeScript 接口和 dev/1.1 发布进度。",
      duration: 1.5 + Double(cycle % 5) * 0.4,
      appName: cycle % 2 == 0 ? "Cursor" : "Notes"
    )
    enduranceExpect(store.append(entry, now: timestamp), "cycle \(cycle): HistoryStore.append failed")
    enduranceExpect(
      store.entries.count == min(cycle + 1, limit),
      "cycle \(cycle): unexpected entry count \(store.entries.count)"
    )
    enduranceExpect(
      store.entries.first?.id == "endurance-\(cycle)",
      "cycle \(cycle): newest entry must be first"
    )
    if cycle > 0 && cycle % 25 == 0 {
      enduranceExpect(
        store.update(id: "endurance-\(cycle)", text: "已修订第 \(cycle) 次结果"),
        "cycle \(cycle): HistoryStore.update failed"
      )
    }
  }

  // Verify zero leftover temporary atomic-write files
  let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
  let strayTemps = files.filter { $0.hasPrefix(".history-") || $0.hasSuffix(".tmp") }
  enduranceExpect(strayTemps.isEmpty, "HistoryStore left stray temp files: \(strayTemps)")

  // Verify persistence roundtrip fidelity
  let reloaded = HistoryStore(url: fileURL, limit: limit)
  enduranceExpect(reloaded.entries == store.entries, "reloaded HistoryStore entries diverged after 120 appends")
  enduranceExpect(reloaded.entries.count == limit, "reloaded HistoryStore must retain exact limit \(limit)")

  let queryHits = filteredHistoryEntries(reloaded.entries, query: "endurance")
  enduranceExpect(queryHits.isEmpty, "filter checks text/appName, not internal id")
  let cursorHits = filteredHistoryEntries(reloaded.entries, query: "cursor")
  enduranceExpect(cursorHits.count == limit / 2, "expected \(limit / 2) Cursor entries, got \(cursorHits.count)")

  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(secondsFromGMT: 0)!
  let activity = historyActivity(
    entries: reloaded.entries,
    endingAt: baseTime.addingTimeInterval(Double(120 * 60)),
    days: 7,
    calendar: calendar
  )
  enduranceExpect(activity.reduce(0) { $0 + $1.count } == limit, "activity day totals must sum to entry count")
  let todayEntriesCount = reloaded.todayCount(now: baseTime.addingTimeInterval(Double(119 * 60)), calendar: calendar)
  enduranceExpect(todayEntriesCount == limit, "todayCount expected \(limit), got \(todayEntriesCount)")
  enduranceExpect(
    reloaded.todayCount(now: baseTime.addingTimeInterval(Double(48 * 3600)), calendar: calendar) == 0,
    "todayCount on a future day must return 0"
  )
  enduranceExpect(reloaded.clearAll(), "HistoryStore.clearAll must succeed")
  enduranceExpect(HistoryStore(url: fileURL, limit: limit).entries.isEmpty, "cleared store must reload empty")
  enduranceExpect(
    resolvedAudioInputDeviceID(selection: .systemDefault) == nil,
    "systemDefault audio selection must skip explicit HAL binding"
  )
}

private func runRecentVocabularyTrackerEndurance() {
  let tracker = RecentVocabularyTracker(ttl: 300, limit: 16)
  let vocab = (1...60).map { WorkspaceVocabularyEntry(canonical: "SyntheticSvc\($0)") }
  let start = Date(timeIntervalSince1970: 1_800_000_000)

  for cycle in 0..<120 {
    let now = start.addingTimeInterval(Double(cycle * 10))
    let termA = "SyntheticSvc\((cycle % 60) + 1)"
    let termB = "SyntheticSvc\(((cycle + 7) % 60) + 1)"
    tracker.recordMatches(
      in: "排查 \(termA) 和 \(termB) 的超时问题",
      entries: vocab,
      now: now
    )
    if cycle % 5 == 0 {
      tracker.recordBoost("BoostedTerm\(cycle)", now: now.addingTimeInterval(1))
    }
    let active = tracker.activeTerms(now: now.addingTimeInterval(2))
    enduranceExpect(active.count <= 16, "cycle \(cycle): tracker exceeded LRU limit 16: \(active.count)")
    enduranceExpect(!active.isEmpty, "cycle \(cycle): tracker should have active terms")
    if cycle % 5 == 0 {
      enduranceExpect(active.first == "BoostedTerm\(cycle)", "cycle \(cycle): latest boost must rank first")
    }
  }

  // Advance beyond TTL -> all entries must expire cleanly
  let afterTTL = start.addingTimeInterval(Double(120 * 10 + 400))
  enduranceExpect(tracker.activeTerms(now: afterTTL).isEmpty, "tracker must expire all entries past TTL")
}

private func runDynamicHotwordSelectionEndurance() {
  let personalEntries = (1...200).map { idx in
    WorkspaceVocabularyEntry(
      canonical: "SynthModule\(idx)",
      aliases: ["Synth Module \(idx)"]
    )
  }
  let workspaceEntries = (1...30).map { idx in
    WorkspaceVocabularyEntry(canonical: "WorkspaceCrate\(idx)")
  }
  let branches = ["feat/stability-100", "fix/preview-cancel", "release/v1.9"]

  let started = ProcessInfo.processInfo.systemUptime
  for cycle in 0..<120 {
    let targetIndex = (cycle % 200) + 1
    let unseenIdentifier = "DynamicEdgeNode\(cycle)"
    let context = CapturedContextSnapshot(
      appName: cycle % 2 == 0 ? "Cursor" : "Terminal",
      windowTitle: "SynthModule\(targetIndex) — repo/\(unseenIdentifier).swift",
      surroundingText: "检查 SynthModule\(((targetIndex + 15) % 200) + 1) 与 PostgreSQL 的延迟"
    )
    let recent = ["SynthModule\(((targetIndex + 40) % 200) + 1)", "WorkspaceCrate1"]
    let hotwords = selectDynamicRecognitionHotwords(
      context: context,
      recentTerms: recent,
      branchHotwords: branches,
      personalEntries: personalEntries,
      workspaceEntries: workspaceEntries,
      techLexiconEntries: defaultTechLexicon,
      maxCount: qwenPromptHotwordLimit
    )
    enduranceExpect(
      hotwords.count == qwenPromptHotwordLimit,
      "cycle \(cycle): expected \(qwenPromptHotwordLimit) hotwords, got \(hotwords.count)"
    )
    enduranceExpect(
      Set(hotwords.map { $0.lowercased() }).count == hotwords.count,
      "cycle \(cycle): duplicate hotwords detected"
    )
    enduranceExpect(
      hotwords.prefix(6).contains("SynthModule\(targetIndex)"),
      "cycle \(cycle): window-matched SynthModule\(targetIndex) missing from Tier 1: \(hotwords.prefix(6))"
    )
    enduranceExpect(
      hotwords.contains(unseenIdentifier),
      "cycle \(cycle): unseen context identifier \(unseenIdentifier) not injected"
    )
    enduranceExpect(
      hotwords.contains("feat/stability-100"),
      "cycle \(cycle): active branch missing from hotwords"
    )
  }
  let elapsed = ProcessInfo.processInfo.systemUptime - started
  enduranceExpect(
    elapsed < 10.0,
    String(format: "120 dynamic hotword selections unexpectedly slow: %.2fs", elapsed)
  )
}

private func runWorkspaceVocabularyEndurance() {
  let syntheticEntries = (1...160).map { idx in
    WorkspaceVocabularyEntry(
      canonical: "SynthService\(idx)",
      aliases: ["Synth Service \(idx)", "合成服务\(idx)"],
      phonetics: idx % 4 == 0 ? ["sins service \(idx)"] : []
    )
  }
  let combinedVocab = defaultDeveloperVocabulary + defaultTechLexicon + syntheticEntries
  enduranceExpect(combinedVocab.count >= 300, "expected >= 300 vocabulary entries, got \(combinedVocab.count)")

  let samples: [(input: String, expectedSubstrings: [String])] = [
    (
      "用 Type script 和 Post gres 搭一个 Graph QL 服务，部署到 Cloud flare，并用 Cloud Code 写 CI CD。",
      ["TypeScript", "PostgreSQL", "GraphQL", "Cloudflare", "Claude Code", "CI/CD"]
    ),
    (
      "当前模型使用千问三 ASR 零点六 B 四 bit M L X，同时排查 Synth Service 42 和 合成服务128 的延迟。",
      ["Qwen3-ASR", "0.6B", "4-bit", "MLX", "SynthService42", "SynthService128"]
    ),
    (
      "我们在 Next JS 前端接入 Web socket 实时通道，后端通过 Fast API 和 Click house 记录指标，并在 Git hub 触发 Argo CD 发布，同时同步 Synth Service 99、Synth Service 150 以及 Store kit 的状态，确保整个流水线在百次连续识别下零退化、零泄漏、低延迟稳定运行。",
      ["Next.js", "WebSocket", "FastAPI", "ClickHouse", "GitHub", "ArgoCD", "SynthService99", "SynthService150", "StoreKit"]
    ),
  ]

  var baselineOutputs: [String] = []
  for cycle in 0..<120 {
    let sample = samples[cycle % samples.count]
    let output = applyWorkspaceVocabulary(to: sample.input, entries: combinedVocab)
    for expected in sample.expectedSubstrings {
      enduranceExpect(
        output.contains(expected),
        "cycle \(cycle): missing '\(expected)' in '\(output)'"
      )
    }
    if cycle < samples.count {
      baselineOutputs.append(output)
    } else {
      enduranceExpect(
        output == baselineOutputs[cycle % samples.count],
        "cycle \(cycle): non-deterministic vocabulary output across repeated calls"
      )
    }
  }
}

private func runFormattedTranscriptEndurance() {
  let cases: [(input: String, paragraphBreaks: Bool, expected: String)] = [
    (
      "今天下午三点我们在会议室讨论发布计划",
      true,
      "今天下午三点我们在会议室讨论发布计划"
    ),
    (
      "支持三个环境：1开发，2测试，3生产。",
      true,
      "支持三个环境：\n1. 开发\n2. 测试\n3. 生产"
    ),
    (
      "当前先完成配置和本地测试 后续的话 再进行录音验证和发布检查 最后整理结果并确认功能稳定",
      true,
      "当前先完成配置和本地测试。\n\n后续的话，再进行录音验证和发布检查。\n\n最后整理结果并确认功能稳定。"
    ),
    (
      "当前先完成配置和本地测试 后续的话 再进行录音验证和发布检查",
      false,
      "当前先完成配置和本地测试。后续的话，再进行录音验证和发布检查。"
    ),
    (
      "请在 DEV/2.5.1 分支检查 src-tauri/src/lib.rs 然后连接 127.0.0.1 端口",
      true,
      "请在 DEV/2.5.1 分支检查 src-tauri/src/lib.rs，然后连接 127.0.0.1 端口"
    ),
    (
      "第一部分主要说明当前项目的背景、目标和限制，并确认所有内容都在本地处理。"
        + "第二部分会检查语音识别、自动标点和历史记录在完整流程中是否保持一致。"
        + "第三部分开始验证较长文本在不同工作应用中的段落结构、阅读节奏和内容保护。"
        + "第四部分继续确认技术名词、版本号和文件路径不会因为格式处理发生变化。"
        + "最后一部分整理测试结果，并在确认没有内容被改写之后完成本地发布。",
      true,
      "第一部分主要说明当前项目的背景、目标和限制，并确认所有内容都在本地处理。"
        + "第二部分会检查语音识别、自动标点和历史记录在完整流程中是否保持一致。\n\n"
        + "第三部分开始验证较长文本在不同工作应用中的段落结构、阅读节奏和内容保护。"
        + "第四部分继续确认技术名词、版本号和文件路径不会因为格式处理发生变化。\n\n"
        + "最后一部分整理测试结果，并在确认没有内容被改写之后完成本地发布。"
    ),
  ]

  for cycle in 0..<120 {
    let testCase = cases[cycle % cases.count]
    let actual = formattedTranscript(testCase.input, paragraphBreaks: testCase.paragraphBreaks)
    enduranceExpect(
      actual == testCase.expected,
      "cycle \(cycle): formattedTranscript mismatch\nexpected: \(testCase.expected)\nactual:   \(actual)"
    )
  }
}

private func runQwenRuntimeHelperEndurance() {
  for cycle in 0..<100 {
    let frames = 8_000 + (cycle % 10) * 1_600
    let wav = encodePCM16WAV(samples: [Float](repeating: 0.1, count: frames), sampleRate: 16_000)
    let duration = qwenWAVDurationSeconds(wav)
    let expectedDuration = Double(frames) / 16_000.0
    enduranceExpect(
      duration != nil && abs(duration! - expectedDuration) < 0.001,
      "cycle \(cycle): qwenWAVDurationSeconds expected \(expectedDuration), got \(String(describing: duration))"
    )
    let chunkCap = recommendedQwenMaxNewTokens(audioDuration: expectedDuration, isChunk: true)
    let fullCap = recommendedQwenMaxNewTokens(audioDuration: expectedDuration, isChunk: false)
    enduranceExpect((64...512).contains(chunkCap), "cycle \(cycle): chunk cap out of bounds: \(chunkCap)")
    enduranceExpect((80...512).contains(fullCap) && fullCap >= chunkCap, "cycle \(cycle): full cap invalid: \(fullCap)")

    // Verify non-zero startIndex ArraySlice trimming preserves slice coordinate space
    var buffer = [Float](repeating: 0, count: 24_000)
    for i in 12_000..<16_000 { buffer[i] = 0.25 }
    let subslice = buffer[8_000..<20_000]
    guard let trimmedRange = recognitionSampleContentRange(samples: subslice, sampleRate: 16_000) else {
      enduranceExpect(false, "cycle \(cycle): expected non-nil trimmed range on voiced subslice")
      return
    }
    enduranceExpect(
      trimmedRange.lowerBound >= subslice.startIndex && trimmedRange.upperBound <= subslice.endIndex,
      "cycle \(cycle): trimmed subslice range \(trimmedRange) out of \(subslice.startIndex)..<\(subslice.endIndex)"
    )
    enduranceExpect(
      recognitionAudioTrimmedWAVData(from: subslice, sampleRate: 16_000) != nil,
      "cycle \(cycle): trimmed WAV encoding from non-zero ArraySlice failed"
    )
  }
  enduranceExpect(qwenWAVDurationSeconds(Data()) == nil, "empty data must return nil WAV duration")
  enduranceExpect(qwenWAVDurationSeconds(Data(repeating: 0, count: 64)) == nil, "invalid header must return nil WAV duration")
  enduranceExpect(recommendedQwenMaxNewTokens(audioDuration: .nan) == 512, "NaN duration falls back to 512")
  enduranceExpect(recommendedQwenMaxNewTokens(audioDuration: 30.0) == 512, "medium duration clamps at 512")
  enduranceExpect(recommendedQwenMaxNewTokens(audioDuration: 60.0) == 768, "long >35s duration clamps at 768")
}
