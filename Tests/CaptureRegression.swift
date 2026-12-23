import AVFoundation
import CoreAudio
import Foundation

@inline(never)
private func captureExpect(
  _ condition: @autoclosure () -> Bool,
  _ message: @autoclosure () -> String = "Capture expectation failed",
  file: StaticString = #filePath,
  line: UInt = #line
) {
  guard condition() else {
    fputs("FAIL: \(message()) (\(file):\(line))\n", stderr)
    exit(1)
  }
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

private func makeSyntheticBuffer(
  format: AVAudioFormat,
  frameCount: Int,
  startFrame: Int,
  amplitude: Float = 0.45,
  frequency: Double = 440.0,
  activeChannelOnly: Int? = nil,
  injectNonFiniteAt: [Int] = []
) -> AVAudioPCMBuffer {
  let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount))!
  buf.frameLength = AVAudioFrameCount(frameCount)
  let channels = Int(format.channelCount)
  let sampleRate = format.sampleRate
  let interleaved = format.isInterleaved
  let nonFiniteSet = Set(injectNonFiniteAt)

  func sampleValue(frameOffset: Int, channel: Int) -> Float {
    if let activeChannelOnly, channel != activeChannelOnly {
      return 0
    }
    if nonFiniteSet.contains(frameOffset) {
      return frameOffset % 2 == 0 ? .nan : .infinity
    }
    let t = Double(startFrame + frameOffset) / sampleRate
    return amplitude * Float(sin(2.0 * .pi * frequency * t))
  }

  switch format.commonFormat {
  case .pcmFormatFloat32:
    let data = buf.floatChannelData!
    if interleaved {
      let ptr = data[0]
      for i in 0..<frameCount {
        for c in 0..<channels {
          ptr[i * channels + c] = sampleValue(frameOffset: i, channel: c)
        }
      }
    } else {
      for c in 0..<channels {
        let ch = data[c]
        for i in 0..<frameCount {
          ch[i] = sampleValue(frameOffset: i, channel: c)
        }
      }
    }
  case .pcmFormatInt16:
    let data = buf.int16ChannelData!
    if interleaved {
      let ptr = data[0]
      for i in 0..<frameCount {
        for c in 0..<channels {
          let s = max(-1.0, min(0.9999, sampleValue(frameOffset: i, channel: c)))
          ptr[i * channels + c] = Int16(s * 32767.0)
        }
      }
    } else {
      for c in 0..<channels {
        let ch = data[c]
        for i in 0..<frameCount {
          let s = max(-1.0, min(0.9999, sampleValue(frameOffset: i, channel: c)))
          ch[i] = Int16(s * 32767.0)
        }
      }
    }
  case .pcmFormatInt32:
    let data = buf.int32ChannelData!
    if interleaved {
      let ptr = data[0]
      for i in 0..<frameCount {
        for c in 0..<channels {
          let s = max(-1.0, min(0.9999, Double(sampleValue(frameOffset: i, channel: c))))
          ptr[i * channels + c] = Int32(s * 2147483647.0)
        }
      }
    } else {
      for c in 0..<channels {
        let ch = data[c]
        for i in 0..<frameCount {
          let s = max(-1.0, min(0.9999, Double(sampleValue(frameOffset: i, channel: c))))
          ch[i] = Int32(s * 2147483647.0)
        }
      }
    }
  case .pcmFormatFloat64:
    let abl = UnsafeMutableAudioBufferListPointer(buf.mutableAudioBufferList)
    if interleaved {
      let ptr = abl[0].mData!.assumingMemoryBound(to: Double.self)
      for i in 0..<frameCount {
        for c in 0..<channels {
          ptr[i * channels + c] = Double(sampleValue(frameOffset: i, channel: c))
        }
      }
    } else {
      for c in 0..<channels {
        let ptr = abl[c].mData!.assumingMemoryBound(to: Double.self)
        for i in 0..<frameCount {
          ptr[i] = Double(sampleValue(frameOffset: i, channel: c))
        }
      }
    }
  default:
    fatalError("Unsupported test format")
  }
  return buf
}

private struct DeviceFormatProfile {
  let name: String
  let format: AVAudioFormat
  let chunkFrames: Int
  let chunks: Int
  let activeChannelOnly: Int?
  let minExpectedRMS: Double
}

func runCaptureRegressionTests() throws {
  // 1. CaptureDiagnostics integrity guard checks (exact regression coverage for silent-zero + 14.7% frame drop).
  let healthyDiag = CaptureDiagnostics(
    captureMode: .nearFieldFocus,
    voiceProcessingRequested: true,
    voiceProcessingActive: true,
    inputSampleRate: 48_000,
    inputChannelCount: 9,
    targetSampleRate: 16_000,
    tapCallbackCount: 5,
    inputFrameCount: 24_000,
    outputSampleCount: 8_000,
    nonZeroOutputSamples: 7_990,
    inputPeak: 0.45,
    inputSumSquares: 24_000.0 * 0.10,
    outputPeak: 0.45,
    outputSumSquares: 8_000.0 * 0.10,
    nonFiniteOutputSamples: 0,
    configurationChanged: false
  )
  captureExpect(healthyDiag.integrityIssues().isEmpty, "healthy diagnostics pass integrity gate")
  captureExpect(healthyDiag.summaryLine.contains("VPIO=on") && healthyDiag.summaryLine.contains("9ch"), "summaryLine formats telemetry")

  let silentZeroBugDiag = CaptureDiagnostics(
    captureMode: .nearFieldFocus,
    voiceProcessingRequested: true,
    voiceProcessingActive: true,
    inputSampleRate: 48_000,
    inputChannelCount: 9,
    targetSampleRate: 16_000,
    tapCallbackCount: 5,
    inputFrameCount: 24_000,
    outputSampleCount: 8_000,
    nonZeroOutputSamples: 0,
    inputPeak: 0.02,
    inputSumSquares: 24_000.0 * 0.0001,
    outputPeak: 0,
    outputSumSquares: 0,
    nonFiniteOutputSamples: 0,
    configurationChanged: false
  )
  captureExpect(
    silentZeroBugDiag.integrityIssues().contains(where: { $0.contains("Silent zero-output") }),
    "integrity gate must catch VPIO 9ch silent zero-output bug"
  )

  let collapsedAmpDiag = CaptureDiagnostics(
    captureMode: .nearFieldFocus,
    voiceProcessingRequested: true,
    voiceProcessingActive: true,
    inputSampleRate: 48_000,
    inputChannelCount: 9,
    targetSampleRate: 16_000,
    tapCallbackCount: 5,
    inputFrameCount: 24_000,
    outputSampleCount: 8_000,
    nonZeroOutputSamples: 8_000,
    inputPeak: 0.5,
    inputSumSquares: 24_000.0 * 0.10,
    outputPeak: 0.01,
    outputSumSquares: 8_000.0 * 0.00001,
    nonFiniteOutputSamples: 0,
    configurationChanged: false
  )
  captureExpect(
    collapsedAmpDiag.integrityIssues().contains(where: { $0.contains("amplitude collapse") }),
    "integrity gate must catch severe amplitude collapse"
  )

  let frameDropBugDiag = CaptureDiagnostics(
    captureMode: .standard,
    voiceProcessingRequested: false,
    voiceProcessingActive: false,
    inputSampleRate: 48_000,
    inputChannelCount: 1,
    targetSampleRate: 16_000,
    tapCallbackCount: 5,
    inputFrameCount: 24_000,
    outputSampleCount: 6_826,
    nonZeroOutputSamples: 6_826,
    inputPeak: 0.45,
    inputSumSquares: 24_000.0 * 0.10,
    outputPeak: 0.45,
    outputSumSquares: 6_826.0 * 0.10,
    nonFiniteOutputSamples: 0,
    configurationChanged: false
  )
  captureExpect(
    frameDropBugDiag.integrityIssues().contains(where: { $0.contains("frame count drift") }),
    "integrity gate must catch 14.7% frame-drop bug"
  )

  let emptyNonFiniteDiag = CaptureDiagnostics(
    captureMode: .standard,
    voiceProcessingRequested: false,
    voiceProcessingActive: false,
    inputSampleRate: 48_000,
    inputChannelCount: 1,
    targetSampleRate: 16_000,
    tapCallbackCount: 0,
    inputFrameCount: 0,
    outputSampleCount: 0,
    nonZeroOutputSamples: 0,
    inputPeak: 0,
    inputSumSquares: 0,
    outputPeak: 0,
    outputSumSquares: 0,
    nonFiniteOutputSamples: 3,
    configurationChanged: false
  )
  let emptyIssues = emptyNonFiniteDiag.integrityIssues()
  captureExpect(emptyIssues.count >= 3, "empty + non-finite diagnostics must report all issues: \(emptyIssues)")

  // 2. Real macOS CoreAudio Device Format Matrix through LiveAudioSession.ingestTapBuffer.
  let vpio9Format = AVAudioFormat(
    commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false,
    channelLayout: makeDiscreteLayout(channels: 9)
  )
  let usb4Interleaved = AVAudioFormat(
    commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: true,
    channelLayout: makeDiscreteLayout(channels: 4)
  )
  let profiles: [DeviceFormatProfile] = [
    DeviceFormatProfile(
      name: "VPIO 9ch 48kHz Float32 DiscreteInOrder (all ch, 4800f > 4096)",
      format: vpio9Format, chunkFrames: 4_800, chunks: 6, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "VPIO/Multi-ch 9ch 48kHz Float32 (mic on ch5, ch0 silent)",
      format: vpio9Format, chunkFrames: 4_800, chunks: 5, activeChannelOnly: 5, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Built-in Mic 1ch 48kHz Float32 non-interleaved (4800f)",
      format: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!,
      chunkFrames: 4_800, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Bluetooth HFP 1ch 16kHz Float32 (passthrough)",
      format: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!,
      chunkFrames: 1_600, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Bluetooth Wideband 1ch 24kHz Float32",
      format: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 24_000, channels: 1, interleaved: false)!,
      chunkFrames: 2_400, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Bluetooth Narrowband 1ch 8kHz Float32 (upsample)",
      format: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 8_000, channels: 1, interleaved: false)!,
      chunkFrames: 800, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.25
    ),
    DeviceFormatProfile(
      name: "Studio DAC 1ch 96kHz Float32 (6x downsample)",
      format: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 96_000, channels: 1, interleaved: false)!,
      chunkFrames: 9_600, chunks: 4, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "USB Stereo 2ch 44.1kHz Float32 interleaved (one-sided mic on ch1)",
      format: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: true)!,
      chunkFrames: 4_410, chunks: 5, activeChannelOnly: 1, minExpectedRMS: 0.13
    ),
    DeviceFormatProfile(
      name: "USB Stereo 2ch 44.1kHz Float32 non-interleaved",
      format: AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 44_100, channels: 2, interleaved: false)!,
      chunkFrames: 4_410, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "4ch USB Mixer 48kHz Float32 interleaved (mic on ch2, ch0 silent)",
      format: usb4Interleaved, chunkFrames: 4_800, chunks: 5, activeChannelOnly: 2, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Legacy 1ch 48kHz Int16 interleaved",
      format: AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: true)!,
      chunkFrames: 4_800, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Legacy 2ch 44.1kHz Int16 interleaved",
      format: AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44_100, channels: 2, interleaved: true)!,
      chunkFrames: 4_410, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Legacy 2ch 44.1kHz Int16 non-interleaved",
      format: AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44_100, channels: 2, interleaved: false)!,
      chunkFrames: 4_410, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Legacy 1ch 48kHz Int16 non-interleaved",
      format: AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 1, interleaved: false)!,
      chunkFrames: 4_800, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Pro Audio 1ch 48kHz Int32 interleaved",
      format: AVAudioFormat(commonFormat: .pcmFormatInt32, sampleRate: 48_000, channels: 1, interleaved: true)!,
      chunkFrames: 4_800, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Pro Audio 2ch 48kHz Int32 interleaved",
      format: AVAudioFormat(commonFormat: .pcmFormatInt32, sampleRate: 48_000, channels: 2, interleaved: true)!,
      chunkFrames: 4_800, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Pro Audio 2ch 48kHz Int32 non-interleaved",
      format: AVAudioFormat(commonFormat: .pcmFormatInt32, sampleRate: 48_000, channels: 2, interleaved: false)!,
      chunkFrames: 4_800, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Pro Audio 1ch 48kHz Int32 non-interleaved",
      format: AVAudioFormat(commonFormat: .pcmFormatInt32, sampleRate: 48_000, channels: 1, interleaved: false)!,
      chunkFrames: 4_800, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Virtual Float64 1ch 48kHz non-interleaved",
      format: AVAudioFormat(commonFormat: .pcmFormatFloat64, sampleRate: 48_000, channels: 1, interleaved: false)!,
      chunkFrames: 4_800, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Virtual Float64 1ch 48kHz interleaved",
      format: AVAudioFormat(commonFormat: .pcmFormatFloat64, sampleRate: 48_000, channels: 1, interleaved: true)!,
      chunkFrames: 4_800, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Virtual Float64 2ch 48kHz interleaved",
      format: AVAudioFormat(commonFormat: .pcmFormatFloat64, sampleRate: 48_000, channels: 2, interleaved: true)!,
      chunkFrames: 4_800, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
    DeviceFormatProfile(
      name: "Virtual Float64 2ch 48kHz non-interleaved",
      format: AVAudioFormat(commonFormat: .pcmFormatFloat64, sampleRate: 48_000, channels: 2, interleaved: false)!,
      chunkFrames: 4_800, chunks: 5, activeChannelOnly: nil, minExpectedRMS: 0.28
    ),
  ]

  for profile in profiles {
    let session = LiveAudioSession(captureMode: .nearFieldFocus, createAudioEngine: false)
    try session.startSynthetic(
      inputSampleRate: profile.format.sampleRate,
      inputChannelCount: Int(profile.format.channelCount)
    )
    var peakLevel = 0.0
    for c in 0..<profile.chunks {
      let buf = makeSyntheticBuffer(
        format: profile.format,
        frameCount: profile.chunkFrames,
        startFrame: c * profile.chunkFrames,
        activeChannelOnly: profile.activeChannelOnly
      )
      session.ingestTapBuffer(buf)
      peakLevel = max(peakLevel, session.audioLevel)
      if c == 1 {
        _ = session.pollLiveState()
      }
    }
    let liveDiag = session.diagnosticsSnapshot()
    captureExpect(liveDiag.tapCallbackCount == profile.chunks, "\(profile.name): tap count mismatch")
    captureExpect(peakLevel > 0.10, "\(profile.name): audioLevel too low (\(peakLevel))")
    let snap = session.stopAndSnapshot(lastPreviewSampleEnd: 0)
    let issues = snap.diagnostics.integrityIssues(maxSampleCountDriftRatio: 0.025)
    captureExpect(issues.isEmpty, "\(profile.name): \(issues.joined(separator: "; "))")
    captureExpect(
      snap.diagnostics.outputRMS >= profile.minExpectedRMS,
      "\(profile.name): outputRMS \(snap.diagnostics.outputRMS) < \(profile.minExpectedRMS)"
    )
    captureExpect(snap.tailHasSpeech, "\(profile.name): tailHasSpeech must be true")
    captureExpect(snap.recycledEngine == nil, "synthetic/VPIO session must never recycle engine")
    let wav = recognitionAudioTrimmedWAVData(from: snap.allSamples, sampleRate: 16_000, nearFieldSoftGate: true)
    captureExpect(wav != nil && wav!.count > 44, "\(profile.name): WAV export failed")
  }

  // 3. Hostile NaN/Inf injection must NEVER poison FIR filter state or leak non-finite samples.
  do {
    let session = LiveAudioSession(captureMode: .nearFieldFocus, createAudioEngine: false)
    try session.startSynthetic(inputSampleRate: 48_000, inputChannelCount: 9)
    let corruptBuf = makeSyntheticBuffer(
      format: vpio9Format,
      frameCount: 4_800,
      startFrame: 0,
      injectNonFiniteAt: [0, 17, 1_024, 4_799]
    )
    let cleanBuf = makeSyntheticBuffer(format: vpio9Format, frameCount: 4_800, startFrame: 4_800)
    session.ingestTapBuffer(corruptBuf)
    session.ingestTapBuffer(cleanBuf)
    let snap = session.stopAndSnapshot(lastPreviewSampleEnd: 0)
    captureExpect(snap.allSamples.allSatisfy(\.isFinite), "NaN/Inf samples must be sanitized before resampling")
    captureExpect(snap.diagnostics.integrityIssues(maxSampleCountDriftRatio: 0.03).isEmpty, "post-NaN audio stays healthy")
    captureExpect(snap.diagnostics.outputRMS >= 0.28, "FIR resampler not poisoned by NaN/Inf")
  }

  // 4. Lifecycle edge cases: invalid synthetic start, post-stop late tap rejection, copySampleRange, cancelAndStop.
  do {
    let badSession = LiveAudioSession(captureMode: .standard, createAudioEngine: false)
    var threwNoAudio = false
    do {
      try badSession.startSynthetic(inputSampleRate: 0, inputChannelCount: 1)
    } catch {
      threwNoAudio = (error as? DictationError)?.localizedDescription == "No audio was recorded."
    }
    captureExpect(threwNoAudio, "invalid sample rate throws DictationError.noAudio")
    captureExpect(DictationError.busy.localizedDescription == "Still working.", "DictationError.busy text")
    captureExpect(DictationError.cancelled.localizedDescription == "已取消", "DictationError.cancelled text")

    let cancelSession = LiveAudioSession(captureMode: .softGateOnly, createAudioEngine: false)
    try cancelSession.startSynthetic(inputSampleRate: 48_000, inputChannelCount: 1)
    let fmt1 = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 1, interleaved: false)!
    cancelSession.ingestTapBuffer(makeSyntheticBuffer(format: fmt1, frameCount: 4_800, startFrame: 0))
    captureExpect(cancelSession.sampleCount > 1_000, "sampleCount drains staging samples")
    captureExpect(cancelSession.copySampleRange(0..<512)?.count == 512, "valid copySampleRange succeeds")
    captureExpect(cancelSession.copySampleRange(0..<999_999) == nil, "out-of-bounds copySampleRange returns nil")
    _ = cancelSession.cancelAndStop()
    let countAfterCancel = cancelSession.sampleCount
    captureExpect(countAfterCancel == 0, "cancelAndStop clears buffered samples")
    // Late tap callback after cancelAndStop must be ignored cleanly.
    cancelSession.ingestTapBuffer(makeSyntheticBuffer(format: fmt1, frameCount: 4_800, startFrame: 4_800))
    captureExpect(cancelSession.sampleCount == 0, "late tap callback after stop must be ignored")
    let postCancelPoll = cancelSession.pollLiveState()
    captureExpect(postCancelPoll.totalSamples == 0 && postCancelPoll.emittedChunks.isEmpty, "post-stop poll is empty")
    captureExpect(cancelSession.copySampleRange(0..<10) == nil, "post-stop copySampleRange returns nil")
  }

  // 5. PreparedLiveEngine & RecycledEngineBox lifecycle tests (without activating mic hardware).
  do {
    let rawEngine = AVAudioEngine()
    let box = RecycledEngineBox(rawEngine)
    captureExpect(box.engine === rawEngine, "RecycledEngineBox preserves engine identity")
    final class CounterBox: @unchecked Sendable {
      private let lock = NSLock()
      private var value = 0
      func increment() { lock.withLock { value += 1 } }
      var current: Int { lock.withLock { value } }
    }
    let counter = CounterBox()
    let prepared = PreparedLiveEngine(engine: rawEngine, targetDeviceID: 42) {
      counter.increment()
    }
    captureExpect(prepared.isUsable && prepared.targetDeviceID == 42, "PreparedLiveEngine starts usable")
    prepared.invalidate()
    prepared.invalidate() // idempotent
    captureExpect(!prepared.isUsable, "PreparedLiveEngine becomes unusable after invalidate")
    captureExpect(counter.current == 1, "onInvalidated fires exactly once")
    captureExpect(prepared.takeEngine() == nil, "invalidated PreparedLiveEngine returns nil engine")
    prepared.discard()

    let freshEngine = AVAudioEngine()
    let prepared2 = PreparedLiveEngine(engine: freshEngine, targetDeviceID: nil)
    let taken = prepared2.takeEngine()
    captureExpect(taken === freshEngine, "valid PreparedLiveEngine hands out engine once")
    captureExpect(prepared2.takeEngine() == nil && !prepared2.isUsable, "second takeEngine returns nil")
  }

  // 6. Concurrent dual-lock stress + two-speaker near-field soft-gate integration through 9ch VPIO LiveAudioSession.
  do {
    let session = LiveAudioSession(captureMode: .nearFieldFocus, createAudioEngine: false)
    try session.startSynthetic(inputSampleRate: 48_000, inputChannelCount: 9)
    // Build 4.5s of 48kHz audio: 0..1.0s distant coworker (0.025), 1.5..3.0s primary near-field user (0.28), 3.5..4.5s distant coworker (0.025).
    let totalChunks = 45 // 45 x 100ms (4800 frames) = 4.5s
    let producerDone = DispatchSemaphore(value: 0)
    DispatchQueue.global(qos: .userInteractive).async {
      let threadVpio9Format = AVAudioFormat(
        commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false,
        channelLayout: makeDiscreteLayout(channels: 9)
      )
      for chunk in 0..<totalChunks {
        let buf = AVAudioPCMBuffer(pcmFormat: threadVpio9Format, frameCapacity: 4_800)!
        buf.frameLength = 4_800
        let sec = Double(chunk) * 0.1
        let amp: Float
        if sec < 1.0 || sec >= 3.5 {
          amp = 0.024 // distant speaker (~-21 dB below primary)
        } else if sec >= 1.5 && sec < 3.0 {
          amp = 0.28 // primary close speaker
        } else {
          amp = 0.0004 // quiet room floor
        }
        for c in 0..<9 {
          let ch = buf.floatChannelData![c]
          for i in 0..<4_800 {
            let t = Double(chunk * 4_800 + i) / 48_000.0
            ch[i] = amp * Float(sin(2.0 * .pi * 320.0 * t))
          }
        }
        session.ingestTapBuffer(buf)
      }
      producerDone.signal()
    }
    var pollLoops = 0
    while producerDone.wait(timeout: .now() + .milliseconds(1)) == .timedOut {
      _ = session.pollLiveState()
      _ = session.audioLevel
      _ = session.diagnosticsSnapshot()
      pollLoops += 1
    }
    _ = session.pollLiveState()
    let totalBeforeStop = session.sampleCount
    captureExpect(totalBeforeStop >= 70_000, "concurrent VPIO streaming captured full 4.5s (\(totalBeforeStop))")
    let snap = session.stopAndSnapshot(
      lastPreviewSampleEnd: max(0, totalBeforeStop - 4_000),
      inFlightPreviewSampleEnd: max(0, totalBeforeStop - 2_000)
    )
    let issues = snap.diagnostics.integrityIssues(maxSampleCountDriftRatio: 0.02)
    captureExpect(issues.isEmpty, "concurrent 9ch VPIO streaming integrity failed: \(issues)")
    let gated = applyNearFieldSoftGate(samples: snap.allSamples[...], sampleRate: 16_000)
    let leadDistantRMS = sqrt(gated[1_600..<12_800].reduce(0.0) { $0 + Double($1) * Double($1) } / 11_200.0)
    let primaryRMS = sqrt(gated[26_000..<44_000].reduce(0.0) { $0 + Double($1) * Double($1) } / 18_000.0)
    let trailDistantRMS = sqrt(gated[58_000..<68_000].reduce(0.0) { $0 + Double($1) * Double($1) } / 10_000.0)
    captureExpect(primaryRMS >= 0.16, "primary near-field speaker preserved after VPIO->softGate: \(primaryRMS)")
    captureExpect(leadDistantRMS <= 0.0025, "leading distant speaker suppressed after VPIO->softGate: \(leadDistantRMS)")
    captureExpect(trailDistantRMS <= 0.0025, "trailing distant speaker suppressed after VPIO->softGate: \(trailDistantRMS)")
    _ = pollLoops
  }
}
