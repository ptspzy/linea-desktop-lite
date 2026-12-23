import AVFoundation
import Foundation

private func recognitionExpect(_ condition: @autoclosure () -> Bool, _ message: String) {
  guard condition() else {
    fputs("FAIL: recognition regression: \(message)\n", stderr)
    exit(1)
  }
}

func runRecognitionRegressionTests() {
  var stage = "boundary merge"
  do {
    let merges: [([String], String)] = [
      (["第一句最后内容", "最后内容第二句", "第二句完成"], "第一句最后内容第二句完成"),
      (["请检查最后内容。", "最后，内容，接着处理"], "请检查最后内容。接着处理"),
      (["Please check the build.", "Check the BUILD, then ship."], "Please check the build. then ship."),
      (["hello", "world"], "hello world"),
      (["Hello.", "World."], "Hello. World."),
      (["cat", "at home"], "cat at home"),
      (["We need to go", "go now"], "We need to go go now"),
      (["你好", "你好"], "你好你好"),
      (["这个真的", "真的很好"], "这个真的真的很好"),
      (["Thank you.", "Thank you."], "Thank you. Thank you."),
      (["I said thank you thank you", "thank you thank you again"], "I said thank you thank you thank you thank you again"),
      (["Use version 3.1", "version 31 next"], "Use version 3.1 version 31 next"),
      (["Use the foo-bar", "the foo bar again"], "Use the foo-bar the foo bar again"),
      (["", "  first  ", "", "second"], "first second"),
      (["更新完成。", "继续检查。"], "更新完成。继续检查。"),
      (["查看(", "foo"], "查看(foo"),
      (["https://", "example.com"], "https://example.com"),
    ]
    for (parts, expected) in merges {
      let actual = mergedTranscriptParts(parts)
      recognitionExpect(actual == expected, "merge \(parts): \(actual), expected \(expected)")
    }
    recognitionExpect(mergedTranscriptParts(["one", "two"], maximumOverlap: -1) == "one two", "negative overlap")
    recognitionExpect(mergedTranscriptParts([]).isEmpty, "empty parts")
    recognitionExpect(hasPathologicalRepetition(String(repeating: "broken phrase ", count: 8).trimmingCharacters(in: .whitespaces)), "trimmed pathological phrase")
    let processTranscript = try processOutput(
      executableURL: URL(fileURLWithPath: "/bin/sh"),
      arguments: ["-c", "printf 'Only transcript'; printf 'backend diagnostics' >&2"], timeout: 2
    )
    recognitionExpect(processTranscript == "Only transcript", "CLI fallback cannot insert stderr diagnostics into speech")
    do {
      _ = try processOutput(executableURL: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "printf 'backend failure' >&2; exit 7"], timeout: 2)
      recognitionExpect(false, "failed process must throw")
    } catch {
      recognitionExpect(error.localizedDescription.contains("backend failure"), "stderr remains available for failed processes")
    }

    let configuration = QwenRuntimeConfiguration(
      runtimeURL: URL(fileURLWithPath: "/tmp/runtime with spaces"),
      modelURL: URL(fileURLWithPath: "/tmp/model"), architecture: .x86_64
    )
    let command = configuration.command(arguments: ["--server"])
    recognitionExpect(command.executableURL.path == "/usr/bin/arch", "explicit runtime architecture launcher")
    recognitionExpect(command.arguments == ["-x86_64", "/tmp/runtime with spaces", "--server"], "architecture arguments remain separate")
    recognitionExpect(
      qwenAudioFormArgument(URL(fileURLWithPath: "/tmp/a,b;\"c.wav")) == "file=@\"/tmp/a,b;\\\"c.wav\"",
      "curl form quoting"
    )
    recognitionExpect(
      qwenHotwordList(["dev", "DEV", " dev ", "dev/1.1", "C++", "<|im_end|>", "bad\nword", "bad,word"])
        == "dev, dev/1.1, C++", "deduplicated hotwords reject control tokens and delimiters"
    )
    let manyWords = (0..<100).map { "term\($0)" }
    recognitionExpect(qwenHotwordList(manyWords).components(separatedBy: ", ").count == 64, "hotword count budget")
    recognitionExpect(qwenPromptContext(manyWords).components(separatedBy: ", ").count == qwenPromptHotwordLimit, "focused ASR context prompt budget")
    recognitionExpect(qwenHotwordList((0..<100).map { "词汇\($0)" + String(repeating: "词", count: 80) }).utf8.count <= 1024, "hotword UTF-8 budget")
    let words = ["dev/1.1", "@/tmp/private"]
    let cli = qwenCommandArguments(modelURL: configuration.modelURL, audioURL: configuration.runtimeURL, hotwords: words)
    recognitionExpect(Array(cli.suffix(2)) == ["--hotwords", "dev/1.1, @/tmp/private"], "CLI retry receives focused hotwords vocabulary")
    let http = qwenInferenceArguments(audioURL: configuration.runtimeURL, port: 12345, hotwords: words)
    recognitionExpect(Array(http.suffix(3)) == ["--form-string", "hotwords=dev/1.1, @/tmp/private", "http://127.0.0.1:12345/inference"], "HTTP vocabulary is literal hotwords form data")
    recognitionExpect(http.contains("language=zh"), "HTTP inference pins zh to prevent mixed zh-en translation")
    recognitionExpect(!qwenCommandArguments(modelURL: configuration.modelURL, audioURL: configuration.runtimeURL, hotwords: []).contains("--hotwords"), "empty vocabulary omits CLI hotwords option")
    recognitionExpect(
      stripEchoedHotwords(
        from: "注意标签的颜色需要按照当前卡片的规范实现。 Qwen3-ASR, 0.6B, 4-bit, MLX, dev, develop, release, hotfix, feature, bugfix.",
        hotwords: defaultRecognitionHotwords
      ) == "注意标签的颜色需要按照当前卡片的规范实现。",
      "strips verbatim hotword list echo at transcript tail"
    )
    recognitionExpect(
      stripEchoedHotwords(
        from: "当前模型使用 Qwen3-ASR 0.6B 4-bit MLX balanced。",
        hotwords: defaultRecognitionHotwords
      ) == "当前模型使用 Qwen3-ASR 0.6B 4-bit MLX balanced。",
      "preserves natural space-separated mention of hotwords"
    )
    recognitionExpect(
      stripEchoedHotwords(
        from: "注意标签的颜色需要按照当前卡片的规范实现。 The following words may appear in the audio: dev, develop, release, hotfix, feature, bugfix.",
        hotwords: defaultBranchHotwords
      ) == "注意标签的颜色需要按照当前卡片的规范实现。",
      "strips CrispASR hotword system instruction prefix and term list"
    )
    recognitionExpect(
      stripEchoedHotwords(
        from: "dev, develop, release, hotfix.",
        hotwords: defaultBranchHotwords
      ).isEmpty,
      "pure echoed hotword list reduces to empty for retry"
    )
    let largeVocab = (1...20).map { "Brand\($0)" }
    recognitionExpect(
      stripEchoedHotwords(
        from: "Brand1, Brand2, Brand3, Brand4, Brand5",
        hotwords: largeVocab
      ) == "Brand1, Brand2, Brand3, Brand4, Brand5",
      "speaking 4-5 terms from a large personal list is not falsely stripped"
    )
    recognitionExpect(
      stripEchoedHotwords(
        from: "说完正文。 Brand1, Brand2, Brand3, Brand4, Brand5, Brand6.",
        hotwords: largeVocab
      ) == "说完正文。",
      "6+ consecutive terms echoed from a large list are still stripped"
    )

    stage = "controlled voiced audio"
    let manager = FileManager.default
    let directory = manager.temporaryDirectory.appendingPathComponent("linea-recognition-tests-\(UUID().uuidString)")
    try manager.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? manager.removeItem(at: directory) }
    let audioURL = directory.appendingPathComponent("controlled.wav")
    let format = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1)!
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 840_000)!
    buffer.frameLength = buffer.frameCapacity
    for index in 0..<Int(buffer.frameLength) {
      buffer.floatChannelData![0][index] = Float(sin(Double(index) * 0.17)) * 0.3
    }
    try autoreleasepool {
      let file = try AVAudioFile(forWriting: audioURL, settings: format.settings)
      try file.write(from: buffer)
    }
    let original = try Data(contentsOf: audioURL)
    let voicedIsSilent = try recognitionAudioIsNearSilent(at: audioURL)
    recognitionExpect(!voicedIsSilent, "voiced audio is never classified as silence")
    var segments: [URL] = []
    var attempts: [Int] = []
    var events: [QwenRuntimeDiagnostic] = []
    stage = "voiced middle retry"
    let recovered = try transcribeRecognitionSegments(audioURL: audioURL, diagnostics: { events.append($0) }) { url, attempt in
      if attempt == 0 { segments.append(url) }
      attempts.append(attempt)
      if segments.count == 2 && attempt == 0 { return " \n " }
      return ["Opening marker.", "Middle marker.", "Ending marker."][segments.count - 1]
    }
    recognitionExpect(recovered == "Opening marker. Middle marker. Ending marker.", "complete transcript after empty middle retry")
    recognitionExpect(attempts == [0, 0, 1, 0], "one bounded recovery attempt")
    recognitionExpect(segments.count == 3 && segments.allSatisfy { !manager.fileExists(atPath: $0.path) }, "success cleans generated segments")
    recognitionExpect(events.contains { if case .retry(segment: 2, total: 3, reason: _) = $0 { return true }; return false }, "retry diagnostic")

    stage = "voiced failure cleanup"
    for failureMode in 0..<3 {
      segments.removeAll()
      attempts.removeAll()
      do {
        _ = try transcribeRecognitionSegments(audioURL: audioURL) { url, attempt in
          if attempt == 0 { segments.append(url) }
          attempts.append(attempt)
          guard segments.count == 2 else { return "Opening marker." }
          if failureMode == 0 { return "" }
          if failureMode == 1 { return String(repeating: "broken phrase ", count: 8) }
          throw CocoaError(.fileReadUnknown)
        }
        recognitionExpect(false, "incomplete recognition must not succeed")
      } catch {
        recognitionExpect(error.localizedDescription.contains("segment 2 of 3 after 2 attempts"), "actionable partial failure: \(error)")
      }
      recognitionExpect(attempts == [0, 0, 1], "failure cannot skip ahead or retry indefinitely")
      recognitionExpect(segments.allSatisfy { !manager.fileExists(atPath: $0.path) }, "failure cleans generated segments")
      let remaining = try Data(contentsOf: audioURL)
      recognitionExpect(remaining == original, "original audio remains byte-identical on failure")
    }

    stage = "long silent pause"
    // Long pauses must use the same production segmenter, including overlap at each boundary.
    for index in 0..<Int(buffer.frameLength) {
      buffer.floatChannelData![0][index] = index < 8_000 || index >= 800_000 ? 0.1 : 0
    }
    let pausesURL = directory.appendingPathComponent("long-pauses.wav")
    try autoreleasepool {
      let file = try AVAudioFile(forWriting: pausesURL, settings: format.settings)
      try file.write(from: buffer)
    }
    var spokenSegments = 0
    var skippedSegments = 0
    var inferenceDurations: [Double] = []
    let withPauses = try transcribeRecognitionSegments(audioURL: pausesURL, diagnostics: { event in
      if case .silentSegmentSkipped = event { skippedSegments += 1 }
    }) { url, attempt in
      recognitionExpect(attempt == 0, "silent segments require no retry")
      let file = try AVAudioFile(forReading: url)
      inferenceDurations.append(Double(file.length) / file.processingFormat.sampleRate)
      spokenSegments += 1
      return spokenSegments == 1 ? "Opening marker." : "Ending marker."
    }
    recognitionExpect(withPauses == "Opening marker. Ending marker.", "long pause retains both voiced ends")
    recognitionExpect(spokenSegments == 2 && skippedSegments >= 1, "only positively silent production segments are skipped")
    recognitionExpect(inferenceDurations == [1.25, 5.25], "long pause is removed only from inference edges with 250ms context")

    stage = "quiet stereo"
    let quietFormat = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 2)!
    let quietBuffer = AVAudioPCMBuffer(pcmFormat: quietFormat, frameCapacity: 8_000)!
    quietBuffer.frameLength = 8_000
    for channel in 0..<2 { quietBuffer.floatChannelData![channel].update(repeating: 0, count: 8_000) }
    quietBuffer.floatChannelData![1][7_999] = 0.0001
    let quietURL = directory.appendingPathComponent("quiet-stereo.wav")
    try autoreleasepool {
      let file = try AVAudioFile(forWriting: quietURL, settings: quietFormat.settings)
      try file.write(from: quietBuffer)
    }
    let quietIsSilent = try recognitionAudioIsNearSilent(at: quietURL)
    recognitionExpect(!quietIsSilent, "quiet speech in any channel is not skipped")
    var quietAttempts = 0
    do {
      _ = try transcribeRecognitionSegments(audioURL: quietURL) { _, _ in quietAttempts += 1; return "" }
      recognitionExpect(false, "quiet voiced-empty result must fail")
    } catch {
      recognitionExpect(quietAttempts == 2, "quiet voiced-empty gets bounded retry")
    }

    stage = "edge silence trimming"
    let edgeBuffer = AVAudioPCMBuffer(pcmFormat: quietFormat, frameCapacity: 80_000)!
    edgeBuffer.frameLength = edgeBuffer.frameCapacity
    for channel in 0..<2 { edgeBuffer.floatChannelData![channel].update(repeating: 0, count: 80_000) }
    edgeBuffer.floatChannelData![1][16_000] = 0.0001
    edgeBuffer.floatChannelData![0][63_999] = -0.0001
    // Interior audio, even below the silence threshold, must be retained without alteration.
    for frame in 24_000..<56_000 { edgeBuffer.floatChannelData![1][frame] = 0.000001 }
    let edgeURL = directory.appendingPathComponent("silent-edges.wav")
    try autoreleasepool {
      let file = try AVAudioFile(forWriting: edgeURL, settings: quietFormat.settings)
      try file.write(from: edgeBuffer)
    }
    let edgeOriginal = try Data(contentsOf: edgeURL)
    let contentRange = try recognitionAudioContentRange(at: edgeURL)
    recognitionExpect(contentRange == 14_000..<66_000, "all-channel quiet edges plus 250ms context")
    let trimmedURL = try recognitionAudioForInference(at: edgeURL)!
    let trimmedFile = try AVAudioFile(forReading: trimmedURL)
    let trimmed = try readRecognitionAudioFrames(trimmedFile, count: AVAudioFrameCount(trimmedFile.length))
    recognitionExpect(trimmed.frameLength == 52_000, "only outer silence is removed")
    for channel in 0..<2 {
      let retained = UnsafeBufferPointer(start: trimmed.floatChannelData![channel], count: 52_000)
      let expected = UnsafeBufferPointer(start: edgeBuffer.floatChannelData![channel] + 14_000, count: 52_000)
      recognitionExpect(retained.elementsEqual(expected), "retained audio is sample-identical, including quiet interior")
    }
    try manager.removeItem(at: trimmedURL)
    for shouldFail in [false, true] {
      var inferenceURLs: [URL] = []
      do {
        _ = try transcribeRecognitionSegments(audioURL: edgeURL) { url, _ in
          inferenceURLs.append(url)
          return shouldFail ? "" : "Retained quiet speech."
        }
        recognitionExpect(!shouldFail, "voiced trimmed audio cannot silently succeed empty")
      } catch {
        recognitionExpect(shouldFail && inferenceURLs.count == 2, "trimmed voiced-empty gets exactly two attempts")
      }
      recognitionExpect(inferenceURLs.allSatisfy { $0 != edgeURL && !manager.fileExists(atPath: $0.path) }, "trimmed inference copies are cleaned on success/failure")
      recognitionExpect((try? Data(contentsOf: edgeURL)) == edgeOriginal, "trimming never changes the caller's recording")
    }
    var cancelledURLs: [URL] = []
    var cancellationRetried = false
    do {
      _ = try transcribeRecognitionSegments(audioURL: edgeURL, diagnostics: { event in
        if case .retry = event { cancellationRetried = true }
      }) { url, _ in
        cancelledURLs.append(url)
        throw CancellationError()
      }
      recognitionExpect(false, "segment cancellation must propagate")
    } catch is CancellationError {
      recognitionExpect(cancelledURLs.count == 1 && !cancellationRetried, "cancellation is never retried")
      recognitionExpect(cancelledURLs.allSatisfy { !manager.fileExists(atPath: $0.path) }, "cancellation cleans trimmed copies")
      recognitionExpect((try? Data(contentsOf: edgeURL)) == edgeOriginal, "cancellation preserves original audio")
    }
    let untrimmedURL = try recognitionAudioForInference(at: audioURL)
    recognitionExpect(untrimmedURL == audioURL, "continuous audio is reused unchanged")

    stage = "ambient edge hiss trimming"
    let hissFormat = AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1)!
    let hissBuffer = AVAudioPCMBuffer(pcmFormat: hissFormat, frameCapacity: 40_000)!
    hissBuffer.frameLength = hissBuffer.frameCapacity
    for frame in 0..<40_000 {
      // 1.5s leading ambient hiss (~0.001) + 2s normal speech (~0.35) + 1.5s trailing hiss (~0.001)
      let inSpeech = frame >= 12_000 && frame < 28_000
      hissBuffer.floatChannelData![0][frame] = (inSpeech ? 0.35 : 0.001) * Float(sin(Double(frame) * 0.19))
    }
    let hissURL = directory.appendingPathComponent("ambient-hiss.wav")
    try autoreleasepool {
      let file = try AVAudioFile(forWriting: hissURL, settings: hissFormat.settings)
      try file.write(from: hissBuffer)
    }
    let hissRange = try recognitionAudioContentRange(at: hissURL)!
    recognitionExpect(hissRange.lowerBound >= 9_000 && hissRange.lowerBound <= 12_000, "leading ambient hiss trimmed with context: \(hissRange)")
    recognitionExpect(hissRange.upperBound >= 28_000 && hissRange.upperBound <= 31_000, "trailing ambient hiss trimmed with context: \(hissRange)")

    stage = "atomic import"
    let modelSource = directory.appendingPathComponent("source.gguf")
    let installed = directory.appendingPathComponent("model.gguf")
    let receipt = directory.appendingPathComponent("verified.sha256")
    let digest = "9372c470eeadd5ecd9c3c74c2b3cb633f8e2f2fad799250a0f70d652b6b825e4"
    let oldData = Data("older".utf8)
    try oldData.write(to: installed)
    try "old receipt".write(to: receipt, atomically: true, encoding: .utf8)
    try Data("wrong".utf8).write(to: modelSource)
    do {
      try installVerifiedModel(from: modelSource, to: installed, receiptURL: receipt, expectedSize: 5, expectedSHA256: digest)
      recognitionExpect(false, "invalid replacement must fail")
    } catch {
      recognitionExpect(error.localizedDescription.contains("verification"), "invalid replacement error")
    }
    let oldInstalled = try Data(contentsOf: installed)
    let oldReceipt = try String(contentsOf: receipt, encoding: .utf8)
    recognitionExpect(oldInstalled == oldData && oldReceipt == "old receipt", "failed verification preserves installed model and receipt")
    recognitionExpect(manager.fileExists(atPath: modelSource.path), "failed import preserves source")

    let blockedDestination = directory.appendingPathComponent("blocked")
    try manager.createDirectory(at: blockedDestination, withIntermediateDirectories: true)
    try oldData.write(to: blockedDestination.appendingPathComponent("keep"))
    try Data("model".utf8).write(to: modelSource)
    do {
      try installVerifiedModel(from: modelSource, to: blockedDestination, receiptURL: receipt, expectedSize: 5, expectedSHA256: digest)
      recognitionExpect(false, "rename over a directory must fail")
    } catch {
      recognitionExpect(manager.fileExists(atPath: blockedDestination.appendingPathComponent("keep").path), "rename failure preserves destination")
      recognitionExpect(manager.fileExists(atPath: modelSource.path), "rename failure preserves source")
    }
    var progress: [QwenModelImportProgress] = []
    try installVerifiedModel(from: modelSource, to: installed, receiptURL: receipt, expectedSize: 5, expectedSHA256: digest) { stage in
      progress.append(stage)
      if stage == .installing {
        recognitionExpect((try? Data(contentsOf: installed)) == oldData, "old model exists until atomic commit")
      }
    }
    recognitionExpect(progress == [.copying, .verifying, .installing, .complete], "ordered import progress")
    recognitionExpect((try? Data(contentsOf: installed)) == Data("model".utf8), "replacement committed")
    recognitionExpect(!manager.fileExists(atPath: modelSource.path), "successful import maintains source move semantics")
    try installVerifiedModel(from: installed, to: installed, receiptURL: receipt, expectedSize: 5, expectedSHA256: digest)
    recognitionExpect((try? Data(contentsOf: installed)) == Data("model".utf8), "same-path import retains installed model")
    let migratedReceipt = directory.appendingPathComponent("migrated.sha256")
    recognitionExpect(validModel(at: installed, receiptURL: migratedReceipt, expectedSize: 5, expectedSHA256: digest), "legacy model verifies without receipt")
    recognitionExpect((try? String(contentsOf: migratedReceipt, encoding: .utf8)) == digest, "verified legacy model caches its receipt")
    let files = try manager.contentsOfDirectory(atPath: directory.path)
    recognitionExpect(!files.contains { $0.hasSuffix(".staged") }, "import staging files are cleaned")

    stage = "dual-model catalog and switching"
    recognitionExpect(!qwenModelCatalog.isEmpty, "catalog defines verified models")
    recognitionExpect(Set(qwenModelCatalog.map(\.profile)) == Set(QwenModelProfile.allCases), "catalog covers both 0.6B and 1.7B")
    recognitionExpect(Set(qwenModelCatalog.map(\.sha256)).count == qwenModelCatalog.count, "catalog SHA-256 hashes are unique")
    for artifact in qwenModelCatalog {
      let validExt = artifact.filename.hasSuffix(".gguf") || artifact.filename.hasSuffix(".bin")
      recognitionExpect(artifact.size > 0 && artifact.sha256.count == 64 && validExt, "valid catalog metadata for \(artifact.filename)")
    }
    for profile in QwenModelProfile.allCases {
      recognitionExpect(!profile.displayName.isEmpty && !profile.shortLabel.isEmpty && !profile.roleTag.isEmpty && !profile.recommendedFilename.isEmpty && !profile.approximateSizeLabel.isEmpty && !profile.artifacts.isEmpty, "profile metadata complete for \(profile.rawValue)")
    }

    let modelsRoot = directory.appendingPathComponent("models", isDirectory: true)
    let smallNew = QwenModelArtifact(
      profile: .qwen0_6B,
      filename: "qwen3-asr-0.6b-q4_k.gguf",
      size: 9,
      sha256: "412c392f475c0cff875051aea278fbb28bd7e01825fd2709b20e9efa9d08e348",
      variantLabel: "Q4_K"
    )
    let smallOld = QwenModelArtifact(
      profile: .qwen0_6B,
      filename: "qwen3-asr-0.6b-q4_k.gguf",
      size: 9,
      sha256: "5d8f60d4346d2fd2fafcc5dc7d836496fe5e4231538310a25423658a06718c04",
      variantLabel: "Q4_K (legacy)"
    )
    let largeArtifact = QwenModelArtifact(
      profile: .qwen1_7B,
      filename: "qwen3-asr-1.7b-q4_k.gguf",
      size: 11,
      sha256: "d33310df1a135645dda68c5c447da82fa0fb4c4c57cbab837b4e1df6e704222f",
      variantLabel: "Q4_K"
    )
    let testCatalog = [smallNew, smallOld, largeArtifact]

    recognitionExpect(installedQwenModels(modelsRoot: modelsRoot, catalog: testCatalog).isEmpty, "empty models root has no installed models")
    recognitionExpect(currentQwenModelStatus(for: .qwen0_6B, modelsRoot: modelsRoot, catalog: testCatalog) == .missing, "missing 0.6B status")
    recognitionExpect(currentQwenModelStatus(for: .qwen1_7B, modelsRoot: modelsRoot, catalog: testCatalog) == .missing, "missing 1.7B status")
    recognitionExpect(resolvedQwenModelProfile(preferred: nil, modelsRoot: modelsRoot, catalog: testCatalog) == .qwen0_6B, "default profile without models is 0.6B")
    recognitionExpect(resolvedQwenModelProfile(preferred: .qwen1_7B, modelsRoot: modelsRoot, catalog: testCatalog) == .qwen1_7B, "preferred profile preserved when nothing installed")

    let wrongSizeSource = directory.appendingPathComponent("wrong-size.gguf")
    try Data("bad".utf8).write(to: wrongSizeSource)
    var wrongSizeProgressed = false
    do {
      _ = try installQwenModel(from: wrongSizeSource, modelsRoot: modelsRoot, catalog: testCatalog) { _ in
        wrongSizeProgressed = true
      }
      recognitionExpect(false, "wrong size model must fail fast")
    } catch {
      recognitionExpect(!wrongSizeProgressed, "unrecognized size fails before staging copy")
      recognitionExpect(manager.fileExists(atPath: wrongSizeSource.path), "failed fast check preserves source file")
    }

    let wrongHashSource = directory.appendingPathComponent("wrong-hash.gguf")
    try Data("123456789".utf8).write(to: wrongHashSource)
    do {
      _ = try installQwenModel(from: wrongHashSource, modelsRoot: modelsRoot, catalog: testCatalog)
      recognitionExpect(false, "wrong hash with matching size must fail")
    } catch {
      recognitionExpect(error.localizedDescription.contains("verification"), "hash mismatch error")
      recognitionExpect(manager.fileExists(atPath: wrongHashSource.path), "hash mismatch preserves source file")
    }

    let oldSmallSource = directory.appendingPathComponent("small-old.gguf")
    try Data("small-old".utf8).write(to: oldSmallSource)
    var importStages: [QwenModelImportProgress] = []
    let installedOldSmall = try installQwenModel(
      from: oldSmallSource, expectedProfile: .qwen0_6B, modelsRoot: modelsRoot, catalog: testCatalog
    ) { importStages.append($0) }
    recognitionExpect(importStages == [.copying, .verifying, .installing, .complete], "catalog import progress order")
    recognitionExpect(installedOldSmall.artifact == smallOld, "matches legacy 0.6B artifact")
    recognitionExpect(!manager.fileExists(atPath: oldSmallSource.path), "successful catalog import moves source")
    recognitionExpect(currentQwenModelStatus(for: .qwen0_6B, modelsRoot: modelsRoot, catalog: testCatalog) == .ready, "0.6B becomes ready")
    recognitionExpect(installedQwenModelURL(for: .qwen0_6B, modelsRoot: modelsRoot, catalog: testCatalog) == installedOldSmall.modelURL, "0.6B URL matches installed path")
    recognitionExpect(resolvedQwenModelProfile(preferred: .qwen1_7B, modelsRoot: modelsRoot, catalog: testCatalog) == .qwen0_6B, "falls back to installed 0.6B when 1.7B missing")

    let largeSource = directory.appendingPathComponent("large.gguf")
    try Data("large-model".utf8).write(to: largeSource)
    do {
      _ = try installQwenModel(from: largeSource, expectedProfile: .qwen0_6B, modelsRoot: modelsRoot, catalog: testCatalog)
      recognitionExpect(false, "mismatched expectedProfile must fail")
    } catch {
      recognitionExpect(error.localizedDescription.contains("1.7B") && error.localizedDescription.contains("0.6B"), "profile mismatch explains actual vs expected")
      recognitionExpect(manager.fileExists(atPath: largeSource.path), "profile mismatch preserves source")
    }

    let installedLarge = try installQwenModel(from: largeSource, modelsRoot: modelsRoot, catalog: testCatalog)
    recognitionExpect(installedLarge.artifact == largeArtifact, "auto-detects 1.7B artifact when expectedProfile is nil")
    recognitionExpect(installedQwenModels(modelsRoot: modelsRoot, catalog: testCatalog).map(\.profile) == [.qwen0_6B, .qwen1_7B], "both 0.6B and 1.7B coexist side by side")
    recognitionExpect(resolvedQwenModelProfile(preferred: .qwen0_6B, modelsRoot: modelsRoot, catalog: testCatalog) == .qwen0_6B, "honors 0.6B when both installed")
    recognitionExpect(resolvedQwenModelProfile(preferred: .qwen1_7B, modelsRoot: modelsRoot, catalog: testCatalog) == .qwen1_7B, "honors 1.7B when both installed")
    recognitionExpect(verifiedQwenArtifact(at: installedLarge.modelURL, modelsRoot: modelsRoot, catalog: testCatalog) == largeArtifact, "verifies installed 1.7B via cached receipt")
    let standaloneLarge = directory.appendingPathComponent("standalone-large.gguf")
    try Data("large-model".utf8).write(to: standaloneLarge)
    recognitionExpect(verifiedQwenArtifact(at: standaloneLarge, modelsRoot: modelsRoot, catalog: testCatalog) == largeArtifact, "verifies standalone 1.7B path by hash")

    // Upgrading 0.6B cleans old 0.6B sibling hash while keeping 1.7B completely untouched.
    let newSmallSource = directory.appendingPathComponent("small-new.gguf")
    try Data("small-new".utf8).write(to: newSmallSource)
    let installedNewSmall = try installQwenModel(from: newSmallSource, modelsRoot: modelsRoot, catalog: testCatalog)
    recognitionExpect(installedNewSmall.artifact == smallNew, "upgrades 0.6B to newer artifact")
    recognitionExpect(!manager.fileExists(atPath: installedOldSmall.modelURL.path), "same-profile upgrade cleans stale sibling hash")
    recognitionExpect(installedQwenModel(for: .qwen0_6B, modelsRoot: modelsRoot, catalog: testCatalog) == installedNewSmall, "active 0.6B points to upgraded artifact")
    recognitionExpect(installedQwenModel(for: .qwen1_7B, modelsRoot: modelsRoot, catalog: testCatalog) == installedLarge, "upgrading 0.6B preserves 1.7B")
    let rootItems = try manager.contentsOfDirectory(atPath: modelsRoot.path)
    recognitionExpect(!rootItems.contains { $0.hasSuffix(".staged") }, "models root staging files are cleaned")

    // Language & idle policy metadata plus unused model removal
    recognitionExpect(QwenRecognitionLanguage.chinesePrimary.rawValue == "zh" && QwenRecognitionLanguage.autoDetect.rawValue == "auto", "language modes")
    recognitionExpect(qwenInferenceArguments(audioURL: configuration.runtimeURL, port: 12345, hotwords: [], language: .autoDetect).contains("language=auto"), "HTTP respects auto language override")
    recognitionExpect(QwenIdlePolicy.minutes5.timeout == 300 && QwenIdlePolicy.minutes30.timeout == 1_800 && QwenIdlePolicy.alwaysWarm.timeout == nil, "idle policy timeouts")
    let removed17 = try removeInstalledQwenModel(for: .qwen1_7B, modelsRoot: modelsRoot)
    recognitionExpect(removed17, "removing installed unused model succeeds")
    recognitionExpect(installedQwenModel(for: .qwen1_7B, modelsRoot: modelsRoot, catalog: testCatalog) == nil, "removed model is no longer installed")
    recognitionExpect(installedQwenModel(for: .qwen0_6B, modelsRoot: modelsRoot, catalog: testCatalog) == installedNewSmall, "removing 1.7B preserves 0.6B")
    let removedAgain = try removeInstalledQwenModel(for: .qwen1_7B, modelsRoot: modelsRoot)
    recognitionExpect(!removedAgain, "removing already-absent model returns false")

    stage = "in-memory WAV, multipart HTTP, and live pause chunker"
    let silentSamples = [Float](repeating: 0, count: 16_000)
    recognitionExpect(recognitionSampleContentRange(samples: silentSamples, sampleRate: 16_000) == nil, "silent samples return nil")
    recognitionExpect(recognitionAudioTrimmedWAVData(from: silentSamples, sampleRate: 16_000) == nil, "silent samples produce nil WAV data")

    var toneSamples = [Float](repeating: 0.0008, count: 64_000) // 4s at 16kHz
    for i in 16_000..<48_000 { toneSamples[i] = 0.35 * Float(sin(Double(i) * 0.11)) }
    let sampleRange = recognitionSampleContentRange(samples: toneSamples, sampleRate: 16_000)!
    recognitionExpect(sampleRange.lowerBound >= 11_000 && sampleRange.lowerBound <= 16_000, "in-memory leading ambient hiss trimmed")
    recognitionExpect(sampleRange.upperBound >= 48_000 && sampleRange.upperBound <= 53_000, "in-memory trailing ambient hiss trimmed")
    let wavData = encodePCM16WAV(samples: [0.0, 0.5, -1.0, 1.5, Float.nan], sampleRate: 16_000)
    recognitionExpect(wavData.count == 44 + 10, "WAV header + 5 int16 samples")
    recognitionExpect(String(decoding: wavData.prefix(4), as: UTF8.self) == "RIFF", "RIFF magic")
    recognitionExpect(String(decoding: wavData[8..<12], as: UTF8.self) == "WAVE", "WAVE magic")
    let trimmedData = recognitionAudioTrimmedWAVData(from: toneSamples, sampleRate: 16_000)!
    recognitionExpect(trimmedData.count == 44 + sampleRange.count * 2, "trimmed in-memory WAV matches content range")
    let tempWAVURL = try writeTemporaryPCM16WAV(samples: [0.1, -0.1, 0.2], sampleRate: 16_000)
    defer { try? manager.removeItem(at: tempWAVURL) }
    recognitionExpect((try? Data(contentsOf: tempWAVURL))?.count == 44 + 6, "recovery WAV written atomically")

    let mpBody = buildQwenMultipartBody(
      wavData: wavData, filename: "clip\"1.wav", hotwords: ["Qwen3-ASR", "dev/1.1"],
      language: .chinesePrimary, maxNewTokens: 2, boundary: "TestBoundary"
    )
    let mpText = String(decoding: mpBody, as: UTF8.self)
    recognitionExpect(mpText.contains("filename=\"clip_1.wav\""), "multipart filename sanitized")
    recognitionExpect(mpText.contains("name=\"language\"\r\n\r\nzh\r\n"), "multipart language field")
    recognitionExpect(mpText.contains("name=\"hotwords\"\r\n\r\nQwen3-ASR, dev/1.1\r\n"), "multipart hotwords field")
    recognitionExpect(mpText.contains("name=\"max_new_tokens\"\r\n\r\n2\r\n"), "multipart max_new_tokens field")
    recognitionExpect((try? finalizeQwenChunkedTranscript(parts: ["第一句最后内容", "最后内容第二句"])) == "第一句最后内容第二句", "chunked transcript finalize merges overlaps")

    var silentChunker = LivePauseChunker()
    recognitionExpect(silentChunker.consume(samples: [Float](repeating: 0.0005, count: 80_000)).isEmpty, "pure silence emits no chunks")
    recognitionExpect(silentChunker.finalTailRange(totalSamples: 80_000) == 0..<80_000, "uncommitted tail spans recording")

    // 5.0s speech + 0.7s pause + 2.0s speech => emits 1 chunk cleanly at pause midpoint and leaves final tail
    var multiSentence = [Float](repeating: 0.001, count: 16_000 * 8)
    for i in 0..<(16_000 * 5) { multiSentence[i] = 0.25 * Float(sin(Double(i) * 0.13)) }
    for i in Int(16_000 * 5.7)..<(16_000 * 8) { multiSentence[i] = 0.25 * Float(sin(Double(i) * 0.17)) }
    var pauseChunker = LivePauseChunker()
    var emittedChunks: [Range<Int>] = []
    for tick in stride(from: 1_600, through: multiSentence.count, by: 1_600) {
      emittedChunks.append(contentsOf: pauseChunker.consume(samples: Array(multiSentence.prefix(tick))))
    }
    recognitionExpect(emittedChunks.count == 1, "natural pause after 5s speech emits 1 chunk, got \(emittedChunks.count)")
    let tailRange = pauseChunker.finalTailRange(totalSamples: multiSentence.count)!
    recognitionExpect(tailRange.lowerBound == emittedChunks[0].upperBound, "clean pause cut has zero overlapping syllables: \(tailRange)")
    recognitionExpect(pauseChunker.tailHasPotentialSpeech(samples: multiSentence[tailRange]), "spoken tail is preserved")
    recognitionExpect(!pauseChunker.tailHasPotentialSpeech(samples: ArraySlice([Float](repeating: 0.0005, count: 8_000))), "pure room-floor tail is skipped")

    // Continuous 18s nonstop speech triggers forced valley cut with overlap
    var nonstop = [Float](repeating: 0, count: 16_000 * 18)
    for i in 0..<nonstop.count {
      let dipped = (i >= 16_000 * 14 && i < Int(16_000 * 14.3))
      nonstop[i] = (dipped ? 0.02 : 0.25) * Float(sin(Double(i) * 0.15))
    }
    var forcedChunker = LivePauseChunker()
    let forcedEmitted = forcedChunker.consume(samples: nonstop)
    recognitionExpect(forcedEmitted.count == 1, "continuous speech triggers forced valley cut")
    recognitionExpect(forcedEmitted[0].upperBound >= Int(16_000 * 13.8) && forcedEmitted[0].upperBound <= Int(16_000 * 14.6), "forced cut lands in energy valley: \(forcedEmitted[0])")

    stage = "live transcript preview state machine and caption compaction"
    recognitionExpect(silentChunker.speechStartedInSegmentAt == nil && silentChunker.lastSpeechSampleInSegment == nil, "pure silence sets no speech bounds")
    recognitionExpect(!pauseChunker.hasAudioAboveSilenceFloor(samples: ArraySlice([Float]())), "empty slice has no audio above silence floor")
    recognitionExpect(!pauseChunker.hasAudioAboveSilenceFloor(samples: ArraySlice([Float](repeating: 0.0005, count: 1_600))), "room-floor slice has no audio above silence floor")
    let shortSpeechBurst = (0..<800).map { 0.20 * Float(sin(Double($0) * 0.19)) } // 50 ms (< 180 ms tail min)
    recognitionExpect(pauseChunker.hasAudioAboveSilenceFloor(samples: ArraySlice(shortSpeechBurst)), "strict silence floor catches 50 ms trailing speech burst")
    recognitionExpect(pauseChunker.speechStartedInSegmentAt != nil && pauseChunker.lastSpeechSampleInSegment != nil, "spoken second segment tracks speech start and end")

    var liveState = LiveTranscriptState()
    recognitionExpect(liveState.displayText().isEmpty, "initial live transcript is empty")
    recognitionExpect(liveState.beginPreviewIfReady(totalSamples: 16_000, speechStartSample: nil, lastSpeechSample: nil) == nil, "no preview before speech starts")
    recognitionExpect(liveState.beginPreviewIfReady(totalSamples: 16_000, speechStartSample: 12_000, lastSpeechSample: 16_000) == nil, "waits for 0.50s of speech after speechStart")

    let firstReq = liveState.beginPreviewIfReady(totalSamples: 20_000, speechStartSample: 12_000, lastSpeechSample: 20_000)
    recognitionExpect(firstReq?.range == 0..<20_000 && firstReq?.generation == 1, "first preview fires at 0.50s speech")
    recognitionExpect(liveState.beginPreviewIfReady(totalSamples: 32_000, speechStartSample: 12_000, lastSpeechSample: 32_000) == nil, "single-flight blocks overlapping preview")
    recognitionExpect(!liveState.completePreview(generation: 99, committedMark: 0, sampleEnd: 20_000, completedAtTotalSamples: 22_000, text: "stale"), "rejects stale preview generation")
    recognitionExpect(liveState.completePreview(generation: 1, committedMark: 0, sampleEnd: 20_000, completedAtTotalSamples: 21_600, text: "  今天天气  "), "accepts active preview generation")
    recognitionExpect(liveState.displayText().confirmed.isEmpty && liveState.displayText().draft == "今天天气" && liveState.displayText().combined == "今天天气", "displays draft text")
    recognitionExpect(liveState.beginPreviewIfReady(totalSamples: 24_000, speechStartSample: 12_000, lastSpeechSample: 24_000) == nil, "respects delta & cooldown interval")

    let secondReq = liveState.beginPreviewIfReady(totalSamples: 28_000, speechStartSample: 12_000, lastSpeechSample: 24_000)
    recognitionExpect(secondReq?.range == 0..<28_000 && secondReq?.generation == 2, "fires settle preview after speech stops")
    recognitionExpect(liveState.completePreview(generation: 2, committedMark: 0, sampleEnd: 28_000, completedAtTotalSamples: 29_000, text: "今天天气真不错"), "updates live draft")
    recognitionExpect(liveState.beginPreviewIfReady(totalSamples: 40_000, speechStartSample: 12_000, lastSpeechSample: 24_000) == nil, "throttles duplicate previews while user remains silent")

    // Zero-wait cache hit safety checks
    recognitionExpect(liveState.reusableFinalTail(totalSamples: 32_000, lastSpeechSample: 24_000, trailingAfterPreviewHasSpeech: true) == nil, "cache misses when trailing audio has speech")
    recognitionExpect(liveState.reusableFinalTail(totalSamples: 32_000, lastSpeechSample: 26_500, trailingAfterPreviewHasSpeech: false) == nil, "cache misses when preview lacked 180ms trailing silence")
    recognitionExpect(liveState.reusableFinalTail(totalSamples: 32_000, lastSpeechSample: 24_000, trailingAfterPreviewHasSpeech: false) == "今天天气真不错", "cache hits when speech settled and only silence followed")

    // Cancellation path clears in-flight state cleanly
    let cancelReq = liveState.beginPreviewIfReady(totalSamples: 42_000, speechStartSample: 12_000, lastSpeechSample: 41_000)
    recognitionExpect(cancelReq?.generation == 3, "resumed speech triggers next preview")
    liveState.cancelInFlightPreview(generation: 999, currentTotalSamples: 43_000)
    recognitionExpect(liveState.isPreviewInFlight, "ignores mismatched cancellation generation")
    liveState.cancelInFlightPreview(generation: 3, currentTotalSamples: 43_000)
    recognitionExpect(!liveState.isPreviewInFlight, "clears in-flight flag on matching cancellation")

    // Confirmed chunk handoff preserves draft with zero flicker, then promotes to confirmed
    let chunk0 = liveState.registerDispatchedChunk(newCommittedSampleCount: 80_000)
    recognitionExpect(chunk0 == 0 && liveState.pendingConfirmedCount == 1, "registers chunk 0")
    recognitionExpect(liveState.reusableFinalTail(totalSamples: 82_000, lastSpeechSample: 24_000, trailingAfterPreviewHasSpeech: false) == nil, "stale committed mark cannot hit final tail cache")
    recognitionExpect(liveState.displayText().draft == "今天天气真不错", "keeps prior draft visible during chunk 0 commit to avoid flicker")
    recognitionExpect(liveState.beginPreviewIfReady(totalSamples: 96_000, speechStartSample: 80_000, lastSpeechSample: 96_000) == nil, "defers new previews while confirmed chunk is pending")
    liveState.completeConfirmedChunk(index: chunk0, text: "第一句说完了。")
    recognitionExpect(liveState.displayText().confirmed == "第一句说完了。" && liveState.displayText().draft.isEmpty, "promotes chunk 0 to confirmed and clears stale draft")

    let seg2Req = liveState.beginPreviewIfReady(totalSamples: 92_000, speechStartSample: 82_000, lastSpeechSample: 92_000)
    recognitionExpect(seg2Req?.range == 80_000..<92_000, "new segment previews only uncommitted tail")
    recognitionExpect(liveState.completePreview(generation: seg2Req!.generation, committedMark: seg2Req!.committedMark, sampleEnd: 92_000, completedAtTotalSamples: 93_000, text: "第二句正在说"), "updates second segment draft")
    recognitionExpect(liveState.displayText().confirmed == "第一句说完了。" && liveState.displayText().draft == "第二句正在说", "combines confirmed + active draft")
    let chunk1 = liveState.registerDispatchedChunk(newCommittedSampleCount: 160_000)
    recognitionExpect(liveState.displayText().confirmed == "第一句说完了。" && liveState.displayText().draft == "第二句正在说", "keeps segment 2 draft visible during chunk 1 commit")
    liveState.completeConfirmedChunk(index: chunk1, text: "第二句也说完了。")
    recognitionExpect(liveState.displayText().confirmed == "第一句说完了。第二句也说完了。" && liveState.displayText().draft.isEmpty, "merges confirmed chunks in order")

    // Live caption compaction
    let shortCap = compactLiveCaption(confirmed: "Hello", draft: "world", maxCharacters: 40)
    recognitionExpect(shortCap.confirmed == "Hello" && shortCap.draft == "world", "short caption stays intact")
    let tinyCap = compactLiveCaption(confirmed: "abc", draft: "def", maxCharacters: 4)
    recognitionExpect(tinyCap.confirmed == "abc" && tinyCap.draft == "def", "small maxCharacters bypasses truncation")
    let longConfirmed = String(repeating: "甲", count: 80)
    let truncConfirmed = compactLiveCaption(confirmed: longConfirmed, draft: "最新内容", maxCharacters: 30)
    recognitionExpect(truncConfirmed.confirmed.hasPrefix("… ") && truncConfirmed.draft == "最新内容" && truncConfirmed.confirmed.count + truncConfirmed.draft.count <= 30, "front-truncates confirmed while preserving full draft")
    let longDraft = String(repeating: "乙", count: 50)
    let truncDraft = compactLiveCaption(confirmed: "旧内容", draft: longDraft, maxCharacters: 20)
    recognitionExpect(truncDraft.confirmed.isEmpty && truncDraft.draft.hasPrefix("… ") && truncDraft.draft.count == 20, "front-truncates overly long draft alone")
    let exactDraftBudget = compactLiveCaption(confirmed: "前文很长", draft: String(repeating: "丙", count: 17), maxCharacters: 20)
    recognitionExpect(exactDraftBudget.confirmed.hasPrefix("… ") || exactDraftBudget.draft.hasPrefix("… "), "handles tight confirmed budget gracefully")

    // Round 2 regressions: allowCutting:false preserves lastSpeechSampleInSegment, steady 0.035 fan noise adapts,
    // DC offset does not trigger false speech, <100ms loud single-word preserved, and hotwordsVersion invalidates cache.
    var stopChunker = LivePauseChunker()
    var speechPlusPause = [Float](repeating: 0.0008, count: 16_000 * 6)
    for i in 0..<(16_000 * 5) { speechPlusPause[i] = 0.25 * Float(sin(Double(i) * 0.13)) }
    let noCutEmitted = stopChunker.consume(samples: speechPlusPause, allowCutting: false)
    recognitionExpect(noCutEmitted.isEmpty, "allowCutting:false must not emit cuts during stopAndSnapshot")
    recognitionExpect(stopChunker.lastSpeechSampleInSegment != nil, "allowCutting:false preserves lastSpeechSampleInSegment for tail cache")

    var noisyChunker = LivePauseChunker()
    var steadyFan = [Float](repeating: 0, count: 16_000 * 3)
    for i in 0..<steadyFan.count {
      steadyFan[i] = 0.035 * Float(sin(Double(i) * 0.37))
    }
    _ = noisyChunker.consume(samples: steadyFan, allowCutting: false)
    recognitionExpect(noisyChunker.ambientFloorRMS >= 0.020, "steady 0.035 ambient noise adapts ambientFloorRMS upwards: \(noisyChunker.ambientFloorRMS)")
    recognitionExpect(!noisyChunker.tailHasPotentialSpeech(samples: ArraySlice(steadyFan.suffix(8_000))), "adapted steady fan noise is treated as silence tail")

    // Round 3 regression: startup near-zero silence followed by steady 0.035 fan noise must NOT snap floor back down.
    var startupThenFan = [Float](repeating: 0.0001, count: 16_000 / 5) // 200ms startup zeros
    let fan4s = (0..<(16_000 * 4)).map { 0.035 * Float(sin(Double($0) * 0.37)) }
    startupThenFan.append(contentsOf: fan4s)
    var startupFanChunker = LivePauseChunker()
    _ = startupFanChunker.consume(samples: startupThenFan, allowCutting: false)
    recognitionExpect(startupFanChunker.ambientFloorRMS >= 0.020, "startup silence must not snap adapted fan floor back down: \(startupFanChunker.ambientFloorRMS)")

    var dcChunker = LivePauseChunker()
    let dcBiasedSilence = [Float](repeating: 0.25, count: 16_000 * 2)
    _ = dcChunker.consume(samples: dcBiasedSilence, allowCutting: false)
    recognitionExpect(dcChunker.speechStartedInSegmentAt == nil, "constant DC bias must not register as speech")
    recognitionExpect(!dcChunker.tailHasPotentialSpeech(samples: ArraySlice(dcBiasedSilence)), "DC bias alone has no speech energy")

    // Strong 65 ms single-word syllable ("好") surrounded by quiet room noise must survive trimming.
    var shortWordAudio = [Float](repeating: 0.0005, count: 16_000 * 2)
    for i in 12_000..<13_040 { shortWordAudio[i] = 0.32 * Float(sin(Double(i) * 0.19)) }
    let shortWordRange = recognitionSampleContentRange(samples: shortWordAudio, sampleRate: 16_000)
    recognitionExpect(shortWordRange != nil && shortWordRange!.contains(12_500), "strong 65ms single-word utterance is preserved: \(String(describing: shortWordRange))")

    // HotwordsVersion mismatch must invalidate cached & in-flight preview reuse.
    var hwState = LiveTranscriptState()
    let hwReq = hwState.beginPreviewIfReady(totalSamples: 24_000, speechStartSample: 8_000, lastSpeechSample: 18_000)!
    recognitionExpect(
      !hwState.canReuseInFlightPreview(
        committedMark: hwReq.committedMark,
        sampleEnd: hwReq.range.upperBound,
        totalSamples: 26_000,
        lastSpeechSample: 18_000,
        trailingAfterPreviewHasSpeech: false,
        previewHotwordsVersion: 0,
        currentHotwordsVersion: 1
      ),
      "in-flight preview with stale hotwordsVersion must not be reused"
    )
    _ = hwState.completePreview(
      generation: hwReq.generation,
      committedMark: hwReq.committedMark,
      sampleEnd: hwReq.range.upperBound,
      completedAtTotalSamples: 25_000,
      text: "旧词库预览",
      hotwordsVersion: 0
    )
    recognitionExpect(
      hwState.reusableFinalTail(
        totalSamples: 26_000,
        lastSpeechSample: 18_000,
        trailingAfterPreviewHasSpeech: false,
        currentHotwordsVersion: 1
      ) == nil,
      "completed preview with stale hotwordsVersion must not hit final tail cache"
    )
    recognitionExpect(
      hwState.reusableFinalTail(
        totalSamples: 26_000,
        lastSpeechSample: 18_000,
        trailingAfterPreviewHasSpeech: false,
        currentHotwordsVersion: 0
      ) == "旧词库预览",
      "matching hotwordsVersion hits final tail cache"
    )

    // Pause-aware fast-settle on 1.7B calmer cadence fires promptly when user pauses >=140ms.
    var fastSettle = LiveTranscriptState(
      minInitialPreviewDuration: 0.80,
      minDeltaPreviewDuration: 1.05,
      minCooldownDuration: 0.70,
      minCacheTrailingSilenceDuration: 0.10
    )
    let fs1 = fastSettle.beginPreviewIfReady(totalSamples: 16_000, speechStartSample: 2_000, lastSpeechSample: 16_000)
    recognitionExpect(fs1 != nil, "initial 1.7B preview fires at 0.80s speech")
    _ = fastSettle.completePreview(
      generation: fs1!.generation, committedMark: 0, sampleEnd: 16_000, completedAtTotalSamples: 19_000, text: "前半句"
    )
    // While still speaking continuously (no pause), calmer 1.7B cadence holds off to prevent GPU contention.
    recognitionExpect(
      fastSettle.beginPreviewIfReady(totalSamples: 22_400, speechStartSample: 2_000, lastSpeechSample: 22_400) == nil,
      "calmer 1.7B cadence avoids mid-speech GPU churn"
    )
    // Once speaker pauses >=140ms (2240 samples) after lastSpeechSample=20_000, pauseFastSettle fires immediately!
    let fs2 = fastSettle.beginPreviewIfReady(totalSamples: 22_400, speechStartSample: 2_000, lastSpeechSample: 20_000)
    recognitionExpect(fs2?.range == 0..<22_400, "pauseFastSettle fires promptly on >=140ms pause for cache hit")

    // AudioCaptureMode metadata & near-field soft gate DSP regressions
    recognitionExpect(AudioCaptureMode.nearFieldFocus.usesVoiceProcessing && AudioCaptureMode.nearFieldFocus.usesNearFieldSoftGate, "nearFieldFocus enables both VPIO and soft gate")
    recognitionExpect(!AudioCaptureMode.softGateOnly.usesVoiceProcessing && AudioCaptureMode.softGateOnly.usesNearFieldSoftGate, "softGateOnly skips VPIO and enables soft gate")
    recognitionExpect(!AudioCaptureMode.standard.usesVoiceProcessing && !AudioCaptureMode.standard.usesNearFieldSoftGate, "standard disables both VPIO and soft gate")
    recognitionExpect(AudioCaptureMode.allCases.allSatisfy { !$0.title.isEmpty && !$0.shortTitle.isEmpty }, "all capture modes have titles")

    // Scenario A: distant speaker (0.018 amp) before & after near-field primary speaker (0.25 amp) is suppressed & trimmed.
    var nearFarMix = [Float](repeating: 0.0005, count: 16_000 * 5) // 5.0s
    for i in 0..<16_000 { nearFarMix[i] = 0.025 * Float(sin(Double(i) * 0.17)) } // 0.0-1.0s distant coworker (~0.018 RMS)
    for i in (16_000 * 2)..<(16_000 * 3) { nearFarMix[i] = 0.25 * Float(sin(Double(i) * 0.13)) } // 2.0-3.0s primary user (~0.177 RMS)
    for i in (16_000 * 4)..<(16_000 * 5) { nearFarMix[i] = 0.025 * Float(sin(Double(i) * 0.19)) } // 4.0-5.0s distant coworker (~0.018 RMS)
    let gated = applyNearFieldSoftGate(samples: nearFarMix[...], sampleRate: 16_000)
    recognitionExpect(gated.count == nearFarMix.count, "soft gate preserves sample count")
    let distantRMS = sqrt(gated[0..<8_000].reduce(0.0) { $0 + Double($1) * Double($1) } / 8_000.0)
    let primaryRMS = sqrt(gated[(16_000 * 2)..<(16_000 * 3)].reduce(0.0) { $0 + Double($1) * Double($1) } / 16_000.0)
    let trailingDistantRMS = sqrt(gated[(16_000 * 4 + 8_000)..<(16_000 * 5)].reduce(0.0) { $0 + Double($1) * Double($1) } / 8_000.0)
    recognitionExpect(primaryRMS >= 0.16, "near-field primary speaker stays at full gain: \(primaryRMS)")
    recognitionExpect(distantRMS <= 0.0025, "leading distant speaker attenuated ~-24dB: \(distantRMS)")
    recognitionExpect(trailingDistantRMS <= 0.0025, "trailing distant speaker attenuated ~-24dB: \(trailingDistantRMS)")
    let gatedWAV = recognitionAudioTrimmedWAVData(from: nearFarMix, sampleRate: 16_000, nearFieldSoftGate: true)
    let rawWAV = recognitionAudioTrimmedWAVData(from: nearFarMix, sampleRate: 16_000, nearFieldSoftGate: false)
    recognitionExpect(gatedWAV != nil && rawWAV != nil && gatedWAV!.count < rawWAV!.count / 2, "near-field gated WAV trims away leading/trailing distant voices")

    // Scenario B: quiet solo speaker (~0.020 RMS) must stay untouched (never clipped).
    let quietSolo = (0..<32_000).map { 0.028 * Float(sin(Double($0) * 0.15)) }
    let quietGated = applyNearFieldSoftGate(samples: quietSolo[...], sampleRate: 16_000)
    recognitionExpect(quietGated == quietSolo, "quiet solo recording stays 100% untouched")

    // Scenario C: single brief desk knock (0.60 amp for 40ms) must NOT skew p85 and suppress normal speech (0.10 amp).
    var knockAndSpeech = (0..<32_000).map { 0.12 * Float(sin(Double($0) * 0.14)) }
    for i in 1_000..<1_640 { knockAndSpeech[i] = 0.65 * Float(sin(Double(i) * 0.31)) }
    let knockGated = applyNearFieldSoftGate(samples: knockAndSpeech[...], sampleRate: 16_000)
    let speechPartRMS = sqrt(knockGated[16_000..<28_000].reduce(0.0) { $0 + Double($1) * Double($1) } / 12_000.0)
    recognitionExpect(speechPartRMS >= 0.08, "brief transient desk knock does not suppress primary speech: \(speechPartRMS)")

    // Regression for macOS VPIO 9-channel DiscreteInOrder aggregate format + >4096-frame tap lossless resampling.
    var discrete9 = AudioChannelLayout(
      mChannelLayoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 9,
      mChannelBitmap: [],
      mNumberChannelDescriptions: 0,
      mChannelDescriptions: AudioChannelDescription()
    )
    let layout9 = AVAudioChannelLayout(layout: &discrete9)
    let vpio9Format = AVAudioFormat(
      commonFormat: .pcmFormatFloat32, sampleRate: 48_000, interleaved: false, channelLayout: layout9
    )
    let resampler = MonoPCMResampler(inputSampleRate: 48_000, targetSampleRate: 16_000)!
    var resampledAll: [Float] = []
    var scratch: [Float] = []
    for chunk in 0..<5 {
      let buf9 = AVAudioPCMBuffer(pcmFormat: vpio9Format, frameCapacity: 4_800)!
      buf9.frameLength = 4_800
      for c in 0..<9 {
        let ch = buf9.floatChannelData![c]
        for i in 0..<4_800 {
          let t = Double(chunk * 4_800 + i) / 48_000.0
          ch[i] = 0.5 * Float(sin(2.0 * .pi * 440.0 * t))
        }
      }
      resampler.process(buf9, into: &scratch)
      resampledAll.append(contentsOf: scratch)
    }
    resampler.flush(into: &resampledAll)
    let resampledRMS = sqrt(resampledAll.reduce(0.0) { $0 + Double($1) * Double($1) } / Double(max(1, resampledAll.count)))
    recognitionExpect(resampledAll.count >= 7_950 && resampledAll.count <= 8_050, "48kHz 5x4800 frames resamples losslessly to ~8000 samples (got \(resampledAll.count))")
    recognitionExpect(resampledRMS >= 0.30, "9-channel VPIO discrete format preserves full audio amplitude (got RMS \(resampledRMS))")

    stage = "audio input device selection and leading pop-spike safety"
    recognitionExpect(AudioInputSelection(storedValue: nil) == .systemDefault && AudioInputSelection.systemDefault.storageValue == nil, "default input selection round-trip")
    recognitionExpect(AudioInputSelection(storedValue: "  ") == .systemDefault, "blank input selection defaults")
    recognitionExpect(AudioInputSelection(storedValue: AudioInputSelection.builtInStorageValue) == .builtInPreferred && AudioInputSelection.builtInPreferred.storageValue == AudioInputSelection.builtInStorageValue, "built-in preferred round-trip")
    recognitionExpect(AudioInputSelection(storedValue: "BuiltInMicUID") == .deviceUID("BuiltInMicUID") && AudioInputSelection.deviceUID("BuiltInMicUID").storageValue == "BuiltInMicUID", "device UID selection round-trip")

    let sampleDevices = [
      AudioInputDevice(id: 1, uid: "mic-builtin", name: "MacBook Pro Microphone", isBuiltIn: true, isBluetooth: false, isDefault: false),
      AudioInputDevice(id: 2, uid: "airpods-bt", name: "AirPods", isBuiltIn: false, isBluetooth: true, isDefault: true),
    ]
    recognitionExpect(resolvedAudioInputDevice(selection: .systemDefault, available: sampleDevices) == nil, "systemDefault delegates to CoreAudio default")
    recognitionExpect(effectiveAudioInputDevice(selection: .systemDefault, available: sampleDevices)?.uid == "airpods-bt", "effective default resolves default device")
    recognitionExpect(resolvedAudioInputDevice(selection: .builtInPreferred, available: sampleDevices)?.uid == "mic-builtin", "builtInPreferred picks Mac built-in mic over Bluetooth default")
    recognitionExpect(resolvedAudioInputDevice(selection: .builtInPreferred, available: [sampleDevices[1]]) == nil, "builtInPreferred falls back cleanly when no built-in mic exists")
    recognitionExpect(resolvedAudioInputDevice(selection: .deviceUID("airpods-bt"), available: sampleDevices)?.id == 2, "explicit UID picks matching device")
    recognitionExpect(resolvedAudioInputDevice(selection: .deviceUID("missing"), available: sampleDevices) == nil, "disconnected UID falls back cleanly")
    recognitionExpect(audioInputSelectionSummary(selection: .systemDefault, available: sampleDevices).contains("AirPods"), "summary shows default device")
    recognitionExpect(audioInputSelectionSummary(selection: .systemDefault, available: []).contains("系统默认"), "summary handles empty device list")
    recognitionExpect(audioInputSelectionSummary(selection: .builtInPreferred, available: sampleDevices).contains("MacBook Pro"), "summary shows built-in device")
    recognitionExpect(audioInputSelectionSummary(selection: .builtInPreferred, available: []).contains("回退"), "summary shows built-in fallback")
    recognitionExpect(audioInputSelectionSummary(selection: .deviceUID("airpods-bt"), available: sampleDevices) == "AirPods", "summary shows explicit device name")
    recognitionExpect(audioInputSelectionSummary(selection: .deviceUID("gone"), available: sampleDevices).contains("已断开"), "summary shows disconnected fallback")
    _ = availableAudioInputDevices() // exercises real CoreAudio device enumeration on host

    // Bluetooth unmute pop spike (1.15) + moderate ambient hum (0.008) must NOT clip soft first syllable (0.018)
    var popAndSoftStart = [Float](repeating: 0.008, count: 16_000 * 3)
    for i in 1_600..<6_400 { popAndSoftStart[i] = 0.025 * Float(sin(Double(i) * 0.14)) } // soft initial word at 0.10..0.40s
    popAndSoftStart[24_000] = 1.15 // Bluetooth unmute click spike at 1.50s
    for i in 25_000..<40_000 { popAndSoftStart[i] = 0.30 * Float(sin(Double(i) * 0.14)) }
    let popRange = recognitionSampleContentRange(samples: popAndSoftStart, sampleRate: 16_000)!
    recognitionExpect(popRange.lowerBound <= 1_600, "soft initial syllable before pop spike must not be trimmed: \(popRange)")

    stage = "Quartz-to-AppKit live preview anchor geometry"
    let converted = appKitRect(fromQuartzRect: CGRect(x: 200, y: 100, width: 2, height: 20), primaryScreenHeight: 900)
    recognitionExpect(converted == CGRect(x: 200, y: 780, width: 2, height: 20), "converts Quartz top-left caret to AppKit bottom-left")
    let secondaryAbove = appKitRect(fromQuartzRect: CGRect(x: 100, y: -500, width: 2, height: 20), primaryScreenHeight: 900)
    recognitionExpect(secondaryAbove == CGRect(x: 100, y: 1380, width: 2, height: 20), "supports secondary display above primary")
    recognitionExpect(appKitRect(fromQuartzRect: CGRect(x: 0, y: 0, width: -1, height: 10), primaryScreenHeight: 900) == nil, "rejects negative width")
    recognitionExpect(appKitRect(fromQuartzRect: CGRect(x: 0, y: 0, width: 10, height: 10), primaryScreenHeight: 0) == nil, "rejects invalid primary height")

    let caretAnchor = usableFocusedAnchorRect(
      caretQuartzRect: CGRect(x: 300, y: 400, width: 1, height: 18),
      elementQuartzRect: CGRect(x: 100, y: 380, width: 600, height: 60),
      primaryScreenHeight: 900
    )
    recognitionExpect(caretAnchor == CGRect(x: 300, y: 482, width: 1, height: 18), "prefers exact caret bounds when available")
    let inputBoxAnchor = usableFocusedAnchorRect(
      caretQuartzRect: nil,
      elementQuartzRect: CGRect(x: 120, y: 700, width: 500, height: 80),
      primaryScreenHeight: 900
    )
    recognitionExpect(inputBoxAnchor == CGRect(x: 120, y: 120, width: 500, height: 80), "falls back to compact input box when caret unavailable")
    let giantCanvasFallback = usableFocusedAnchorRect(
      caretQuartzRect: CGRect(x: 0, y: 0, width: 0, height: 0),
      elementQuartzRect: CGRect(x: 0, y: 40, width: 1440, height: 800),
      primaryScreenHeight: 900
    )
    recognitionExpect(giantCanvasFallback == nil, "ignores full-window editor canvas so preview uses bottom HUD")

    print("PASS: recognition, boundary merge, live preview, audio input, and model replacement regressions")
  } catch {
    recognitionExpect(false, "\(stage): unexpected error: \(error)")
  }
}

func runRecognitionCancellationTests() async {
  do {
    let cancelledBeforeRun = Task.detached {
      while !Task.isCancelled { await Task.yield() }
      return try processOutput(executableURL: URL(fileURLWithPath: "/linea-cancelled-command-must-not-launch"), arguments: [])
    }
    cancelledBeforeRun.cancel()
    do {
      _ = try await cancelledBeforeRun.value
      recognitionExpect(false, "pre-cancelled process must not launch")
    } catch is CancellationError {}

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("linea-cancellation-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    for ignoresTermination in [false, true] {
      let marker = directory.appendingPathComponent(UUID().uuidString)
      let queue = DispatchQueue(label: "linea-cancellation-queue-test")
      let task = Task.detached {
        try queue.sync {
          try processOutput(
            executableURL: URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", (ignoresTermination ? "trap '' TERM; " : "") + #"printf '%s' "$$" > "$1"; exec /bin/sleep 20"#, "linea-test", marker.path],
            timeout: ignoresTermination ? 30 : nil
          )
        }
      }
      defer { task.cancel() }
      var pid: Int32?
      for _ in 0..<200 {
        if let text = try? String(contentsOf: marker, encoding: .utf8), let value = Int32(text) {
          pid = value
          break
        }
        try await Task.sleep(nanoseconds: 10_000_000)
      }
      guard let pid else {
        task.cancel()
        _ = try? await task.value
        recognitionExpect(false, "cancellation child must start")
        return
      }
      let started = ProcessInfo.processInfo.systemUptime
      task.cancel()
      do {
        _ = try await task.value
        recognitionExpect(false, "queue.sync must preserve task cancellation")
      } catch is CancellationError {}
      let duration = ProcessInfo.processInfo.systemUptime - started
      recognitionExpect(duration < 2.5, "cancellation must terminate promptly, got \(duration)s")
      recognitionExpect(kill(pid, 0) == -1 && errno == ESRCH, "cancelled child must be reaped, including SIGTERM-resistant children")
      print(String(format: "PASS: process cancellation through queue.sync (ignore TERM=%@) %.3fs", ignoresTermination.description, duration))
    }
  } catch {
    recognitionExpect(false, "cancellation regression: \(error)")
  }
}

#if RECOGNITION_REGRESSION_STANDALONE
@main
private enum RecognitionRegressionMain {
  static func main() async {
    runRecognitionRegressionTests()
    await runRecognitionCancellationTests()
  }
}
#endif
