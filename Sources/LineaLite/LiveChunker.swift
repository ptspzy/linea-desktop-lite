import Foundation

/// Conservative natural-pause chunker for live background pre-recognition during speech.
///
/// Tracks an adaptive ambient room noise floor (rolling 10th-percentile 20 ms RMS) so it
/// adapts cleanly across quiet home microphones and noisier office environments without
/// mistaking soft speech for silence. Natural pauses cut cleanly at the silence midpoint
/// with zero speech overlap so boundary syllables are neither clipped nor duplicated.
struct LivePauseChunker: Sendable {
  struct Configuration: Equatable, Sendable {
    var sampleRate: Int = 16_000
    var windowDuration: TimeInterval = 0.02
    var minSpeechBeforeCut: TimeInterval = 4.0
    var pauseDuration: TimeInterval = 0.48
    var maxContinuousChunk: TimeInterval = 16.0
    var forcedCutSearchWindow: TimeInterval = 4.0
    var forcedCutOverlap: TimeInterval = 0.40
    var minimumSpeechRMS: Double = 0.006
    var speechOverNoiseRatio: Double = 2.4
    var silenceOverNoiseRatio: Double = 1.55
    var maximumSilenceRMS: Double = 0.025
    var noiseHistoryWindows: Int = 200

    var windowSamples: Int { max(1, Int((Double(sampleRate) * windowDuration).rounded())) }
    var minSpeechSamples: Int { max(1, Int((Double(sampleRate) * minSpeechBeforeCut).rounded())) }
    var pauseWindows: Int { max(1, Int((pauseDuration / windowDuration).rounded())) }
    var maxContinuousSamples: Int { max(1, Int((Double(sampleRate) * maxContinuousChunk).rounded())) }
    var forcedSearchSamples: Int { max(1, Int((Double(sampleRate) * forcedCutSearchWindow).rounded())) }
    var forcedOverlapSamples: Int { max(0, Int((Double(sampleRate) * forcedCutOverlap).rounded())) }

    /// Dictation preset that avoids slicing audio on brief mid-sentence thinking pauses
    /// (preventing ASR models from injecting artificial periods at every breath/hesitation)
    /// while still pre-chunking long multi-sentence recordings on genuine >= 0.90s pauses.
    static var relaxedDictation: Configuration {
      var config = Configuration()
      config.minSpeechBeforeCut = 8.0
      config.pauseDuration = 0.90
      config.maxContinuousChunk = 18.0
      return config
    }
  }

  let configuration: Configuration
  private(set) var committedSampleCount: Int = 0
  private(set) var speechStartedInSegmentAt: Int? = nil
  private(set) var lastSpeechSampleInSegment: Int? = nil
  private var analyzedSampleCount: Int = 0
  private var consecutiveQuietWindows: Int = 0
  private var consecutiveActiveWindows: Int = 0
  private var pendingSpeechStart: Int? = nil
  private var pauseStartSample: Int? = nil
  private var quietRMSHistory: [Double] = []
  private var quietRMSWriteIndex: Int = 0
  private var quietWindowsObserved: Int = 0
  private var steadyAmbientCandidateCount: Int = 0
  private var steadyAmbientMin: Double = .greatestFiniteMagnitude
  private var steadyAmbientMax: Double = 0
  private var segmentPeakRMS: Double = 0
  private var processedWindowCount: Int = 0
  private(set) var ambientFloorRMS: Double = 0.0020

  init(configuration: Configuration = Configuration()) {
    self.configuration = configuration
    quietRMSHistory.reserveCapacity(max(1, configuration.noiseHistoryWindows))
  }

  private var currentSilenceThreshold: Double {
    max(0.0020, ambientFloorRMS * configuration.silenceOverNoiseRatio)
  }

  /// Inspects newly appended audio in `samples` and returns any finalized chunk ranges ready
  /// for background recognition. Pass `allowCutting: false` when draining final samples at stop
  /// so `lastSpeechSampleInSegment` is updated without discarding a late pause cut.
  mutating func consume(samples: [Float], allowCutting: Bool = true) -> [Range<Int>] {
    let windowSize = configuration.windowSamples
    let historyLimit = max(1, configuration.noiseHistoryWindows)
    let ambientCeiling = max(configuration.maximumSilenceRMS, 0.06)
    var emitted: [Range<Int>] = []

    while analyzedSampleCount + windowSize <= samples.count {
      let windowStart = analyzedSampleCount
      let windowEnd = windowStart + windowSize
      let rms = Self.windowRMS(samples: samples, range: windowStart..<windowEnd)
      analyzedSampleCount = windowEnd
      processedWindowCount += 1

      let prevSpeechThreshold = max(
        configuration.minimumSpeechRMS,
        ambientFloorRMS * configuration.speechOverNoiseRatio
      )

      // Never poison the ambient noise floor with active speech windows.
      if rms < ambientFloorRMS {
        ambientFloorRMS = max(0.0003, ambientFloorRMS * 0.65 + rms * 0.35)
      }
      if rms < prevSpeechThreshold {
        quietWindowsObserved += 1
        if quietRMSHistory.count < historyLimit {
          quietRMSHistory.append(rms)
        } else {
          quietRMSHistory[quietRMSWriteIndex] = rms
          quietRMSWriteIndex = (quietRMSWriteIndex + 1) % historyLimit
        }
        if quietWindowsObserved == 1 || quietWindowsObserved % 10 == 0 {
          let sorted = quietRMSHistory.sorted()
          let p20 = sorted[max(0, Int(Double(sorted.count) * 0.20))]
          ambientFloorRMS = min(ambientCeiling, max(0.0003, p20))
        }
        steadyAmbientCandidateCount = 0
        steadyAmbientMin = .greatestFiniteMagnitude
        steadyAmbientMax = 0
      } else if rms <= ambientCeiling {
        // Track flat steady-ambient runs (e.g. >0.025 fan/cafe noise) independently of speechStartedInSegmentAt
        // so sustained flat noise adapts the ambient floor and clears any false speech onset.
        let nextMin = min(steadyAmbientMin, rms)
        let nextMax = max(steadyAmbientMax, rms)
        if nextMax <= max(nextMin * 1.45, nextMin + 0.005) {
          steadyAmbientCandidateCount += 1
          steadyAmbientMin = nextMin
          steadyAmbientMax = nextMax
          if steadyAmbientCandidateCount >= 30 {
            let adapted = min(ambientCeiling, max(ambientFloorRMS, (steadyAmbientMin + steadyAmbientMax) * 0.5))
            ambientFloorRMS = adapted
            quietRMSHistory = [adapted]
            quietRMSWriteIndex = 0
            quietWindowsObserved = 1
            if segmentPeakRMS <= steadyAmbientMax * 1.45 {
              speechStartedInSegmentAt = nil
              lastSpeechSampleInSegment = nil
              consecutiveQuietWindows = 0
              pauseStartSample = nil
              segmentPeakRMS = 0
            }
            steadyAmbientCandidateCount = 0
            steadyAmbientMin = .greatestFiniteMagnitude
            steadyAmbientMax = 0
          }
        } else {
          steadyAmbientCandidateCount = 1
          steadyAmbientMin = rms
          steadyAmbientMax = rms
        }
      } else {
        steadyAmbientCandidateCount = 0
        steadyAmbientMin = .greatestFiniteMagnitude
        steadyAmbientMax = 0
      }

      let speechThreshold = max(
        configuration.minimumSpeechRMS,
        ambientFloorRMS * configuration.speechOverNoiseRatio
      )
      let silenceThreshold = currentSilenceThreshold

      if rms >= speechThreshold {
        if rms > segmentPeakRMS { segmentPeakRMS = rms }
        consecutiveActiveWindows += 1
        if pendingSpeechStart == nil { pendingSpeechStart = windowStart }
        // Require 2 consecutive active frames (40 ms) to ignore isolated keyboard clicks/pops.
        if speechStartedInSegmentAt == nil {
          if consecutiveActiveWindows >= 2 {
            speechStartedInSegmentAt = pendingSpeechStart ?? windowStart
            lastSpeechSampleInSegment = windowEnd
          }
        } else if consecutiveQuietWindows == 0 || consecutiveActiveWindows >= 2 {
          lastSpeechSampleInSegment = windowEnd
          consecutiveQuietWindows = 0
          pauseStartSample = nil
        }
      } else if rms <= silenceThreshold {
        consecutiveActiveWindows = 0
        pendingSpeechStart = nil
        if speechStartedInSegmentAt != nil {
          if pauseStartSample == nil {
            pauseStartSample = windowStart
          }
          consecutiveQuietWindows += 1
        }
      } else {
        // Ambiguous mid-energy frame (soft speech, fricatives, breaths): don't trigger pause,
        // and only extend speech after sustained speech has already started.
        consecutiveActiveWindows = 0
        pendingSpeechStart = nil
        if speechStartedInSegmentAt != nil && consecutiveQuietWindows == 0 {
          lastSpeechSampleInSegment = windowEnd
        }
      }

      guard allowCutting else { continue }
      if let speechStart = speechStartedInSegmentAt {
        let speechElapsed = windowEnd - speechStart
        // 1) Natural pause cut: enough speech elapsed + sustained ambient-floor pause.
        // Cut strictly at pauseMid (>= pauseDuration/2 silence on BOTH sides, zero word overlap).
        if consecutiveQuietWindows >= configuration.pauseWindows,
           let pauseStart = pauseStartSample,
           speechElapsed >= configuration.minSpeechSamples {
          let pauseMid = pauseStart + (windowEnd - pauseStart) / 2
          if pauseMid > committedSampleCount + configuration.minSpeechSamples / 2 {
            emitted.append(committedSampleCount..<pauseMid)
            committedSampleCount = pauseMid
            speechStartedInSegmentAt = nil
            lastSpeechSampleInSegment = nil
            consecutiveQuietWindows = 0
            pauseStartSample = nil
            segmentPeakRMS = 0
            continue
          }
        }

        // 2) Forced continuous-speech fallback: user spoke nonstop past maxContinuousChunk.
        let uncommittedSpan = windowEnd - committedSampleCount
        if uncommittedSpan >= configuration.maxContinuousSamples {
          let searchStart = max(committedSampleCount + configuration.forcedOverlapSamples + windowSize,
                                windowEnd - configuration.forcedSearchSamples)
          let cutPoint = Self.lowestEnergyBoundary(
            samples: samples,
            searchRange: searchStart..<windowEnd,
            sampleRate: configuration.sampleRate
          )
          let chunkEnd = min(samples.count, cutPoint)
          if chunkEnd > committedSampleCount + configuration.forcedOverlapSamples {
            emitted.append(committedSampleCount..<chunkEnd)
            committedSampleCount = max(committedSampleCount, chunkEnd - configuration.forcedOverlapSamples)
            speechStartedInSegmentAt = committedSampleCount
            lastSpeechSampleInSegment = max(committedSampleCount, windowEnd)
            consecutiveQuietWindows = 0
            pauseStartSample = nil
            segmentPeakRMS = 0
          }
        }
      }
    }

    return emitted
  }

  /// Returns the remaining unsubmitted tail range when recording stops.
  func finalTailRange(totalSamples: Int) -> Range<Int>? {
    guard committedSampleCount < totalSamples else { return nil }
    return committedSampleCount..<totalSamples
  }

  /// Conservative check for whether a trailing tail after a pause cut contains ANY potential
  /// speech. Only skips tails shorter than 180 ms or strictly at the ambient room-noise floor.
  func tailHasPotentialSpeech(samples: ArraySlice<Float>) -> Bool {
    let minFrames = max(configuration.windowSamples, Int(Double(configuration.sampleRate) * 0.18))
    guard samples.count >= minFrames else { return false }
    let quietFloor = currentSilenceThreshold
    let windowSize = configuration.windowSamples
    var index = samples.startIndex
    var activeWindows = 0
    while index + windowSize <= samples.endIndex {
      if Self.sliceRMS(samples: samples, range: index..<(index + windowSize)) > quietFloor {
        activeWindows += 1
        if activeWindows >= 2 { return true }
      }
      index += windowSize
    }
    return false
  }

  /// Strict zero-minimum-length check used to verify whether audio after the latest completed
  /// live draft preview stayed strictly at the room noise floor (safe for zero-wait cache reuse).
  func hasAudioAboveSilenceFloor(samples: ArraySlice<Float>) -> Bool {
    guard !samples.isEmpty else { return false }
    let quietFloor = min(currentSilenceThreshold, max(ambientFloorRMS * 1.45, 0.003))
    let windowSize = configuration.windowSamples
    var index = samples.startIndex
    while index < samples.endIndex {
      let end = min(index + windowSize, samples.endIndex)
      if Self.sliceRMS(samples: samples, range: index..<end) > quietFloor {
        return true
      }
      index = end
    }
    return false
  }

  private static func sliceRMS(samples: ArraySlice<Float>, range: Range<Int>) -> Double {
    let count = range.count
    guard count > 0 else { return 0 }
    var sum: Double = 0
    var sumSquares: Double = 0
    for i in range {
      let v = Double(samples[i])
      if v.isFinite {
        sum += v
        sumSquares += v * v
      }
    }
    let invN = 1.0 / Double(count)
    let mean = sum * invN
    // Remove per-window DC offset (USB mic bias) via Var(X) = E[X^2] - E[X]^2.
    return sqrt(max(0, sumSquares * invN - mean * mean))
  }

  private static func windowRMS(samples: [Float], range: Range<Int>) -> Double {
    sliceRMS(samples: samples[...], range: range)
  }

  private static func lowestEnergyBoundary(
    samples: [Float],
    searchRange: Range<Int>,
    sampleRate: Int
  ) -> Int {
    let valleyWindow = max(1, Int(Double(sampleRate) * 0.20))
    let stride = max(1, Int(Double(sampleRate) * 0.05))
    guard searchRange.count > valleyWindow else { return searchRange.upperBound }
    var bestBoundary = searchRange.upperBound
    var bestRMS = Double.greatestFiniteMagnitude
    var position = searchRange.lowerBound
    while position + valleyWindow <= searchRange.upperBound {
      let rms = windowRMS(samples: samples, range: position..<(position + valleyWindow))
      if rms < bestRMS {
        bestRMS = rms
        bestBoundary = position + valleyWindow / 2
      }
      position += stride
    }
    return bestBoundary
  }
}
