import Foundation

/// Pure state machine coordinating real-time live transcript previews during recording.
///
/// Tracks locked-in background chunk transcripts (`confirmedParts`), the actively updating
/// draft for the uncommitted speech tail, single-flight scheduling with silence throttling,
/// and lossless zero-wait tail reuse on key release.
struct LiveTranscriptState: Sendable {
  struct DisplayText: Equatable, Sendable {
    let confirmed: String
    let draft: String

    var isEmpty: Bool { confirmed.isEmpty && draft.isEmpty }

    var combined: String {
      mergedTranscriptParts([confirmed, draft])
    }
  }

  let sampleRate: Int
  let minInitialPreviewSamples: Int
  let minDeltaPreviewSamples: Int
  let minCooldownSamples: Int
  let maxAdaptiveCooldownSamples: Int
  let adaptiveCooldownFactor: Double
  let trailingSettleSamples: Int
  let minCacheTrailingSilenceSamples: Int
  let pauseFastSettleSamples: Int

  private(set) var confirmedParts: [Int: String] = [:]
  private(set) var nextChunkIndex: Int = 0
  private(set) var pendingConfirmedCount: Int = 0
  private(set) var committedSampleCount: Int = 0
  private(set) var lastPreviewRequestedAtSample: Int = 0
  private(set) var lastPreviewCompletedAtSample: Int = 0
  private(set) var lastPreviewDurationSamples: Int = 0
  private(set) var isPreviewInFlight: Bool = false
  private(set) var previewGeneration: Int = 0

  private(set) var liveDraftText: String = ""
  private(set) var liveDraftCommittedMark: Int = 0
  private(set) var liveDraftSampleEnd: Int = 0
  private(set) var liveDraftHotwordsVersion: Int = 0

  init(
    sampleRate: Int = 16_000,
    minInitialPreviewDuration: TimeInterval = 0.50,
    minDeltaPreviewDuration: TimeInterval = 0.35,
    minCooldownDuration: TimeInterval = 0.20,
    trailingSettleDuration: TimeInterval = 0.22,
    minCacheTrailingSilenceDuration: TimeInterval = 0.10,
    pauseFastSettleDuration: TimeInterval = 0.14,
    maxAdaptiveCooldownDuration: TimeInterval = 1.20,
    adaptiveCooldownFactor: Double = 0.55
  ) {
    self.sampleRate = sampleRate
    self.minInitialPreviewSamples = max(1, Int((Double(sampleRate) * minInitialPreviewDuration).rounded()))
    self.minDeltaPreviewSamples = max(1, Int((Double(sampleRate) * minDeltaPreviewDuration).rounded()))
    self.minCooldownSamples = max(0, Int((Double(sampleRate) * minCooldownDuration).rounded()))
    self.maxAdaptiveCooldownSamples = max(self.minCooldownSamples, Int((Double(sampleRate) * maxAdaptiveCooldownDuration).rounded()))
    self.adaptiveCooldownFactor = max(0, adaptiveCooldownFactor)
    self.trailingSettleSamples = max(0, Int((Double(sampleRate) * trailingSettleDuration).rounded()))
    self.minCacheTrailingSilenceSamples = max(0, Int((Double(sampleRate) * minCacheTrailingSilenceDuration).rounded()))
    self.pauseFastSettleSamples = max(0, Int((Double(sampleRate) * pauseFastSettleDuration).rounded()))
  }

  /// Registers a finalized pause chunk dispatched to background recognition and invalidates
  /// any in-flight draft preview for the older uncommitted window.
  mutating func registerDispatchedChunk(newCommittedSampleCount: Int) -> Int {
    let index = nextChunkIndex
    nextChunkIndex += 1
    pendingConfirmedCount += 1
    committedSampleCount = max(committedSampleCount, newCommittedSampleCount)
    isPreviewInFlight = false
    previewGeneration += 1
    // Keep the previous draft visible until pending chunks return to prevent subtitle flicker,
    // while keeping its committed mark older than `committedSampleCount` so it cannot be reused
    // as a final tail cache hit.
    lastPreviewRequestedAtSample = committedSampleCount
    lastPreviewCompletedAtSample = committedSampleCount
    lastPreviewDurationSamples = 0
    return index
  }

  /// Records the completed transcript of a finalized background chunk.
  mutating func completeConfirmedChunk(index: Int, text: String?) {
    pendingConfirmedCount = max(0, pendingConfirmedCount - 1)
    if let text {
      let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if !cleaned.isEmpty {
        confirmedParts[index] = cleaned
      }
    }
    if pendingConfirmedCount == 0 && liveDraftCommittedMark < committedSampleCount {
      liveDraftText = ""
      liveDraftSampleEnd = committedSampleCount
    }
  }

  /// Decides whether a new single-flight live draft preview should be dispatched for the
  /// current uncommitted tail.
  mutating func beginPreviewIfReady(
    totalSamples: Int,
    speechStartSample: Int?,
    lastSpeechSample: Int?
  ) -> (range: Range<Int>, committedMark: Int, generation: Int)? {
    guard !isPreviewInFlight, pendingConfirmedCount == 0 else { return nil }
    guard let speechStartSample,
          let lastSpeechSample,
          speechStartSample >= committedSampleCount,
          totalSamples > committedSampleCount else {
      return nil
    }
    guard totalSamples - speechStartSample >= minInitialPreviewSamples else {
      return nil
    }
    if lastPreviewRequestedAtSample > committedSampleCount {
      let inNaturalPause = totalSamples - lastSpeechSample >= pauseFastSettleSamples
        && lastPreviewRequestedAtSample < lastSpeechSample + minCacheTrailingSilenceSamples
      let effectiveDelta = inNaturalPause
        ? min(minDeltaPreviewSamples, max(1, sampleRate / 5))
        : minDeltaPreviewSamples
      guard totalSamples - lastPreviewRequestedAtSample >= effectiveDelta else {
        return nil
      }
      let uncommittedSpan = totalSamples - committedSampleCount
      let adaptiveCooldown = min(
        maxAdaptiveCooldownSamples,
        Int((Double(lastPreviewDurationSamples) * adaptiveCooldownFactor).rounded())
      )
      // Back off live previews on long continuous utterances (>6s) to minimize GPU contention at release.
      let spanBackoff = uncommittedSpan > sampleRate * 6 ? min(maxAdaptiveCooldownSamples, sampleRate) : 0
      let baseCooldown = max(minCooldownSamples, max(adaptiveCooldown, spanBackoff))
      let effectiveCooldown = inNaturalPause
        ? min(baseCooldown, max(0, sampleRate * 3 / 20))
        : baseCooldown
      guard totalSamples - lastPreviewCompletedAtSample >= effectiveCooldown else {
        return nil
      }
      // Once a preview has already covered `lastSpeechSample + trailingSettleSamples`,
      // skip duplicate previews while the user pauses silently.
      guard lastPreviewRequestedAtSample < lastSpeechSample + trailingSettleSamples else {
        return nil
      }
    }
    isPreviewInFlight = true
    lastPreviewRequestedAtSample = totalSamples
    previewGeneration += 1
    return (committedSampleCount..<totalSamples, committedSampleCount, previewGeneration)
  }

  /// Applies a completed live draft preview if it still belongs to the active generation.
  @discardableResult
  mutating func completePreview(
    generation: Int,
    committedMark: Int,
    sampleEnd: Int,
    completedAtTotalSamples: Int,
    text: String?,
    hotwordsVersion: Int = 0
  ) -> Bool {
    guard generation == previewGeneration else { return false }
    isPreviewInFlight = false
    lastPreviewCompletedAtSample = max(sampleEnd, completedAtTotalSamples)
    lastPreviewDurationSamples = max(0, completedAtTotalSamples - sampleEnd)
    guard committedMark == committedSampleCount else { return false }
    if let text {
      let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if !cleaned.isEmpty {
        liveDraftText = cleaned
        liveDraftCommittedMark = committedMark
        liveDraftSampleEnd = sampleEnd
        liveDraftHotwordsVersion = hotwordsVersion
        return true
      }
    }
    return false
  }

  /// Marks an aborted/failed preview as no longer in flight so subsequent speech can retry.
  mutating func cancelInFlightPreview(generation: Int, currentTotalSamples: Int = 0) {
    if generation == previewGeneration {
      isPreviewInFlight = false
      lastPreviewCompletedAtSample = max(lastPreviewCompletedAtSample, currentTotalSamples)
      lastPreviewDurationSamples = 0
    }
  }

  /// Checks whether an in-flight live draft preview already captured trailing silence after
  /// the last speech frame and only room-floor silence followed until key release, making it
  /// lossless to await instead of cancelling and issuing a duplicate ASR pass behind it.
  func canReuseInFlightPreview(
    committedMark: Int,
    sampleEnd: Int,
    totalSamples: Int,
    lastSpeechSample: Int?,
    trailingAfterPreviewHasSpeech: Bool,
    previewHotwordsVersion: Int = 0,
    currentHotwordsVersion: Int = 0
  ) -> Bool {
    guard !trailingAfterPreviewHasSpeech,
          previewHotwordsVersion == currentHotwordsVersion,
          committedMark == committedSampleCount,
          sampleEnd > committedSampleCount,
          totalSamples >= sampleEnd,
          let lastSpeechSample,
          sampleEnd >= lastSpeechSample + minCacheTrailingSilenceSamples else {
      return false
    }
    return true
  }

  /// Returns a lossless cached final tail transcript when the latest completed live draft
  /// already captured trailing silence after the last speech frame and only room-floor silence
  /// followed until key release.
  func reusableFinalTail(
    totalSamples: Int,
    lastSpeechSample: Int?,
    trailingAfterPreviewHasSpeech: Bool,
    currentHotwordsVersion: Int = 0
  ) -> String? {
    guard !trailingAfterPreviewHasSpeech,
          !liveDraftText.isEmpty,
          liveDraftHotwordsVersion == currentHotwordsVersion,
          liveDraftCommittedMark == committedSampleCount,
          liveDraftSampleEnd > committedSampleCount,
          totalSamples >= liveDraftSampleEnd,
          let lastSpeechSample,
          liveDraftSampleEnd >= lastSpeechSample + minCacheTrailingSilenceSamples else {
      return nil
    }
    return liveDraftText
  }

  /// Builds the formatted confirmed + draft display pair for the live floating subtitle pill.
  func displayText(transform: (String) -> String = { $0 }) -> DisplayText {
    let orderedConfirmed = confirmedParts.keys.sorted().compactMap { confirmedParts[$0] }
    let confirmed = orderedConfirmed.isEmpty ? "" : transform(mergedTranscriptParts(orderedConfirmed))
    let showDraft = !liveDraftText.isEmpty && (liveDraftCommittedMark == committedSampleCount || pendingConfirmedCount > 0)
    let draft = showDraft ? transform(liveDraftText) : ""
    return DisplayText(confirmed: confirmed, draft: draft)
  }
}

/// Truncates a long live subtitle from the front so the newest spoken words stay visible
/// inside a compact 2–3 line floating caption without obscuring the user's workspace.
func compactLiveCaption(confirmed: String, draft: String, maxCharacters: Int = 96) -> (confirmed: String, draft: String) {
  let cleanConfirmed = confirmed.trimmingCharacters(in: .whitespacesAndNewlines)
  let cleanDraft = draft.trimmingCharacters(in: .whitespacesAndNewlines)
  guard maxCharacters > 8 else { return (cleanConfirmed, cleanDraft) }

  let separator = (!cleanConfirmed.isEmpty && !cleanDraft.isEmpty && needsSpaceBetweenCaptionParts(cleanConfirmed, cleanDraft)) ? " " : ""
  let totalCount = cleanConfirmed.count + separator.count + cleanDraft.count
  guard totalCount > maxCharacters else {
    return (cleanConfirmed, cleanDraft)
  }

  let budget = maxCharacters - 2 // reserve "… "
  if cleanDraft.count >= budget {
    return ("", "… " + String(cleanDraft.suffix(budget)))
  }
  let confirmedBudget = max(0, budget - cleanDraft.count - separator.count)
  guard confirmedBudget > 0 else {
    return ("", "… " + cleanDraft)
  }
  return ("… " + String(cleanConfirmed.suffix(confirmedBudget)), cleanDraft)
}

private func needsSpaceBetweenCaptionParts(_ left: String, _ right: String) -> Bool {
  guard let last = left.last, let first = right.first else { return false }
  if last.isWhitespace || first.isWhitespace { return false }
  let leftASCII = last.isASCII && (last.isLetter || last.isNumber || ".?!,:;".contains(last))
  let rightASCII = first.isASCII && (first.isLetter || first.isNumber)
  return leftASCII && rightASCII
}
