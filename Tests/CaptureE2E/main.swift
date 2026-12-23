import AVFoundation
import CoreAudio
import Foundation

private enum CaptureE2EError: LocalizedError {
  case failed(String)
  var errorDescription: String? {
    switch self {
    case .failed(let message): message
    }
  }
}

private func loadMono16kWAV(at url: URL) throws -> [Float] {
  let file = try AVAudioFile(forReading: url)
  let frameCount = AVAudioFrameCount(file.length)
  guard frameCount > 0,
        let readBuf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frameCount) else {
    throw CaptureE2EError.failed("Unable to read audio fixture: \(url.lastPathComponent)")
  }
  try file.read(into: readBuf)
  var out: [Float] = []
  guard let resampler = MonoPCMResampler(inputSampleRate: file.processingFormat.sampleRate, targetSampleRate: 16_000) else {
    throw CaptureE2EError.failed("Unable to create resampler for \(url.lastPathComponent)")
  }
  resampler.process(readBuf, into: &out)
  resampler.flush(into: &out)
  return out
}

private func resampleMono(_ samples: [Float], from srcRate: Double, to dstRate: Double) -> [Float] {
  if srcRate == dstRate { return samples }
  let ratio = dstRate / srcRate
  let outCount = max(1, Int((Double(samples.count) * ratio).rounded()))
  var out = [Float](repeating: 0, count: outCount)
  for i in 0..<outCount {
    let srcPos = Double(i) / ratio
    let idx = Int(srcPos)
    let frac = Float(srcPos - Double(idx))
    let a = samples[min(idx, samples.count - 1)]
    let b = samples[min(idx + 1, samples.count - 1)]
    out[i] = a + (b - a) * frac
  }
  return out
}

private func makeDiscreteLayout(channels: UInt32) -> AVAudioChannelLayout {
  var layout = AudioChannelLayout(
    mChannelLayoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels,
    mChannelBitmap: [],
    mNumberChannelDescriptions: 0,
    mChannelDescriptions: AudioChannelDescription()
  )
  return AVAudioChannelLayout(layout: &layout)
}

/// Streams a mono 16 kHz audio track into a real `LiveAudioSession` as authentic macOS CoreAudio tap buffers
/// (e.g., 9ch 48 kHz VPIO `DiscreteInOrder | 9` with 4800-frame buffers > 4096 `inNumPackets`,
/// 2ch 44.1 kHz interleaved USB stereo, or 1ch 16 kHz HFP with fault-injected NaN samples).
private func streamThroughLiveSession(
  mono16k: [Float],
  captureMode: AudioCaptureMode,
  tapFormat: AVAudioFormat,
  chunkFrames: Int,
  activeChannelOnly: Int? = nil,
  injectNaNInFirstChunk: Bool = false
) throws -> LiveAudioSession.LiveStopSnapshot {
  let upsampled = resampleMono(mono16k, from: 16_000, to: tapFormat.sampleRate)
  let session = LiveAudioSession(captureMode: captureMode, createAudioEngine: false)
  try session.startSynthetic(
    inputSampleRate: tapFormat.sampleRate,
    inputChannelCount: Int(tapFormat.channelCount)
  )
  let channels = Int(tapFormat.channelCount)
  let interleaved = tapFormat.isInterleaved
  var offset = 0
  var chunkIndex = 0
  while offset < upsampled.count {
    let count = min(chunkFrames, upsampled.count - offset)
    guard let buf = AVAudioPCMBuffer(pcmFormat: tapFormat, frameCapacity: AVAudioFrameCount(count)) else {
      throw CaptureE2EError.failed("Failed to allocate tap buffer")
    }
    buf.frameLength = AVAudioFrameCount(count)
    guard let data = buf.floatChannelData else {
      throw CaptureE2EError.failed("Expected Float32 tap buffer")
    }
    if interleaved {
      let ptr = data[0]
      for i in 0..<count {
        let s = (injectNaNInFirstChunk && chunkIndex == 0 && i == 17) ? Float.nan : upsampled[offset + i]
        for c in 0..<channels {
          let val: Float = (activeChannelOnly == nil || activeChannelOnly == c) ? s : 0
          ptr[i * channels + c] = val
        }
      }
    } else {
      for c in 0..<channels {
        let ch = data[c]
        let active = activeChannelOnly == nil || activeChannelOnly == c
        for i in 0..<count {
          let s = (injectNaNInFirstChunk && chunkIndex == 0 && i == 17) ? Float.nan : upsampled[offset + i]
          ch[i] = active ? s : 0
        }
      }
    }
    session.ingestTapBuffer(buf)
    if chunkIndex % 2 == 0 {
      _ = session.pollLiveState()
    }
    offset += count
    chunkIndex += 1
  }
  return session.stopAndSnapshot(lastPreviewSampleEnd: 0)
}

private func runCaptureE2E() throws {
  let env = ProcessInfo.processInfo.environment
  guard let runtimePath = env["LINEA_QWEN_RUNTIME"],
        let modelPath = env["LINEA_MODEL_PATH"],
        let fixturesDirPath = env["LINEA_FIXTURES_DIR"],
        let architecture = QwenRuntimeConfiguration.Architecture(rawValue: env["LINEA_RUNTIME_ARCH"] ?? "")
  else {
    throw CaptureE2EError.failed("Set LINEA_QWEN_RUNTIME, LINEA_MODEL_PATH, LINEA_FIXTURES_DIR, and LINEA_RUNTIME_ARCH.")
  }

  let runtime = QwenRuntimeConfiguration(
    runtimeURL: URL(fileURLWithPath: runtimePath),
    modelURL: URL(fileURLWithPath: modelPath),
    architecture: architecture
  )
  let fixturesDir = URL(fileURLWithPath: fixturesDirPath, isDirectory: true)
  setQwenIdlePolicy(.alwaysWarm)
  defer { stopQwen() }

  let decimalSamples = try loadMono16kWAV(at: fixturesDir.appendingPathComponent("spoken-decimal.wav"))
  let branchSamples = try loadMono16kWAV(at: fixturesDir.appendingPathComponent("developer-branch.wav"))
  let referenceSamples = try loadMono16kWAV(at: fixturesDir.appendingPathComponent("reference-004.wav"))

  let vpio9Format = AVAudioFormat(
    commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false,
    channelLayout: makeDiscreteLayout(channels: 9)
  )
  let usbStereoFormat = AVAudioFormat(
    commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: true
  )!
  let hfp16kFormat = AVAudioFormat(
    commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false
  )!

  struct E2ECase {
    let name: String
    let mono16k: [Float]
    let mode: AudioCaptureMode
    let tapFormat: AVAudioFormat
    let chunkFrames: Int
    let activeChannelOnly: Int?
    let injectNaN: Bool
    let requiredTerms: [String]
    let forbiddenTerms: [String]
  }

  // Case 4: Two-speaker office mix (distant coworker at -18 dB before & after primary speaker at 0 dB) in 9ch VPIO!
  let quietGap = [Float](repeating: 0.0003, count: 16_000 * 1) // 1.0s room tone
  let distantScale: Float = 0.125 // ~ -18 dB
  let distantSpeech = branchSamples.map { $0 * distantScale }
  let twoSpeakerMix = distantSpeech + quietGap + decimalSamples + quietGap + distantSpeech

  let cases: [E2ECase] = [
    E2ECase(
      name: "vpio9_48k_4800f_nearFieldFocus",
      mono16k: decimalSamples,
      mode: .nearFieldFocus,
      tapFormat: vpio9Format,
      chunkFrames: 4_800,
      activeChannelOnly: nil,
      injectNaN: false,
      requiredTerms: ["3.14159263"],
      forbiddenTerms: []
    ),
    E2ECase(
      name: "usb2ch_44k1_interleaved_ch1Only_softGateOnly",
      mono16k: branchSamples,
      mode: .softGateOnly,
      tapFormat: usbStereoFormat,
      chunkFrames: 4_410,
      activeChannelOnly: 1,
      injectNaN: false,
      requiredTerms: ["dev/1.1"],
      forbiddenTerms: []
    ),
    E2ECase(
      name: "hfp1ch_16k_nanFaultInjected_standard",
      mono16k: referenceSamples,
      mode: .standard,
      tapFormat: hfp16kFormat,
      chunkFrames: 1_600,
      activeChannelOnly: nil,
      injectNaN: true,
      requiredTerms: ["Qwen3-ASR", "0.6B", "4-bit", "MLX"],
      forbiddenTerms: []
    ),
    E2ECase(
      name: "vpio9_twoSpeakerOffice_nearFieldFocusSuppressesDistant",
      mono16k: twoSpeakerMix,
      mode: .nearFieldFocus,
      tapFormat: vpio9Format,
      chunkFrames: 4_800,
      activeChannelOnly: nil,
      injectNaN: false,
      requiredTerms: ["3.14159263"],
      forbiddenTerms: ["dev/1.1", "分支"]
    ),
  ]

  let vocab = defaultDeveloperVocabulary + defaultTechLexicon
  var failures: [String] = []

  for testCase in cases {
    let snapshot = try streamThroughLiveSession(
      mono16k: testCase.mono16k,
      captureMode: testCase.mode,
      tapFormat: testCase.tapFormat,
      chunkFrames: testCase.chunkFrames,
      activeChannelOnly: testCase.activeChannelOnly,
      injectNaNInFirstChunk: testCase.injectNaN
    )
    let issues = snapshot.diagnostics.integrityIssues(maxSampleCountDriftRatio: 0.03)
    if !issues.isEmpty {
      failures.append("\(testCase.name): capture integrity failed: \(issues.joined(separator: "; "))")
      continue
    }
    let raw = try transcribePCMWithQwen(
      samples: snapshot.allSamples,
      sampleRate: 16_000,
      runtime: runtime,
      hotwords: defaultRecognitionHotwords,
      language: .chinesePrimary,
      nearFieldSoftGate: testCase.mode.usesNearFieldSoftGate
    )
    let normalized = applyWorkspaceVocabulary(to: raw, entries: vocab)
    let formatted = formattedTranscript(normalized, paragraphBreaks: true)
    print("CAPTURE_E2E [\(testCase.name)]: \(snapshot.diagnostics.summaryLine) => \(formatted)")

    let missing = testCase.requiredTerms.filter { !formatted.contains($0) }
    let leaked = testCase.forbiddenTerms.filter { formatted.contains($0) }
    if !missing.isEmpty {
      failures.append("\(testCase.name): missing required terms \(missing); got: \(formatted)")
    }
    if !leaked.isEmpty {
      failures.append("\(testCase.name): distant/forbidden terms leaked \(leaked); got: \(formatted)")
    }
  }

  if !failures.isEmpty {
    for failure in failures {
      fputs("CAPTURE_E2E_FAIL: \(failure)\n", stderr)
    }
    exit(1)
  }
  print("CAPTURE_E2E_PASS: All \(cases.count) end-to-end capture->ASR scenarios passed.")
}

do {
  try runCaptureE2E()
} catch {
  fputs("CAPTURE_E2E_FAIL: \(error.localizedDescription)\n", stderr)
  exit(1)
}
