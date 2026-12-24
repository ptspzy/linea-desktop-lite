import AVFoundation

func silenceAwareSegmentRanges(
  samples: [Float],
  sampleRate: Double,
  targetDuration: TimeInterval = 40,
  maximumDuration: TimeInterval = 60,
  searchDuration: TimeInterval = 6,
  overlapDuration: TimeInterval = 0.4,
  minimumTailDuration: TimeInterval = 8,
  silenceThreshold: Float = 0.02
) -> [Range<Int>] {
  guard !samples.isEmpty, sampleRate > 0 else { return [] }
  let maximumFrames = max(1, Int(maximumDuration * sampleRate))
  let targetFrames = min(maximumFrames, max(1, Int(targetDuration * sampleRate)))
  let minimumTailFrames = max(1, Int(minimumTailDuration * sampleRate))
  guard samples.count > maximumFrames || samples.count > targetFrames + minimumTailFrames else {
    return [0..<samples.count]
  }
  let searchFrames = max(1, Int(searchDuration * sampleRate))
  let overlapFrames = min(targetFrames / 2, max(0, Int(overlapDuration * sampleRate)))
  let windowFrames = max(1, Int(0.2 * sampleRate))
  let strideFrames = max(1, Int(0.1 * sampleRate))
  var ranges: [Range<Int>] = []
  var start = 0

  while samples.count - start > maximumFrames
    || samples.count - start > targetFrames + minimumTailFrames {
    let latestBoundary = min(start + maximumFrames, samples.count - minimumTailFrames)
    let target = min(latestBoundary, start + targetFrames)
    let searchStart = max(start + 1, target - searchFrames)
    let searchEnd = min(latestBoundary, target + searchFrames)
    var bestBoundary = target
    var bestLevel = Float.greatestFiniteMagnitude
    var candidate = searchStart
    var levels: [Float] = []

    while candidate + windowFrames <= searchEnd {
      let level = samples[candidate..<(candidate + windowFrames)]
        .reduce(Float(0)) { $0 + abs($1) } / Float(windowFrames)
      levels.append(level)
      if level < bestLevel {
        bestLevel = level
        bestBoundary = candidate + windowFrames / 2
      }
      candidate += strideFrames
    }
    let medianLevel: Float = {
      guard !levels.isEmpty else { return 0 }
      let sorted = levels.sorted()
      return sorted[sorted.count / 2]
    }()
    // Preserve genuine quiet valleys even under elevated steady ambient noise (>0.02),
    // falling back to `target` only when the search window has no meaningful dip.
    if bestLevel > silenceThreshold && (medianLevel <= 0 || bestLevel > medianLevel * 0.55) {
      bestBoundary = target
    }
    bestBoundary = min(latestBoundary, max(start + overlapFrames + 1, bestBoundary))
    guard bestBoundary > start + overlapFrames else { break }
    ranges.append(start..<bestBoundary)
    start = bestBoundary - overlapFrames
  }
  ranges.append(start..<samples.count)
  return ranges
}

private let boundaryTokenExpression = try! NSRegularExpression(
  pattern: #"\p{Han}|[\p{L}\p{M}\p{N}&&[^\p{Han}]]+(?:[.'’/_+\-][\p{L}\p{M}\p{N}&&[^\p{Han}]]+)*|[^\s，。！？；：、,.!?;:]"#
)

private func boundaryTokens(_ text: String) -> [(text: String, range: Range<String.Index>)] {
  boundaryTokenExpression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
    guard let range = Range($0.range, in: text) else { return nil }
    return (String(text[range]).lowercased(), range)
  }
}

private func isHanCharacter(_ character: Character) -> Bool {
  character.unicodeScalars.allSatisfy {
    (0x3400...0x9FFF).contains($0.value) || (0xF900...0xFAFF).contains($0.value)
      || (0x20000...0x323AF).contains($0.value)
  }
}

private let incompleteChunkBoundarySuffixes: [String] = [
  "就是说", "我觉得", "我认为",
  "这个", "那个", "就是", "然后", "因为", "所以", "但是", "不过", "如果", "虽然",
  "而且", "或者", "其实", "另外", "其中", "的话", "我想", "我要", "我把", "需要", "应该", "可以",
  "把", "给", "在", "对", "从", "向", "跟", "和", "与", "为", "被", "让", "将", "的", "地", "得",
]

private func softenIncompleteChunkBoundary(in result: inout String) {
  guard result.last == "。" else { return }
  let withoutPeriod = result.dropLast()
  if incompleteChunkBoundarySuffixes.contains(where: { withoutPeriod.hasSuffix($0) }) {
    result.removeLast()
  }
}

func mergedTranscriptParts(_ parts: [String], maximumOverlap: Int = 80) -> String {
  var result = ""
  for rawPart in parts {
    let part = rawPart.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !part.isEmpty else { continue }
    let left = boundaryTokens(result)
    let right = boundaryTokens(part)
    var remainder = part[...]
    // Text alone cannot prove an acoustic overlap. Keep short and whole-utterance repetition.
    // ponytail: conservative boundary heuristic; word timestamps are the upgrade for ambiguous repeats.
    let limit = min(left.count - 1, right.count - 1)
    if limit >= 2, maximumOverlap > 0 {
      for count in stride(from: limit, through: 2, by: -1) {
        let suffix = left.suffix(count)
        let prefix = right.prefix(count)
        guard result[suffix.first!.range.lowerBound...].count <= maximumOverlap,
              part[..<prefix.last!.range.upperBound].count <= maximumOverlap,
              suffix.map(\.text) == prefix.map(\.text) else { continue }
        let tokens = prefix.map(\.text)
        let characters = tokens.joined()
        guard Set(tokens).count >= 2,
              (characters.allSatisfy(isHanCharacter) ? count >= 3 : count >= 2 && characters.count >= 8)
        else { continue }
        // Do not collapse repeated phrases such as "thank you thank you".
        let repeated = (1...count / 2).contains { unit in
          count.isMultiple(of: unit) && tokens.indices.allSatisfy { tokens[$0] == tokens[$0 % unit] }
        }
        let repeatedBefore = left.count >= count * 2 && left.dropLast(count).suffix(count).map(\.text) == tokens
        let repeatedAfter = right.count >= count * 2 && right.dropFirst(count).prefix(count).map(\.text) == tokens
        guard !repeated, !repeatedBefore, !repeatedAfter else { continue }
        remainder = part[right[count].range.lowerBound...]
        break
      }
    }
    if !remainder.isEmpty {
      softenIncompleteChunkBoundary(in: &result)
    }
    if let last = result.last, let first = remainder.first,
       !last.isWhitespace, !first.isWhitespace,
       first.isLetter || first.isNumber,
       !(isHanCharacter(last) && isHanCharacter(first)),
       last.isASCII && (last.isLetter || last.isNumber || ".?!,:;".contains(last)) {
      result += " "
    }
    result += remainder
  }
  return result
}

func recognitionAudioIsNearSilent(at audioURL: URL) throws -> Bool {
  try recognitionAudioContentRange(at: audioURL) == nil
}

func recognitionAudioContentRange(at audioURL: URL) throws -> Range<AVAudioFramePosition>? {
  try autoreleasepool {
    let input = try AVAudioFile(forReading: audioURL, commonFormat: .pcmFormatFloat32, interleaved: false)
    guard input.length > 0,
          let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 16_384) else {
      throw CocoaError(.fileReadCorruptFile)
    }
    let sampleRate = input.processingFormat.sampleRate
    let windowFrames = max(1, Int(sampleRate * 0.05))
    var windowSumSquares: Double = 0
    var windowCount = 0
    var windowRMS: [Double] = []
    var peak: Float = 0
    var first: AVAudioFramePosition?
    var last: AVAudioFramePosition = 0
    // Lightweight 1st-order ~85 Hz high-pass filter on the VAD analysis signal removes
    // DC bias, desk thumps, and HVAC rumble without altering the audio sent to ASR.
    let hpAlpha = Float(exp(-2.0 * Double.pi * 85.0 / max(sampleRate, 1_000.0)))
    var hpPrevIn: Float = 0
    var hpPrevOut: Float = 0
    var hpInitialized = false
    var vadPeak: Float = 0
    while input.framePosition < input.length {
      let offset = input.framePosition
      try input.read(into: buffer)
      guard buffer.frameLength > 0, let channels = buffer.floatChannelData else {
        throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "Could not inspect decoded audio for silence."])
      }
      let channelCount = Int(buffer.format.channelCount)
      for frame in 0..<Int(buffer.frameLength) {
        var framePeak: Float = 0
        var signedMax: Float = 0
        var hasContent = false
        for channel in 0..<channelCount {
          let sample = channels[channel][frame]
          if !sample.isFinite {
            hasContent = true
            framePeak = max(framePeak, 1)
            signedMax = 1
          } else {
            let magnitude = abs(sample)
            if magnitude > framePeak {
              framePeak = magnitude
              signedMax = sample
            }
            // Below one 16-bit PCM step; this is proof of near-silence, not a speech/noise gate.
            if magnitude > 0.00001 { hasContent = true }
          }
        }
        if !hpInitialized {
          hpPrevIn = signedMax
          hpInitialized = true
        }
        let filtered = hpAlpha * (hpPrevOut + signedMax - hpPrevIn)
        hpPrevIn = signedMax
        hpPrevOut = filtered
        let vadLevel = max(abs(filtered), framePeak * 0.25)
        if framePeak > peak { peak = framePeak }
        if vadLevel > vadPeak { vadPeak = vadLevel }
        windowSumSquares += Double(vadLevel * vadLevel)
        windowCount += 1
        if windowCount == windowFrames {
          windowRMS.append(sqrt(windowSumSquares / Double(windowCount)))
          windowSumSquares = 0
          windowCount = 0
        }
        if hasContent {
          if first == nil { first = offset + AVAudioFramePosition(frame) }
          last = offset + AVAudioFramePosition(frame)
        }
      }
    }
    if windowCount > 0 {
      windowRMS.append(sqrt(windowSumSquares / Double(windowCount)))
    }
    guard let first else { return nil }
    let context = AVAudioFramePosition(ceil(sampleRate * 0.25))
    let exactRange = max(0, first - context)..<min(input.length, last + 1 + context)

    // For normal-level microphone captures, also trim steady low-level ambient room hiss on the outer edges
    // while requiring >=2 consecutive active windows (100 ms) so isolated faint key clicks do not defeat trimming.
    let effectivePeak = max(vadPeak, peak * 0.25)
    guard effectivePeak >= 0.05, windowRMS.count >= 20 else { return exactRange }
    let sortedRMS = windowRMS.sorted()
    let noiseFloor = sortedRMS[max(0, Int(Double(sortedRMS.count) * 0.10))]
    let adaptiveFloor = min(max(noiseFloor * 2.5, 0.0015), Double(effectivePeak) * 0.06, 0.018)
    guard adaptiveFloor < Double(effectivePeak) * 0.15,
          let bounds = activeSpeechWindowBounds(windowRMS: windowRMS, threshold: adaptiveFloor) else {
      return exactRange
    }
    let adaptiveStart = max(exactRange.lowerBound, AVAudioFramePosition(bounds.first * windowFrames) - context)
    let adaptiveEnd = min(exactRange.upperBound, AVAudioFramePosition((bounds.last + 1) * windowFrames) + context)
    guard adaptiveStart < adaptiveEnd else { return exactRange }
    return adaptiveStart..<adaptiveEnd
  }
}

private func activeSpeechWindowBounds(windowRMS: [Double], threshold: Double) -> (first: Int, last: Int)? {
  // Prefer >=2 consecutive active windows (100 ms) to ignore faint isolated 50 ms clicks,
  // while still retaining crisp single-window syllables strongly above threshold (>= 2.2x).
  let strongThreshold = threshold * 2.2
  var firstActive: Int?
  var lastActive: Int?
  for i in windowRMS.indices {
    let val = windowRMS[i]
    guard val >= threshold else { continue }
    let hasNeighbor = (i > 0 && windowRMS[i - 1] >= threshold)
      || (i + 1 < windowRMS.count && windowRMS[i + 1] >= threshold)
    if hasNeighbor || val >= strongThreshold {
      if firstActive == nil { firstActive = i }
      lastActive = i
    }
  }
  if let first = firstActive, let last = lastActive {
    return (first, last)
  }
  guard let first = windowRMS.firstIndex(where: { $0 >= threshold }),
        let last = windowRMS.lastIndex(where: { $0 >= threshold }) else {
    return nil
  }
  return (first, last)
}

// Trim only verified near-silent edges. The retained span includes all interior pauses/quiet speech.
func recognitionSampleContentRange(
  samples: ArraySlice<Float>,
  sampleRate: Double
) -> Range<Int>? {
  guard !samples.isEmpty, sampleRate > 0 else { return nil }
  let base = samples.startIndex
  let sampleCount = samples.count
  let windowFrames = max(1, Int(sampleRate * 0.05))
  var windowSumSquares: Double = 0
  var windowCount = 0
  var windowRMS: [Double] = []
  windowRMS.reserveCapacity(sampleCount / windowFrames + 1)
  var peak: Float = 0
  var firstOffset: Int?
  var lastOffset = 0
  var offset = 0
  let hpAlpha = Float(exp(-2.0 * Double.pi * 85.0 / max(sampleRate, 1_000.0)))
  var hpPrevIn: Float = 0
  var hpPrevOut: Float = 0
  var hpInitialized = false
  var vadPeak: Float = 0
  for sample in samples {
    let magnitude: Float
    let signedVal: Float
    let hasContent: Bool
    if !sample.isFinite {
      magnitude = 1
      signedVal = 1
      hasContent = true
    } else {
      magnitude = abs(sample)
      signedVal = sample
      hasContent = magnitude > 0.00001
    }
    if !hpInitialized {
      hpPrevIn = signedVal
      hpInitialized = true
    }
    let filtered = hpAlpha * (hpPrevOut + signedVal - hpPrevIn)
    hpPrevIn = signedVal
    hpPrevOut = filtered
    let vadLevel = max(abs(filtered), magnitude * 0.25)
    if magnitude > peak { peak = magnitude }
    if vadLevel > vadPeak { vadPeak = vadLevel }
    windowSumSquares += Double(vadLevel * vadLevel)
    windowCount += 1
    if windowCount == windowFrames {
      windowRMS.append(sqrt(windowSumSquares / Double(windowCount)))
      windowSumSquares = 0
      windowCount = 0
    }
    if hasContent {
      if firstOffset == nil { firstOffset = offset }
      lastOffset = offset
    }
    offset += 1
  }
  if windowCount > 0 {
    windowRMS.append(sqrt(windowSumSquares / Double(windowCount)))
  }
  guard let firstOffset else { return nil }
  let context = Int(ceil(sampleRate * 0.25))
  let exactStart = max(0, firstOffset - context)
  let exactEnd = min(sampleCount, lastOffset + 1 + context)
  let exactRange = (base + exactStart)..<(base + exactEnd)

  let effectivePeak = max(vadPeak, peak * 0.25)
  guard effectivePeak >= 0.05, windowRMS.count >= 20 else { return exactRange }
  let sortedRMS = windowRMS.sorted()
  let noiseFloor = sortedRMS[max(0, Int(Double(sortedRMS.count) * 0.10))]
  let adaptiveFloor = min(max(noiseFloor * 2.5, 0.0015), Double(effectivePeak) * 0.06, 0.018)
  guard adaptiveFloor < Double(effectivePeak) * 0.15,
        let bounds = activeSpeechWindowBounds(windowRMS: windowRMS, threshold: adaptiveFloor) else {
    return exactRange
  }
  let adaptiveStart = max(exactStart, bounds.first * windowFrames - context)
  let adaptiveEnd = min(exactEnd, (bounds.last + 1) * windowFrames + context)
  guard adaptiveStart < adaptiveEnd else { return exactRange }
  return (base + adaptiveStart)..<(base + adaptiveEnd)
}

func recognitionSampleContentRange(
  samples: [Float],
  sampleRate: Double
) -> Range<Int>? {
  recognitionSampleContentRange(samples: samples[...], sampleRate: sampleRate)
}

func encodePCM16WAV(samples: ArraySlice<Float>, sampleRate: Int = 16_000) -> Data {
  let sampleCount = samples.count
  let dataSize = UInt32(sampleCount * 2)
  let riffSize = UInt32(36) &+ dataSize
  let byteRate = UInt32(sampleRate * 2)
  var data = Data(capacity: 44 + Int(dataSize))

  func appendLE16(_ value: UInt16) {
    var le = value.littleEndian
    withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
  }
  func appendLE32(_ value: UInt32) {
    var le = value.littleEndian
    withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
  }

  data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // RIFF
  appendLE32(riffSize)
  data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // WAVE
  data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // fmt 
  appendLE32(16)                                    // PCM header size
  appendLE16(1)                                     // PCM format
  appendLE16(1)                                     // mono
  appendLE32(UInt32(sampleRate))
  appendLE32(byteRate)
  appendLE16(2)                                     // block align
  appendLE16(16)                                    // bits per sample
  data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // data
  appendLE32(dataSize)

  data.count = 44 + sampleCount * 2
  data.withUnsafeMutableBytes { rawBuffer in
    let dst = rawBuffer.baseAddress!.advanced(by: 44).assumingMemoryBound(to: Int16.self)
    var index = 0
    for sample in samples {
      let clamped = sample.isFinite ? max(-1.0, min(1.0, sample)) : 0
      let scaled = clamped >= 1.0 ? Int16.max : Int16((clamped * 32767.0).rounded())
      dst[index] = scaled.littleEndian
      index += 1
    }
  }
  return data
}

func encodePCM16WAV(samples: [Float], sampleRate: Int = 16_000) -> Data {
  encodePCM16WAV(samples: samples[...], sampleRate: sampleRate)
}

func recognitionAudioTrimmedWAVData(
  from samples: ArraySlice<Float>,
  sampleRate: Double = 16_000,
  nearFieldSoftGate: Bool = false,
  referencePeakRMS: Double? = nil
) -> Data? {
  if nearFieldSoftGate {
    let gated = applyNearFieldSoftGate(
      samples: samples,
      sampleRate: sampleRate,
      referencePeakRMS: referencePeakRMS
    )
    guard let range = recognitionSampleContentRange(samples: gated[...], sampleRate: sampleRate) else {
      return nil
    }
    return encodePCM16WAV(samples: gated[range], sampleRate: Int(sampleRate.rounded()))
  }
  guard let range = recognitionSampleContentRange(samples: samples, sampleRate: sampleRate) else {
    return nil
  }
  return encodePCM16WAV(samples: samples[range], sampleRate: Int(sampleRate.rounded()))
}

func recognitionAudioTrimmedWAVData(
  from samples: [Float],
  sampleRate: Double = 16_000,
  nearFieldSoftGate: Bool = false,
  referencePeakRMS: Double? = nil
) -> Data? {
  recognitionAudioTrimmedWAVData(
    from: samples[...],
    sampleRate: sampleRate,
    nearFieldSoftGate: nearFieldSoftGate,
    referencePeakRMS: referencePeakRMS
  )
}

/// Attenuates distant background speakers during leading/middle/trailing gaps by estimating the
/// primary near-field speaker's 85th-percentile 20 ms speech RMS and applying a lookahead + hangover
/// soft gate (`-24 dB` floor). Leaves soft/quiet solo recordings untouched so whispered speech is never clipped.
func applyNearFieldSoftGate(
  samples: ArraySlice<Float>,
  sampleRate: Double = 16_000,
  referencePeakRMS: Double? = nil
) -> [Float] {
  let count = samples.count
  guard count > 0, sampleRate > 0 else { return Array(samples) }
  let windowFrames = max(1, Int((sampleRate * 0.02).rounded()))
  let windowCount = (count + windowFrames - 1) / windowFrames
  guard windowCount >= 6 else { return Array(samples) }

  let base = samples.startIndex
  var windowRMS = [Double](repeating: 0, count: windowCount)
  var speechCandidateRMS: [Double] = []
  speechCandidateRMS.reserveCapacity(windowCount)

  for w in 0..<windowCount {
    let start = base + w * windowFrames
    let end = min(samples.endIndex, start + windowFrames)
    let len = end - start
    guard len > 0 else { continue }
    var sum: Double = 0
    var sumSquares: Double = 0
    var i = start
    while i < end {
      let s = samples[i]
      if s.isFinite {
        let d = Double(s)
        sum += d
        sumSquares += d * d
      }
      i += 1
    }
    let inv = 1.0 / Double(len)
    let mean = sum * inv
    let variance = max(0, sumSquares * inv - mean * mean)
    let rms = sqrt(variance)
    windowRMS[w] = rms
    if rms >= 0.008 {
      speechCandidateRMS.append(rms)
    }
  }

  let localPeakRMS: Double
  if speechCandidateRMS.count >= 5 {
    let sorted = speechCandidateRMS.sorted()
    let p85Index = min(sorted.count - 1, Int(Double(sorted.count - 1) * 0.85))
    localPeakRMS = sorted[p85Index]
  } else {
    localPeakRMS = 0
  }
  let primaryPeakRMS = max(localPeakRMS, referencePeakRMS ?? 0)
  // Engage only when a clear near-field voice is present; never clip soft/quiet solo recordings.
  guard primaryPeakRMS >= 0.035 else { return Array(samples) }

  let openThreshold = max(0.010, primaryPeakRMS * 0.24)
  let closeThreshold = openThreshold * 0.65
  var active = [Bool](repeating: false, count: windowCount)
  var gateOpen = false
  var rawActiveSpeechCount = 0
  for w in 0..<windowCount {
    let rms = windowRMS[w]
    if gateOpen {
      if rms < closeThreshold { gateOpen = false }
    } else if rms >= openThreshold {
      gateOpen = true
    }
    if gateOpen {
      active[w] = true
      if rms >= 0.008 { rawActiveSpeechCount += 1 }
    }
  }

  // Safety invariant: if local speech exists but the gate would suppress >85% of it (and no external
  // stronger referencePeakRMS explains this as a purely distant-speaker chunk), leave audio untouched.
  if referencePeakRMS == nil,
     speechCandidateRMS.count >= 5,
     rawActiveSpeechCount * 100 < speechCandidateRMS.count * 15 {
    return Array(samples)
  }

  // Apply 80 ms lookahead (4 windows) and 200 ms hangover (10 windows) to protect consonant onsets & tails.
  var expanded = active
  let lookaheadWindows = 4
  let hangoverWindows = 10
  for w in 0..<windowCount where active[w] {
    let lo = max(0, w - lookaheadWindows)
    let hi = min(windowCount - 1, w + hangoverWindows)
    for k in lo...hi {
      expanded[k] = true
    }
  }

  // Fast path: if every window is already active, no attenuation is needed.
  if expanded.allSatisfy({ $0 }) {
    return Array(samples)
  }

  let floorGain: Float = 0.06 // ~ -24 dB suppression of distant voices during gaps
  var output = Array(samples)
  var currentGain: Float = expanded[0] ? 1.0 : floorGain
  for w in 0..<windowCount {
    let targetGain: Float = expanded[w] ? 1.0 : floorGain
    let start = w * windowFrames
    let end = min(count, start + windowFrames)
    let len = end - start
    guard len > 0 else { continue }
    if currentGain == targetGain {
      if targetGain < 1.0 {
        for i in start..<end { output[i] *= targetGain }
      }
    } else {
      let step = (targetGain - currentGain) / Float(len)
      for i in start..<end {
        currentGain += step
        output[i] *= currentGain
      }
      currentGain = targetGain
    }
  }
  return output
}

/// Extracts clean mono Float32 samples from any AVAudioPCMBuffer — including macOS
/// VoiceProcessingIO's 9-channel `DiscreteInOrder` aggregate buffers, where passing the
/// multi-channel buffer directly to `AVAudioConverter` produces silent all-zero output.
/// Also sanitizes non-finite (`NaN`/`Inf`) samples so a buggy driver cannot poison FIR resampling,
/// and rescues multi-channel USB interfaces whose mic is plugged into a non-zero input channel.
func extractMonoFloat32Samples(from buffer: AVAudioPCMBuffer, into destination: inout [Float]) -> Bool {
  destination.removeAll(keepingCapacity: true)
  let frameCount = Int(buffer.frameLength)
  guard frameCount > 0 else { return false }
  let channels = Int(buffer.format.channelCount)
  guard channels > 0 else { return false }
  let interleaved = buffer.format.isInterleaved

  @inline(__always)
  func sanitize(_ value: Float) -> Float {
    value.isFinite ? value : 0
  }

  switch buffer.format.commonFormat {
  case .pcmFormatFloat32:
    guard let channelData = buffer.floatChannelData else { return false }
    destination.reserveCapacity(frameCount)
    if interleaved {
      let ptr = channelData[0]
      if channels == 2 {
        for i in 0..<frameCount {
          let base = i * 2
          destination.append((sanitize(ptr[base]) + sanitize(ptr[base + 1])) * 0.5)
        }
      } else {
        var selectedChannel = 0
        if channels > 2 {
          var ch0Active = false
          for i in 0..<frameCount {
            let s = ptr[i * channels]
            if s.isFinite && abs(s) > 1e-7 {
              ch0Active = true
              break
            }
          }
          if !ch0Active {
            var bestPeak: Float = 0
            for c in 1..<channels {
              var peak: Float = 0
              for i in 0..<frameCount {
                let s = ptr[i * channels + c]
                if s.isFinite {
                  let a = abs(s)
                  if a > peak { peak = a }
                }
              }
              if peak > bestPeak {
                bestPeak = peak
                selectedChannel = c
              }
            }
          }
        }
        for i in 0..<frameCount {
          destination.append(sanitize(ptr[i * channels + selectedChannel]))
        }
      }
    } else if channels == 2 {
      let ch0 = channelData[0]
      let ch1 = channelData[1]
      for i in 0..<frameCount {
        destination.append((sanitize(ch0[i]) + sanitize(ch1[i])) * 0.5)
      }
    } else {
      var selectedChannel = 0
      if channels > 2 {
        let ch0 = channelData[0]
        var ch0Active = false
        for i in 0..<frameCount {
          let s = ch0[i]
          if s.isFinite && abs(s) > 1e-7 {
            ch0Active = true
            break
          }
        }
        if !ch0Active {
          var bestPeak: Float = 0
          for c in 1..<channels {
            let ch = channelData[c]
            var peak: Float = 0
            for i in 0..<frameCount {
              let s = ch[i]
              if s.isFinite {
                let a = abs(s)
                if a > peak { peak = a }
              }
            }
            if peak > bestPeak {
              bestPeak = peak
              selectedChannel = c
            }
          }
        }
      }
      let src = channelData[selectedChannel]
      for i in 0..<frameCount {
        destination.append(sanitize(src[i]))
      }
    }
    return true

  case .pcmFormatInt16:
    guard let channelData = buffer.int16ChannelData else { return false }
    destination.reserveCapacity(frameCount)
    let scale: Float = 1.0 / 32768.0
    if interleaved {
      let ptr = channelData[0]
      if channels == 2 {
        for i in 0..<frameCount {
          let base = i * 2
          destination.append((Float(ptr[base]) + Float(ptr[base + 1])) * 0.5 * scale)
        }
      } else {
        for i in 0..<frameCount {
          destination.append(Float(ptr[i * channels]) * scale)
        }
      }
    } else if channels == 2 {
      let ch0 = channelData[0]
      let ch1 = channelData[1]
      for i in 0..<frameCount {
        destination.append((Float(ch0[i]) + Float(ch1[i])) * 0.5 * scale)
      }
    } else {
      let ch0 = channelData[0]
      for i in 0..<frameCount {
        destination.append(Float(ch0[i]) * scale)
      }
    }
    return true

  case .pcmFormatInt32:
    guard let channelData = buffer.int32ChannelData else { return false }
    destination.reserveCapacity(frameCount)
    let scale: Float = 1.0 / 2147483648.0
    if interleaved {
      let ptr = channelData[0]
      if channels == 2 {
        for i in 0..<frameCount {
          let base = i * 2
          destination.append((Float(ptr[base]) + Float(ptr[base + 1])) * 0.5 * scale)
        }
      } else {
        for i in 0..<frameCount {
          destination.append(Float(ptr[i * channels]) * scale)
        }
      }
    } else if channels == 2 {
      let ch0 = channelData[0]
      let ch1 = channelData[1]
      for i in 0..<frameCount {
        destination.append((Float(ch0[i]) + Float(ch1[i])) * 0.5 * scale)
      }
    } else {
      let ch0 = channelData[0]
      for i in 0..<frameCount {
        destination.append(Float(ch0[i]) * scale)
      }
    }
    return true

  case .pcmFormatFloat64:
    let audioBufferList = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
    guard let firstBuffer = audioBufferList.first, let rawData = firstBuffer.mData else { return false }
    destination.reserveCapacity(frameCount)
    let ptr = rawData.assumingMemoryBound(to: Double.self)
    if interleaved {
      if channels == 2 {
        for i in 0..<frameCount {
          let base = i * 2
          destination.append((sanitize(Float(ptr[base])) + sanitize(Float(ptr[base + 1]))) * 0.5)
        }
      } else {
        for i in 0..<frameCount {
          destination.append(sanitize(Float(ptr[i * channels])))
        }
      }
    } else if channels == 2, audioBufferList.count >= 2, let rawData1 = audioBufferList[1].mData {
      let ptr1 = rawData1.assumingMemoryBound(to: Double.self)
      for i in 0..<frameCount {
        destination.append((sanitize(Float(ptr[i])) + sanitize(Float(ptr1[i]))) * 0.5)
      }
    } else {
      for i in 0..<frameCount {
        destination.append(sanitize(Float(ptr[i])))
      }
    }
    return true

  default:
    return false
  }
}

/// Lossless mono Float32 sample-rate converter for live audio taps.
/// Feeds slices bounded by `inNumPackets` so large hardware tap buffers (e.g. 4800 frames > 4096)
/// never drop trailing samples, and isolates resampling from opaque multi-channel VPIO layouts.
final class MonoPCMResampler: @unchecked Sendable {
  let inputSampleRate: Double
  let targetSampleRate: Double
  private let monoInputFormat: AVAudioFormat
  private let targetFormat: AVAudioFormat
  private let converter: AVAudioConverter?
  private var monoScratch: [Float] = []
  private var readOffset: Int = 0
  private var sliceBuffer: AVAudioPCMBuffer?
  private var outputBuffer: AVAudioPCMBuffer?
  private(set) var lastInputFrameCount: Int = 0
  private(set) var lastInputPeak: Float = 0
  private(set) var lastInputSumSquares: Double = 0

  init?(inputSampleRate: Double, targetSampleRate: Double = 16_000) {
    guard inputSampleRate > 0, targetSampleRate > 0 else { return nil }
    guard let monoIn = AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: inputSampleRate, channels: 1, interleaved: false
    ), let target = AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: targetSampleRate, channels: 1, interleaved: false
    ) else { return nil }
    self.inputSampleRate = inputSampleRate
    self.targetSampleRate = targetSampleRate
    self.monoInputFormat = monoIn
    self.targetFormat = target
    if inputSampleRate != targetSampleRate {
      guard let conv = AVAudioConverter(from: monoIn, to: target) else { return nil }
      conv.primeMethod = .none
      self.converter = conv
    } else {
      self.converter = nil
    }
    self.monoScratch.reserveCapacity(8_192)
  }

  /// Extracts mono audio from `buffer` and appends resampled 16 kHz Float32 samples into `output`.
  func process(_ buffer: AVAudioPCMBuffer, into output: inout [Float]) {
    output.removeAll(keepingCapacity: true)
    lastInputFrameCount = 0
    lastInputPeak = 0
    lastInputSumSquares = 0
    guard extractMonoFloat32Samples(from: buffer, into: &monoScratch), !monoScratch.isEmpty else {
      return
    }
    var peak: Float = 0
    var sumSq: Double = 0
    for s in monoScratch {
      let a = abs(s)
      if a > peak { peak = a }
      sumSq += Double(s) * Double(s)
    }
    lastInputFrameCount = monoScratch.count
    lastInputPeak = peak
    lastInputSumSquares = sumSq
    guard let converter else {
      output.append(contentsOf: monoScratch)
      return
    }
    let totalFrames = monoScratch.count
    let ratio = targetSampleRate / inputSampleRate
    let requiredOutCap = AVAudioFrameCount(ceil(Double(totalFrames) * ratio)) + 1_024
    if outputBuffer == nil || (outputBuffer?.frameCapacity ?? 0) < requiredOutCap {
      outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: requiredOutCap)
    }
    guard let outBuf = outputBuffer else { return }

    readOffset = 0
    while readOffset < totalFrames {
      outBuf.frameLength = 0
      var convertError: NSError?
      let status = converter.convert(to: outBuf, error: &convertError) { inNumPackets, outStatus in
        let remaining = totalFrames - self.readOffset
        guard remaining > 0 else {
          outStatus.pointee = .noDataNow
          return nil
        }
        let chunk = min(remaining, max(1, Int(inNumPackets)))
        let needed = AVAudioFrameCount(chunk)
        if self.sliceBuffer == nil || (self.sliceBuffer?.frameCapacity ?? 0) < needed {
          self.sliceBuffer = AVAudioPCMBuffer(pcmFormat: self.monoInputFormat, frameCapacity: max(needed, 4_096))
        }
        guard let slice = self.sliceBuffer, let dst = slice.floatChannelData?[0] else {
          outStatus.pointee = .noDataNow
          return nil
        }
        slice.frameLength = needed
        self.monoScratch.withUnsafeBufferPointer { src in
          dst.update(from: src.baseAddress!.advanced(by: self.readOffset), count: chunk)
        }
        self.readOffset += chunk
        outStatus.pointee = .haveData
        return slice
      }
      if convertError != nil { break }
      if outBuf.frameLength > 0, let channel = outBuf.floatChannelData?[0] {
        output.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(outBuf.frameLength)))
      }
      if status == .error || (status != .haveData && readOffset >= totalFrames) { break }
    }
  }

  /// Drains any remaining filter-tail samples from the resampler at end-of-stream.
  func flush(into output: inout [Float]) {
    guard let converter else { return }
    let outBuf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: 2_048)
    while let outBuf {
      outBuf.frameLength = 0
      var convertError: NSError?
      let status = converter.convert(to: outBuf, error: &convertError) { _, outStatus in
        outStatus.pointee = .endOfStream
        return nil
      }
      if convertError != nil { break }
      if outBuf.frameLength > 0, let channel = outBuf.floatChannelData?[0] {
        output.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(outBuf.frameLength)))
      }
      if status == .endOfStream || outBuf.frameLength == 0 { break }
    }
  }
}

func writeTemporaryPCM16WAV(samples: [Float], sampleRate: Int = 16_000) throws -> URL {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("linea-lite-recovery-\(UUID().uuidString).wav")
  let data = encodePCM16WAV(samples: samples, sampleRate: sampleRate)
  do {
    try data.write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    return url
  } catch {
    try? FileManager.default.removeItem(at: url)
    throw error
  }
}

func recognitionAudioForInference(at audioURL: URL) throws -> URL? {
  guard let range = try recognitionAudioContentRange(at: audioURL) else { return nil }
  return try autoreleasepool {
    let input = try AVAudioFile(forReading: audioURL, commonFormat: .pcmFormatFloat32, interleaved: false)
    guard range.count < input.length else { return audioURL }
    guard range.count <= UInt32.max else { throw CocoaError(.fileReadTooLarge) }
    input.framePosition = range.lowerBound
    let buffer = try readRecognitionAudioFrames(input, count: AVAudioFrameCount(range.count))
    return try writeRecognitionAudio(buffer, settings: input.fileFormat.settings)
  }
}

func readRecognitionAudioFrames(_ input: AVAudioFile, count: AVAudioFrameCount) throws -> AVAudioPCMBuffer {
  guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: count),
        buffer.stride == 1, let channels = buffer.floatChannelData else {
    throw CocoaError(.fileReadCorruptFile)
  }
  try input.read(into: buffer, frameCount: count)
  // AVAudioFile may return a successful short read before EOF (including a partial converter packet).
  while buffer.frameLength < count {
    let remaining = count - buffer.frameLength
    guard let tail = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: remaining),
          let tailChannels = tail.floatChannelData else { throw CocoaError(.fileReadCorruptFile) }
    try input.read(into: tail, frameCount: remaining)
    guard tail.frameLength > 0 else {
      throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: "Incomplete audio decode: \(buffer.frameLength) of \(count) frames."])
    }
    for channel in 0..<Int(buffer.format.channelCount) {
      channels[channel].advanced(by: Int(buffer.frameLength)).update(from: tailChannels[channel], count: Int(tail.frameLength))
    }
    buffer.frameLength += tail.frameLength
  }
  return buffer
}

func recognitionAudioSegments(at audioURL: URL) throws -> [URL] {
  try autoreleasepool {
    let input = try AVAudioFile(forReading: audioURL, commonFormat: .pcmFormatFloat32, interleaved: false)
    guard input.length > 0 else { throw CocoaError(.fileReadCorruptFile) }
    guard input.length <= Int64(UInt32.max) else { throw CocoaError(.fileReadTooLarge) }
    let buffer = try readRecognitionAudioFrames(input, count: AVAudioFrameCount(input.length))
    let frameCount = Int(buffer.frameLength)
    let channelCount = Int(buffer.format.channelCount)
    let channels = buffer.floatChannelData!
    // Mix max absolute amplitude across all channels for accurate multi-channel silence search.
    let samples: [Float]
    if channelCount == 1 {
      samples = Array(UnsafeBufferPointer(start: channels[0], count: frameCount))
    } else {
      var mono = [Float](repeating: 0, count: frameCount)
      for frame in 0..<frameCount {
        var peakVal: Float = 0
        for ch in 0..<channelCount {
          let v = abs(channels[ch][frame])
          if v > peakVal { peakVal = v }
        }
        mono[frame] = peakVal
      }
      samples = mono
    }
    let ranges = silenceAwareSegmentRanges(
      samples: samples,
      sampleRate: input.processingFormat.sampleRate
    )
    guard ranges.count > 1 else { return [audioURL] }

    // Slice directly from the already-decoded in-memory buffer instead of re-reading from disk.
    var urls: [URL] = []
    do {
      for range in ranges {
        guard let segment = AVAudioPCMBuffer(
          pcmFormat: input.processingFormat,
          frameCapacity: AVAudioFrameCount(range.count)
        ), let segChannels = segment.floatChannelData else {
          throw CocoaError(.fileReadCorruptFile)
        }
        segment.frameLength = AVAudioFrameCount(range.count)
        for ch in 0..<channelCount {
          segChannels[ch].update(from: channels[ch].advanced(by: range.lowerBound), count: range.count)
        }
        urls.append(try writeRecognitionAudio(segment, settings: input.fileFormat.settings))
      }
      return urls
    } catch {
      for url in urls { try? FileManager.default.removeItem(at: url) }
      throw error
    }
  }
}

private func writeRecognitionAudio(_ buffer: AVAudioPCMBuffer, settings: [String: Any]) throws -> URL {
  let url = FileManager.default.temporaryDirectory
    .appendingPathComponent("linea-lite-segment-\(UUID().uuidString).wav")
  do {
    // AVAudioFile.close() requires macOS 15; drain the writer to finalize PCM tails on macOS 13.
    try autoreleasepool {
      let output = try AVAudioFile(
        forWriting: url, settings: settings,
        commonFormat: buffer.format.commonFormat, interleaved: buffer.format.isInterleaved
      )
      try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
      try output.write(from: buffer)
    }
    return url
  } catch {
    try? FileManager.default.removeItem(at: url)
    throw error
  }
}
