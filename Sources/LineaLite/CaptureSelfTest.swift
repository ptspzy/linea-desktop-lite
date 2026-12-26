import AVFoundation
import CoreAudio
import Foundation

func runAppCaptureSelfTest(requireLiveHardware: Bool) -> Int32 {
  var failures: [String] = []

  // 1. Always verify synthetic 9-channel macOS VPIO DiscreteInOrder + >4096-frame tap lossless pipeline.
  do {
    var discrete9 = AudioChannelLayout(
      mChannelLayoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 9,
      mChannelBitmap: [],
      mNumberChannelDescriptions: 0,
      mChannelDescriptions: AudioChannelDescription()
    )
    let layout9 = AVAudioChannelLayout(layout: &discrete9)
    let vpioFormat = AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: layout9
    )
    let session = LiveAudioSession(captureMode: .nearFieldFocus, createAudioEngine: false)
    try session.startSynthetic(inputSampleRate: 48_000, inputChannelCount: 9)
    for chunk in 0..<5 {
      guard let buffer = AVAudioPCMBuffer(pcmFormat: vpioFormat, frameCapacity: 4_800) else {
        failures.append("synthetic_vpio: failed to allocate AVAudioPCMBuffer")
        break
      }
      buffer.frameLength = 4_800
      for c in 0..<9 {
        let ch = buffer.floatChannelData![c]
        for i in 0..<4_800 {
          let t = Double(chunk * 4_800 + i) / 48_000.0
          ch[i] = 0.45 * Float(sin(2.0 * .pi * 440.0 * t))
        }
      }
      session.ingestTapBuffer(buffer)
    }
    let snapshot = session.stopAndSnapshot(lastPreviewSampleEnd: 0)
    let issues = snapshot.diagnostics.integrityIssues(maxSampleCountDriftRatio: 0.02)
    print("SELF_TEST synthetic_vpio9: \(snapshot.diagnostics.summaryLine)")
    if !issues.isEmpty {
      failures.append("synthetic_vpio9: \(issues.joined(separator: "; "))")
    }
  } catch {
    failures.append("synthetic_vpio9: \(error.localizedDescription)")
  }

  // 2. Verify real macOS AVAudioEngine hardware capture across all 3 AudioCaptureModes (never shows UI or touches ~/Library).
  let authStatus = AVCaptureDevice.authorizationStatus(for: .audio)
  let devices = availableAudioInputDevices()
  if authStatus == .authorized && !devices.isEmpty {
    let defaultIsBluetooth = devices.first(where: \.isDefault)?.isBluetooth == true
    let builtInID = resolvedAudioInputDeviceID(selection: .builtInPreferred)
    for mode in AudioCaptureMode.allCases {
      do {
        let deviceID: AudioDeviceID? = (!mode.usesVoiceProcessing && defaultIsBluetooth) ? builtInID : nil
        let session = try LiveAudioSession.startWithFallback(
          preparedEngine: nil,
          deviceID: deviceID,
          captureMode: mode
        )
        let minDeadline = Date().addingTimeInterval(0.45)
        let maxDeadline = minDeadline.addingTimeInterval(0.75)
        while Date() < minDeadline || (session.sampleCount == 0 && Date() < maxDeadline) {
          Thread.sleep(forTimeInterval: 0.05)
        }
        let snapshot = session.stopAndSnapshot(lastPreviewSampleEnd: 0)
        print("SELF_TEST live_\(mode.rawValue): \(snapshot.diagnostics.summaryLine)")
        let issues = snapshot.diagnostics.integrityIssues(maxSampleCountDriftRatio: 0.12)
        if !issues.isEmpty {
          failures.append("live_\(mode.rawValue): \(issues.joined(separator: "; "))")
        }
        if let recycled = snapshot.recycledEngine {
          recycled.reset()
        }
      } catch {
        failures.append("live_\(mode.rawValue): \(error.localizedDescription)")
      }
    }
  } else {
    let reason = "auth=\(authStatus.rawValue), inputDevices=\(devices.count)"
    if requireLiveHardware {
      failures.append("live_hardware_unavailable: \(reason)")
    } else {
      print("SELF_TEST live_hardware: SKIPPED (\(reason))")
    }
  }

  if !failures.isEmpty {
    for failure in failures {
      fputs("SELF_TEST FAIL: \(failure)\n", stderr)
    }
    return 1
  }
  print("SELF_TEST PASS")
  return 0
}
