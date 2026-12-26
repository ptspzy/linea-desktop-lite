import CryptoKit
import Foundation

private struct RedesignRegressionFailure: Error, CustomStringConvertible {
  let description: String
}

private func redesignExpect(_ condition: Bool, _ message: String) throws {
  if !condition { throw RedesignRegressionFailure(description: message) }
}

private let mockModelPayload = Data((0..<4_096).map { UInt8($0 & 0xFF) })
private let mockModelSHA256 = SHA256.hash(data: mockModelPayload).map { String(format: "%02x", $0) }.joined()

private final class MockModelDownloadProtocol: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else { return }
    let path = url.path

    if path.hasSuffix("/not-found.gguf") {
      let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
      return
    }

    if path.hasSuffix("/tampered.gguf") {
      var bad = mockModelPayload
      bad[10] ^= 0xFF
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Length": String(bad.count)]
      )!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: bad)
      client?.urlProtocolDidFinishLoading(self)
      return
    }

    if path.hasSuffix("/truncated.gguf") {
      let shortData = mockModelPayload.prefix(1_000)
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Length": String(shortData.count)]
      )!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: Data(shortData))
      client?.urlProtocolDidFinishLoading(self)
      return
    }

    if path.hasSuffix("/hang.gguf") {
      let response = HTTPURLResponse(
        url: url,
        statusCode: 200,
        httpVersion: "HTTP/1.1",
        headerFields: ["Content-Length": String(mockModelPayload.count)]
      )!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: mockModelPayload.prefix(512))
      // Intentionally do not finish so cancellation tests can cancel mid-stream.
      return
    }

    // Handle HTTP Range resume (206 Partial Content) or full 200 OK.
    if let rangeHeader = request.value(forHTTPHeaderField: "Range"),
       rangeHeader.hasPrefix("bytes="),
       rangeHeader.hasSuffix("-"),
       let offset = Int(rangeHeader.dropFirst(6).dropLast()),
       offset > 0, offset < mockModelPayload.count {
      let slice = mockModelPayload.subdata(in: offset..<mockModelPayload.count)
      let response = HTTPURLResponse(
        url: url,
        statusCode: 206,
        httpVersion: "HTTP/1.1",
        headerFields: [
          "Content-Length": String(slice.count),
          "Content-Range": "bytes \(offset)-\(mockModelPayload.count - 1)/\(mockModelPayload.count)",
        ]
      )!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocol(self, didLoad: slice)
      client?.urlProtocolDidFinishLoading(self)
      return
    }

    let response = HTTPURLResponse(
      url: url,
      statusCode: 200,
      httpVersion: "HTTP/1.1",
      headerFields: ["Content-Length": String(mockModelPayload.count)]
    )!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    for start in stride(from: 0, to: mockModelPayload.count, by: 1_024) {
      let end = min(start + 1_024, mockModelPayload.count)
      client?.urlProtocol(self, didLoad: mockModelPayload.subdata(in: start..<end))
    }
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

private final class RetryAndFallbackMockProtocol: URLProtocol, @unchecked Sendable {
  struct RecordedRequest: Sendable {
    let host: String
    let path: String
    let range: String?
  }

  private static let lock = NSLock()
  nonisolated(unsafe) private static var recorded: [RecordedRequest] = []
  nonisolated(unsafe) private static var attemptsByKey: [String: Int] = [:]

  static func reset() {
    lock.withLock {
      recorded.removeAll()
      attemptsByKey.removeAll()
    }
  }

  static func snapshotRequests() -> [RecordedRequest] {
    lock.withLock { recorded }
  }

  private static func nextAttempt(host: String, path: String, range: String?) -> Int {
    lock.withLock {
      recorded.append(RecordedRequest(host: host, path: path, range: range))
      let key = "\(host)\(path)"
      let next = (attemptsByKey[key] ?? 0) + 1
      attemptsByKey[key] = next
      return next
    }
  }

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else { return }
    let host = url.host?.lowercased() ?? ""
    let path = url.path
    let rangeHeader = request.value(forHTTPHeaderField: "Range")
    let attempt = Self.nextAttempt(host: host, path: path, range: rangeHeader)

    if path.hasSuffix("/strict-404.gguf") {
      let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
      return
    }

    if path.hasSuffix("/custom-503.gguf") || path.hasSuffix("/backoff-cancel.gguf") {
      let response = HTTPURLResponse(url: url, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: nil)!
      client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
      client?.urlProtocolDidFinishLoading(self)
      return
    }

    if path.hasSuffix("/fallback-from-mirror.gguf") {
      if host == "hf-mirror.com" {
        client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        return
      }
      serveFullPayload(url: url)
      return
    }

    if path.hasSuffix("/fallback-from-official.gguf") {
      if host == "huggingface.co" {
        client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
        return
      }
      serveFullPayload(url: url)
      return
    }

    if path.hasSuffix("/retry-flaky.gguf") {
      if attempt == 1 {
        let response = HTTPURLResponse(url: url, statusCode: 503, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
        return
      }
      if attempt == 2 {
        client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        return
      }
      if let rangeHeader,
         rangeHeader.hasPrefix("bytes="),
         rangeHeader.hasSuffix("-"),
         let offset = Int(rangeHeader.dropFirst(6).dropLast()),
         offset > 0, offset < mockModelPayload.count {
        let slice = mockModelPayload.subdata(in: offset..<mockModelPayload.count)
        let response = HTTPURLResponse(
          url: url,
          statusCode: 206,
          httpVersion: "HTTP/1.1",
          headerFields: [
            "Content-Length": String(slice.count),
            "Content-Range": "bytes \(offset)-\(mockModelPayload.count - 1)/\(mockModelPayload.count)",
          ]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: slice)
        client?.urlProtocolDidFinishLoading(self)
        return
      }
      serveFullPayload(url: url)
      return
    }

    serveFullPayload(url: url)
  }

  private func serveFullPayload(url: URL) {
    let response = HTTPURLResponse(
      url: url,
      statusCode: 200,
      httpVersion: "HTTP/1.1",
      headerFields: ["Content-Length": String(mockModelPayload.count)]
    )!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: mockModelPayload)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}

private final class DownloadProgressBox: @unchecked Sendable {
  private let lock = NSLock()
  private var items: [ModelDownloadProgress] = []

  func record(_ progress: ModelDownloadProgress) {
    lock.withLock { items.append(progress) }
  }

  var snapshot: [ModelDownloadProgress] {
    lock.withLock { items }
  }
}

func runModelDownloadAndRedesignRegressionTests() async throws {
  // 1. Multi-engine ASR profile metadata & argument generation
  try redesignExpect(QwenModelProfile.allCases.count == 4, "Four ASR profiles (SenseVoice, Whisper, Qwen 0.6B/1.7B)")
  try redesignExpect(QwenModelProfile.senseVoiceSmall.crispBackendName == "sensevoice", "SenseVoice backend name")
  try redesignExpect(QwenModelProfile.whisperLargeV3Turbo.crispBackendName == "whisper", "Whisper backend name")
  try redesignExpect(QwenModelProfile.qwen0_6B.crispBackendName == "qwen3", "Qwen 0.6B backend name")
  try redesignExpect(QwenModelProfile.qwen1_7B.crispBackendName == "qwen3", "Qwen 1.7B backend name")
  for profile in QwenModelProfile.allCases {
    try redesignExpect(profile.defaultDownloadArtifact != nil, "Profile \(profile.rawValue) has default download artifact")
    try redesignExpect(!profile.cardSubtitle.isEmpty, "Profile \(profile.rawValue) has subtitle")
  }

  let whisperArgs = qwenCommandArguments(
    modelURL: URL(fileURLWithPath: "/models/ggml-large-v3-turbo-q5_0.bin"),
    audioURL: URL(fileURLWithPath: "/tmp/a.wav"),
    hotwords: ["Linea", "SwiftUI"],
    language: .chinesePrimary,
    backend: "whisper"
  )
  try redesignExpect(whisperArgs.contains("--backend") && whisperArgs.contains("whisper"), "Whisper CLI backend flag")
  try redesignExpect(whisperArgs.contains("--prompt"), "Whisper CLI passes prompt")
  try redesignExpect(!whisperArgs.contains("--hotwords"), "Whisper CLI uses prompt rather than qwen hotwords")

  let senseVoiceArgs = qwenCommandArguments(
    modelURL: URL(fileURLWithPath: "/models/sensevoice-small-q4_k.gguf"),
    audioURL: URL(fileURLWithPath: "/tmp/a.wav"),
    hotwords: ["Linea"],
    language: .autoDetect,
    backend: "sensevoice"
  )
  try redesignExpect(senseVoiceArgs.contains("sensevoice"), "SenseVoice CLI backend flag")
  try redesignExpect(!senseVoiceArgs.contains("--hotwords"), "SenseVoice CLI omits unsupported hotwords")

  let senseVoiceServerArgs = qwenServerArguments(
    modelURL: URL(fileURLWithPath: "/models/sensevoice-small-q4_k.gguf"),
    port: 18_001,
    backend: "sensevoice"
  )
  try redesignExpect(senseVoiceServerArgs.contains("sensevoice") && !senseVoiceServerArgs.contains("--lid-backend"), "SenseVoice server args")

  let whisperBody = String(
    decoding: buildQwenMultipartBody(
      wavData: Data("RIFF".utf8),
      hotwords: ["Qwen3-ASR"],
      language: .chinesePrimary,
      boundary: "TEST",
      backend: "whisper"
    ),
    as: UTF8.self
  )
  try redesignExpect(whisperBody.contains("name=\"prompt\"") && whisperBody.contains("以下是普通话的句子"), "Whisper multipart includes Simplified Chinese prompt")
  try redesignExpect(whisperBody.contains("name=\"response_format\"\r\n\r\njson"), "Whisper multipart requests JSON")

  let svBody = String(
    decoding: buildQwenMultipartBody(
      wavData: Data("RIFF".utf8),
      hotwords: ["Qwen3-ASR"],
      language: .chinesePrimary,
      boundary: "TEST",
      backend: "sensevoice"
    ),
    as: UTF8.self
  )
  try redesignExpect(svBody.contains("name=\"punctuation\"\r\n\r\ntrue"), "SenseVoice multipart enables ITN punctuation")

  // SenseVoice & Whisper defensive output cleaning
  try redesignExpect(cleanedQwenOutput("<|zh|><|NEUTRAL|><|Speech|><|withitn|>你好世界。") == "你好世界。", "Strips stray SenseVoice rich tags")
  try redesignExpect(cleanedQwenOutput("[BLANK_AUDIO] 你好 (BLANK_AUDIO)") == "你好", "Strips Whisper blank audio tokens")
  try redesignExpect(
    stripEchoedHotwords(from: "以下是普通话的句子。常用词：Linea, SwiftUI。今天上线新版本。", hotwords: ["Linea", "SwiftUI"]) == "今天上线新版本。",
    "Strips Whisper prompt echo prefix"
  )

  // 2. Mirror URL generation and security validation
  let qwen06 = QwenModelProfile.qwen0_6B.defaultDownloadArtifact!
  let hfMirrorURL = try ModelDownloader.downloadURL(
    for: qwen06,
    source: ModelDownloadSourceConfig(mirror: .hfMirror, customBaseURL: "")
  )
  try redesignExpect(
    hfMirrorURL.absoluteString == "https://hf-mirror.com/cstr/qwen3-asr-0.6b-GGUF/resolve/main/qwen3-asr-0.6b-q4_k.gguf",
    "HF-Mirror URL resolution"
  )
  let hfOfficialURL = try ModelDownloader.downloadURL(
    for: qwen06,
    source: ModelDownloadSourceConfig(mirror: .huggingFace, customBaseURL: "")
  )
  try redesignExpect(
    hfOfficialURL.absoluteString == "https://huggingface.co/cstr/qwen3-asr-0.6b-GGUF/resolve/main/qwen3-asr-0.6b-q4_k.gguf",
    "HuggingFace official URL resolution"
  )
  let flatTeamURL = try ModelDownloader.downloadURL(
    for: qwen06,
    source: ModelDownloadSourceConfig(mirror: .customTeam, customBaseURL: "https://models.company.internal/linea")
  )
  try redesignExpect(
    flatTeamURL.absoluteString == "https://models.company.internal/linea/qwen3-asr-0.6b-q4_k.gguf",
    "Flat custom team mirror appends filename"
  )
  let templateTeamURL = try ModelDownloader.downloadURL(
    for: qwen06,
    source: ModelDownloadSourceConfig(mirror: .customTeam, customBaseURL: "http://192.168.1.20:8080/{repo}/{filename}")
  )
  try redesignExpect(
    templateTeamURL.absoluteString == "http://192.168.1.20:8080/cstr/qwen3-asr-0.6b-GGUF/qwen3-asr-0.6b-q4_k.gguf",
    "Template custom intranet mirror expands placeholders and allows RFC1918 HTTP"
  )
  for badURL in [
    "http://public.example.com/models",
    "https://user:pass@models.company.internal/linea",
    "https://models.company.internal/../etc/passwd",
    "ftp://models.company.internal/linea",
    "https://models.company.internal/linea#frag",
  ] {
    var threw = false
    do {
      _ = try ModelDownloader.downloadURL(
        for: qwen06,
        source: ModelDownloadSourceConfig(mirror: .customTeam, customBaseURL: badURL)
      )
    } catch {
      threw = true
    }
    try redesignExpect(threw, "Rejected unsafe mirror URL: \(badURL)")
  }

  // 3. Offline streaming download, resume, SHA-256 verification, tamper rejection, cancellation
  let tempDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("linea-redesign-tests-\(UUID().uuidString)", isDirectory: true)
  try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: tempDir) }

  let sessionConfig = URLSessionConfiguration.ephemeral
  sessionConfig.protocolClasses = [MockModelDownloadProtocol.self]

  let testArtifact = QwenModelArtifact(
    profile: .senseVoiceSmall,
    filename: "sensevoice-small-q4_k.gguf",
    size: mockModelPayload.count,
    sha256: mockModelSHA256,
    variantLabel: "Q4_K",
    huggingFaceRepo: "cstr/sensevoice-small-GGUF"
  )
  let modelsRoot = tempDir.appendingPathComponent("models", isDirectory: true)
  let progressBox = DownloadProgressBox()
  let installed = try await ModelDownloader.downloadAndInstall(
    artifact: testArtifact,
    source: ModelDownloadSourceConfig(mirror: .hfMirror, customBaseURL: ""),
    modelsRoot: modelsRoot,
    configuration: sessionConfig
  ) { progressBox.record($0) }
  try redesignExpect(installed.artifact == testArtifact, "Downloaded artifact matches")
  try redesignExpect(FileManager.default.fileExists(atPath: installed.modelURL.path), "Installed model exists")
  try redesignExpect(
    (try? String(contentsOf: installed.receiptURL, encoding: .utf8)) == mockModelSHA256,
    "Verified SHA-256 receipt written"
  )
  let stages = progressBox.snapshot.map(\.stage)
  try redesignExpect(stages.contains(.verifying) && stages.contains(.installing) && stages.last == .completed, "Progress emits verifying -> installing -> completed")

  // Re-downloading an already-installed verified model short-circuits immediately.
  let secondInstall = try await ModelDownloader.downloadAndInstall(
    artifact: testArtifact,
    source: ModelDownloadSourceConfig(mirror: .customTeam, customBaseURL: "https://models.company.internal/not-found"),
    modelsRoot: modelsRoot,
    configuration: sessionConfig
  )
  try redesignExpect(secondInstall == installed, "Already-installed model returns immediately")

  // HTTP 206 Range resume from existing partial file.
  let resumeRoot = tempDir.appendingPathComponent("models-resume", isDirectory: true)
  let partURL = ModelDownloader.partialDownloadURL(for: testArtifact, modelsRoot: resumeRoot)
  try FileManager.default.createDirectory(at: partURL.deletingLastPathComponent(), withIntermediateDirectories: true)
  try mockModelPayload.prefix(1_500).write(to: partURL)
  try redesignExpect(ModelDownloader.partialDownloadBytes(for: testArtifact, modelsRoot: resumeRoot) == 1_500, "Partial cache bytes reported")
  let resumed = try await ModelDownloader.downloadAndInstall(
    artifact: testArtifact,
    source: ModelDownloadSourceConfig(mirror: .huggingFace, customBaseURL: ""),
    modelsRoot: resumeRoot,
    configuration: sessionConfig
  )
  try redesignExpect(resumed.artifact == testArtifact, "HTTP 206 Range resume installs valid verified model")
  try redesignExpect(ModelDownloader.partialDownloadBytes(for: testArtifact, modelsRoot: resumeRoot) == 0, "Part file moved away after install")

  // Tampered payload rejected by SHA-256 and cleaned up.
  let tamperedArtifact = QwenModelArtifact(
    profile: .senseVoiceSmall,
    filename: "tampered.gguf",
    size: mockModelPayload.count,
    sha256: mockModelSHA256,
    variantLabel: "Q4_K",
    huggingFaceRepo: "cstr/sensevoice-small-GGUF"
  )
  var caughtChecksumError = false
  do {
    _ = try await ModelDownloader.downloadAndInstall(
      artifact: tamperedArtifact,
      source: ModelDownloadSourceConfig(mirror: .hfMirror, customBaseURL: ""),
      modelsRoot: resumeRoot,
      configuration: sessionConfig
    )
  } catch ModelDownloadError.checksumMismatch {
    caughtChecksumError = true
  }
  try redesignExpect(caughtChecksumError, "Tampered model triggers checksumMismatch")
  try redesignExpect(ModelDownloader.partialDownloadBytes(for: tamperedArtifact, modelsRoot: resumeRoot) == 0, "Tampered partial cache deleted")

  // Truncated / size mismatch rejected.
  let truncatedArtifact = QwenModelArtifact(
    profile: .senseVoiceSmall,
    filename: "truncated.gguf",
    size: mockModelPayload.count,
    sha256: mockModelSHA256,
    variantLabel: "Q4_K",
    huggingFaceRepo: "cstr/sensevoice-small-GGUF"
  )
  var caughtSizeMismatch = false
  do {
    _ = try await ModelDownloader.downloadAndInstall(
      artifact: truncatedArtifact,
      source: ModelDownloadSourceConfig(mirror: .hfMirror, customBaseURL: ""),
      modelsRoot: resumeRoot,
      configuration: sessionConfig
    )
  } catch ModelDownloadError.sizeMismatch {
    caughtSizeMismatch = true
  }
  try redesignExpect(caughtSizeMismatch, "Size mismatch rejected before install")

  // HTTP 404 error propagation.
  let missingArtifact = QwenModelArtifact(
    profile: .senseVoiceSmall,
    filename: "not-found.gguf",
    size: mockModelPayload.count,
    sha256: mockModelSHA256,
    variantLabel: "Q4_K",
    huggingFaceRepo: "cstr/sensevoice-small-GGUF"
  )
  var caught404 = false
  do {
    _ = try await ModelDownloader.downloadAndInstall(
      artifact: missingArtifact,
      source: ModelDownloadSourceConfig(mirror: .hfMirror, customBaseURL: ""),
      modelsRoot: resumeRoot,
      configuration: sessionConfig
    )
  } catch ModelDownloadError.httpError(404) {
    caught404 = true
  }
  try redesignExpect(caught404, "HTTP 404 error reported cleanly")

  // Cancellation mid-stream cancels promptly.
  let hangArtifact = QwenModelArtifact(
    profile: .senseVoiceSmall,
    filename: "hang.gguf",
    size: mockModelPayload.count,
    sha256: mockModelSHA256,
    variantLabel: "Q4_K",
    huggingFaceRepo: "cstr/sensevoice-small-GGUF"
  )
  let cancelTask = Task {
    try await ModelDownloader.downloadAndInstall(
      artifact: hangArtifact,
      source: ModelDownloadSourceConfig(mirror: .hfMirror, customBaseURL: ""),
      modelsRoot: resumeRoot,
      configuration: sessionConfig
    )
  }
  try await Task.sleep(nanoseconds: 120_000_000)
  cancelTask.cancel()
  var caughtCancel = false
  do {
    _ = try await cancelTask.value
  } catch is CancellationError {
    caughtCancel = true
  }
  try redesignExpect(caughtCancel, "Task cancellation terminates model download")
  ModelDownloader.cleanPartialDownload(for: hangArtifact, modelsRoot: resumeRoot)
  try redesignExpect(ModelDownloader.partialDownloadBytes(for: hangArtifact, modelsRoot: resumeRoot) == 0, "cleanPartialDownload removes cache")

  // 4. TeamDistributionConfig loading
  let teamRoot = tempDir.appendingPathComponent("team-app-support", isDirectory: true)
  try FileManager.default.createDirectory(at: teamRoot, withIntermediateDirectories: true)
  let teamJSON = """
  {
    "teamName": "平台研发团队",
    "defaultMirror": "custom",
    "customMirrorBaseURL": "https://mirror.corp.internal/linea-models",
    "defaultModelProfile": "qwen3-asr-1.7b"
  }
  """
  try Data(teamJSON.utf8).write(to: teamRoot.appendingPathComponent("team-config.json"))
  let loadedTeam = TeamDistributionConfig.loadDefault(appSupportRoot: teamRoot, bundleResourceURL: nil)
  try redesignExpect(loadedTeam?.teamName == "平台研发团队", "Team config teamName parsed")
  try redesignExpect(loadedTeam?.defaultMirror == .customTeam, "Team config mirror parsed")
  try redesignExpect(loadedTeam?.defaultModelProfile == "qwen3-asr-1.7b", "Team config default profile parsed")

  // 5. Personal vocabulary CRUD
  let vocabURL = tempDir.appendingPathComponent("personal-vocabulary.json")
  var vocab = try upsertPersonalVocabularyEntry(canonical: "ShionType", aliases: ["希恩泰普"], to: vocabURL)
  try redesignExpect(vocab.count == 1 && vocab[0].canonical == "ShionType" && vocab[0].aliases == ["希恩泰普"], "Upsert new personal vocab term")
  vocab = try upsertPersonalVocabularyEntry(canonical: "LineaLite", aliases: ["丽尼亚"], replacingPreviousCanonical: "ShionType", to: vocabURL)
  try redesignExpect(vocab.count == 1 && vocab[0].canonical == "LineaLite", "Rename personal vocab entry cleanly")
  vocab = try deletePersonalVocabularyEntry(canonical: "LineaLite", from: vocabURL)
  try redesignExpect(vocab.isEmpty, "Delete personal vocab entry")

  // 6. Quick phrases persistence & expansion
  let phrasesURL = tempDir.appendingPathComponent("quick-phrases.json")
  var phrases = try upsertQuickPhrase(trigger: "公司邮箱", expansion: "team@company.com", to: phrasesURL)
  try redesignExpect(phrases.count == 1, "Saved quick phrase")
  try redesignExpect(applyQuickPhrase(to: "公司邮箱。", phrases: phrases) == "team@company.com", "Expands quick phrase ignoring trailing punctuation")
  try redesignExpect(applyQuickPhrase(to: "请发到公司邮箱", phrases: phrases) == nil, "Does not misfire inside longer sentences")
  phrases = try upsertQuickPhrase(id: phrases[0].id, trigger: "公司邮箱", expansion: "team@company.com", enabled: false, to: phrasesURL)
  try redesignExpect(applyQuickPhrase(to: "公司邮箱", phrases: phrases) == nil, "Disabled quick phrase does not expand")
  phrases = try deleteQuickPhrase(id: phrases[0].id, from: phrasesURL)
  try redesignExpect(phrases.isEmpty, "Deleted quick phrase")

  // 7. System prompt customization & LLM request wiring
  var overrides = SystemPromptOverrides.default
  try redesignExpect(!overrides.isCustomized(for: .polishZH) && overrides.customizedCount == 0, "Default overrides empty")
  overrides.setCustomPrompt("请帮我把口语整理得简洁清晰。", for: .polishZH)
  try redesignExpect(overrides.isCustomized(for: .polishZH) && overrides.customizedCount == 1, "Custom prompt tracked")
  let effectiveZH = overrides.effectivePrompt(for: .polishZH)
  try redesignExpect(effectiveZH.contains("请帮我把口语整理得简洁清晰") && effectiveZH.contains("{\"result\""), "Auto-appends JSON contract when omitted")

  let customLLMConfig = LLMCorrectionConfig(
    enabled: true,
    baseURL: "http://127.0.0.1:11434/v1",
    model: "qwen2.5:3b",
    timeoutSeconds: 4.0,
    sendWindowContext: false,
    mode: .oralPolish,
    customPrompts: overrides
  )
  let bodyData = try buildLLMCorrectionRequestBody(
    transcript: "那个就是说我们明天开会",
    context: .empty,
    glossary: [],
    config: customLLMConfig
  )
  let bodyJSON = String(decoding: bodyData, as: UTF8.self)
  try redesignExpect(bodyJSON.contains("请帮我把口语整理得简洁清晰"), "LLM request uses customized system prompt")

  overrides.setCustomPrompt(nil, for: .polishZH)
  try redesignExpect(!overrides.isCustomized(for: .polishZH), "Reset custom prompt back to built-in default")

  // 8. Ollama cold-load vs warm timing breakdown formatting
  let ollamaColdJSON = Data(#"{"load_duration": 1350000000, "prompt_eval_duration": 420000000, "eval_duration": 265000000}"#.utf8)
  let coldSummary = formatLLMConnectionTimingSummary(responseData: ollamaColdJSON, elapsedMs: 2145)
  try redesignExpect(coldSummary == "推理 685 ms · 含首次加载 1350 ms", "Ollama cold load splits inference vs model load time")
  let ollamaWarmJSON = Data(#"{"load_duration": 78000000, "prompt_eval_duration": 20000000, "eval_duration": 265000000}"#.utf8)
  let warmSummary = formatLLMConnectionTimingSummary(responseData: ollamaWarmJSON, elapsedMs: 370)
  try redesignExpect(warmSummary == "370 ms", "Ollama warm call shows concise total ms")
  let openAIJSON = Data(#"{"choices":[{"message":{"content":"ok"}}]}"#.utf8)
  try redesignExpect(formatLLMConnectionTimingSummary(responseData: openAIJSON, elapsedMs: 512) == "512 ms", "OpenAI response shows total ms")

  // 9. P0 data-safety & reliability regressions: corrupt store backup (no silent wipe), JSON prompt guard,
  // non-destructive model import, symlink preservation, and overlapping hotword prefix stripping.
  let corruptVocabURL = tempDir.appendingPathComponent("corrupt-vocab.json")
  try Data("{broken json".utf8).write(to: corruptVocabURL)
  do {
    _ = try upsertPersonalVocabularyEntry(canonical: "KeepSafe", aliases: [], to: corruptVocabURL)
    throw RedesignRegressionFailure(description: "Corrupt vocabulary file should throw instead of wiping")
  } catch is PersonalVocabularyError {
    let files = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
    try redesignExpect(files.contains(where: { $0.hasPrefix("corrupt-vocab-corrupt-") }), "Corrupt vocab backed up before error")
  }

  let corruptPhrasesURL = tempDir.appendingPathComponent("corrupt-phrases.json")
  try Data("{broken json".utf8).write(to: corruptPhrasesURL)
  do {
    _ = try upsertQuickPhrase(trigger: "公司邮箱", expansion: "a@b.com", to: corruptPhrasesURL)
    throw RedesignRegressionFailure(description: "Corrupt quick phrases file should throw instead of wiping")
  } catch is QuickPhraseError {
    let files = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
    try redesignExpect(files.contains(where: { $0.hasPrefix("corrupt-phrases-corrupt-") }), "Corrupt quick phrases backed up before error")
  }

  let shortPhraseURL = tempDir.appendingPathComponent("short-phrases.json")
  do {
    _ = try upsertQuickPhrase(trigger: "a", expansion: "too short", to: shortPhraseURL)
    throw RedesignRegressionFailure(description: "Single-char quick phrase trigger must be rejected")
  } catch is QuickPhraseError {}

  var resultOnlyOverrides = SystemPromptOverrides.default
  resultOnlyOverrides.setCustomPrompt("请返回处理后的 \"result\" 内容即可。", for: .polishZH)
  try redesignExpect(
    resultOnlyOverrides.effectivePrompt(for: .polishZH).contains("{\"result\""),
    "Prompt mentioning result without json must still append JSON contract"
  )

  let keepSourceRoot = tempDir.appendingPathComponent("keep-source-models", isDirectory: true)
  let sampleModelData = Data("mock-non-destructive-model-payload".utf8)
  let sampleModelDigest = SHA256.hash(data: sampleModelData).map { String(format: "%02x", $0) }.joined()
  let sampleArtifact = QwenModelArtifact(
    profile: .qwen0_6B,
    filename: "qwen3-asr-0.6b-q4_k.gguf",
    size: sampleModelData.count,
    sha256: sampleModelDigest,
    variantLabel: "Test"
  )
  let sourceModelFile = tempDir.appendingPathComponent("user-downloaded-model.gguf")
  try sampleModelData.write(to: sourceModelFile)
  _ = try installQwenModel(
    from: sourceModelFile,
    expectedProfile: .qwen0_6B,
    modelsRoot: keepSourceRoot,
    catalog: [sampleArtifact],
    removeSource: false
  )
  try redesignExpect(FileManager.default.fileExists(atPath: sourceModelFile.path), "Non-destructive import preserves user source file")

  let symlinkSource = tempDir.appendingPathComponent("symlink-model.gguf")
  try FileManager.default.createSymbolicLink(at: symlinkSource, withDestinationURL: sourceModelFile)
  let symlinkRoot = tempDir.appendingPathComponent("symlink-models", isDirectory: true)
  _ = try installQwenModel(
    from: symlinkSource,
    expectedProfile: .qwen0_6B,
    modelsRoot: symlinkRoot,
    catalog: [sampleArtifact],
    removeSource: true
  )
  try redesignExpect(FileManager.default.fileExists(atPath: sourceModelFile.path), "Symlink import must never delete target file")

  try redesignExpect(
    stripEchoedHotwords(
      from: "The following words may appear in the audio: dev, develop。今天发布新版本",
      hotwords: ["dev", "develop"]
    ) == "今天发布新版本",
    "Longest-first hotword stripping avoids leaving suffix fragments"
  )
  try redesignExpect(
    stripEchoedHotwords(from: "以下是普通话的句子。测试通过", hotwords: []) == "测试通过",
    "Whisper initial prompt echo stripped even when hotwords are empty"
  )

  // 10. Phase 2 regressions: hardware-tier model recommendation, relaxed dictation pause chunker, and LLM punctuation style instruction.
  let rec36 = recommendedASRProfile(physicalMemoryBytes: 36 * 1_073_741_824, isAppleSilicon: true)
  try redesignExpect(rec36.profile == .qwen1_7B && rec36.memoryGB == 36, "36 GB Apple Silicon recommends 1.7B")
  let rec16 = recommendedASRProfile(physicalMemoryBytes: 16 * 1_073_741_824, isAppleSilicon: true)
  try redesignExpect(rec16.profile == .qwen0_6B && rec16.memoryGB == 16, "16 GB Apple Silicon recommends 0.6B")
  let recIntel = recommendedASRProfile(physicalMemoryBytes: 16 * 1_073_741_824, isAppleSilicon: false)
  try redesignExpect(recIntel.profile == .senseVoiceSmall, "Intel Mac recommends SenseVoice-Small")

  var relaxedChunker = LivePauseChunker(configuration: .relaxedDictation)
  var briefThinkingPause = [Float](repeating: 0.001, count: 16_000 * 8)
  for i in 0..<(16_000 * 5) { briefThinkingPause[i] = 0.25 * Float(sin(Double(i) * 0.13)) }
  for i in Int(16_000 * 5.6)..<(16_000 * 8) { briefThinkingPause[i] = 0.25 * Float(sin(Double(i) * 0.17)) }
  try redesignExpect(
    relaxedChunker.consume(samples: briefThinkingPause).isEmpty,
    "Relaxed dictation chunker must not slice audio on a brief 0.6s mid-sentence thinking pause"
  )

  let spaceStyleBody = try buildLLMCorrectionRequestBody(
    transcript: "明天开会",
    context: .empty,
    glossary: [],
    config: customLLMConfig,
    punctuationStyle: .spaceOnPause
  )
  try redesignExpect(
    String(decoding: spaceStyleBody, as: UTF8.self).contains("停顿用单个空格分隔"),
    "LLM request propagates spaceOnPause punctuation style"
  )
  let noneStyleBody = try buildLLMCorrectionRequestBody(
    transcript: "明天开会",
    context: .empty,
    glossary: [],
    config: customLLMConfig,
    punctuationStyle: .none
  )
  try redesignExpect(
    String(decoding: noneStyleBody, as: UTF8.self).contains("不要输出任何日常标点符号"),
    "LLM request propagates none punctuation style"
  )

  // 11. ModelDownloader auto-retry, alternate public mirror fallback, cancellation during backoff, and stale .part cleanup
  let retrySessionConfig = URLSessionConfiguration.ephemeral
  retrySessionConfig.protocolClasses = [RetryAndFallbackMockProtocol.self]

  // 11a. Transient HTTP 503 + networkConnectionLost preserves partial cache and recovers on same mirror with Range resume
  RetryAndFallbackMockProtocol.reset()
  let flakyRoot = tempDir.appendingPathComponent("models-flaky", isDirectory: true)
  let flakyArtifact = QwenModelArtifact(
    profile: .senseVoiceSmall,
    filename: "retry-flaky.gguf",
    size: mockModelPayload.count,
    sha256: mockModelSHA256,
    variantLabel: "Q4_K",
    huggingFaceRepo: "cstr/sensevoice-small-GGUF"
  )
  let flakyPartURL = ModelDownloader.partialDownloadURL(for: flakyArtifact, modelsRoot: flakyRoot)
  try FileManager.default.createDirectory(at: flakyPartURL.deletingLastPathComponent(), withIntermediateDirectories: true)
  try mockModelPayload.prefix(1_500).write(to: flakyPartURL)
  let flakyInstalled = try await ModelDownloader.downloadAndInstall(
    artifact: flakyArtifact,
    source: ModelDownloadSourceConfig(mirror: .hfMirror, customBaseURL: ""),
    modelsRoot: flakyRoot,
    configuration: retrySessionConfig,
    maxRetries: 2,
    retryBaseDelay: 0.01
  )
  try redesignExpect(FileManager.default.fileExists(atPath: flakyInstalled.modelURL.path), "Flaky download installs after retries")
  let flakyReqs = RetryAndFallbackMockProtocol.snapshotRequests()
  try redesignExpect(flakyReqs.count == 3, "Flaky download made 3 attempts (503 -> networkLost -> 206 resume), got \(flakyReqs.count)")
  try redesignExpect(flakyReqs.allSatisfy { $0.host == "hf-mirror.com" }, "Flaky download stayed on primary mirror")
  try redesignExpect(flakyReqs.allSatisfy { $0.range == "bytes=1500-" }, "Retries preserved partial cache and sent Range resume header: \(flakyReqs.map(\.range))")

  // 11b. Primary .hfMirror unreachable -> exhausts retries -> falls back to .huggingFace
  RetryAndFallbackMockProtocol.reset()
  let fallbackFromMirrorRoot = tempDir.appendingPathComponent("models-fallback-mirror", isDirectory: true)
  let fallbackFromMirrorArtifact = QwenModelArtifact(
    profile: .senseVoiceSmall,
    filename: "fallback-from-mirror.gguf",
    size: mockModelPayload.count,
    sha256: mockModelSHA256,
    variantLabel: "Q4_K",
    huggingFaceRepo: "cstr/sensevoice-small-GGUF"
  )
  let fallbackFromMirrorInstalled = try await ModelDownloader.downloadAndInstall(
    artifact: fallbackFromMirrorArtifact,
    source: ModelDownloadSourceConfig(mirror: .hfMirror, customBaseURL: ""),
    modelsRoot: fallbackFromMirrorRoot,
    configuration: retrySessionConfig,
    maxRetries: 2,
    retryBaseDelay: 0.01
  )
  try redesignExpect(FileManager.default.fileExists(atPath: fallbackFromMirrorInstalled.modelURL.path), "Fallback from hfMirror to huggingFace installed model")
  let mirrorFallbackReqs = RetryAndFallbackMockProtocol.snapshotRequests()
  try redesignExpect(
    mirrorFallbackReqs.map(\.host) == ["hf-mirror.com", "hf-mirror.com", "hf-mirror.com", "huggingface.co"],
    "Expected 3 attempts on hf-mirror.com then fallback to huggingface.co, got \(mirrorFallbackReqs.map(\.host))"
  )

  // 11c. Primary .huggingFace timedOut -> exhausts retries -> falls back to .hfMirror
  RetryAndFallbackMockProtocol.reset()
  let fallbackFromOfficialRoot = tempDir.appendingPathComponent("models-fallback-official", isDirectory: true)
  let fallbackFromOfficialArtifact = QwenModelArtifact(
    profile: .senseVoiceSmall,
    filename: "fallback-from-official.gguf",
    size: mockModelPayload.count,
    sha256: mockModelSHA256,
    variantLabel: "Q4_K",
    huggingFaceRepo: "cstr/sensevoice-small-GGUF"
  )
  let fallbackFromOfficialInstalled = try await ModelDownloader.downloadAndInstall(
    artifact: fallbackFromOfficialArtifact,
    source: ModelDownloadSourceConfig(mirror: .huggingFace, customBaseURL: ""),
    modelsRoot: fallbackFromOfficialRoot,
    configuration: retrySessionConfig,
    maxRetries: 2,
    retryBaseDelay: 0.01
  )
  try redesignExpect(FileManager.default.fileExists(atPath: fallbackFromOfficialInstalled.modelURL.path), "Fallback from huggingFace to hfMirror installed model")
  let officialFallbackReqs = RetryAndFallbackMockProtocol.snapshotRequests()
  try redesignExpect(
    officialFallbackReqs.map(\.host) == ["huggingface.co", "huggingface.co", "huggingface.co", "hf-mirror.com"],
    "Expected 3 attempts on huggingface.co then fallback to hf-mirror.com, got \(officialFallbackReqs.map(\.host))"
  )

  // 11d. .customTeam retries transiently but NEVER falls back to public mirrors
  RetryAndFallbackMockProtocol.reset()
  let customRoot = tempDir.appendingPathComponent("models-custom-503", isDirectory: true)
  let custom503Artifact = QwenModelArtifact(
    profile: .senseVoiceSmall,
    filename: "custom-503.gguf",
    size: mockModelPayload.count,
    sha256: mockModelSHA256,
    variantLabel: "Q4_K",
    huggingFaceRepo: "cstr/sensevoice-small-GGUF"
  )
  var caughtCustom503 = false
  do {
    _ = try await ModelDownloader.downloadAndInstall(
      artifact: custom503Artifact,
      source: ModelDownloadSourceConfig(mirror: .customTeam, customBaseURL: "https://models.company.internal/linea"),
      modelsRoot: customRoot,
      configuration: retrySessionConfig,
      maxRetries: 2,
      retryBaseDelay: 0.01
    )
  } catch ModelDownloadError.httpError(503) {
    caughtCustom503 = true
  }
  try redesignExpect(caughtCustom503, "Custom team mirror surfaces HTTP 503 after exhausting retries")
  let customReqs = RetryAndFallbackMockProtocol.snapshotRequests()
  try redesignExpect(
    customReqs.map(\.host) == ["models.company.internal", "models.company.internal", "models.company.internal"],
    "Custom team mirror must never fall back to public mirrors: \(customReqs.map(\.host))"
  )

  // 11e. Non-transient HTTP 404 fails immediately without retry or mirror fallback
  RetryAndFallbackMockProtocol.reset()
  let strict404Artifact = QwenModelArtifact(
    profile: .senseVoiceSmall,
    filename: "strict-404.gguf",
    size: mockModelPayload.count,
    sha256: mockModelSHA256,
    variantLabel: "Q4_K",
    huggingFaceRepo: "cstr/sensevoice-small-GGUF"
  )
  var caughtStrict404 = false
  do {
    _ = try await ModelDownloader.downloadAndInstall(
      artifact: strict404Artifact,
      source: ModelDownloadSourceConfig(mirror: .hfMirror, customBaseURL: ""),
      modelsRoot: customRoot,
      configuration: retrySessionConfig,
      maxRetries: 2,
      retryBaseDelay: 0.01
    )
  } catch ModelDownloadError.httpError(404) {
    caughtStrict404 = true
  }
  try redesignExpect(caughtStrict404, "HTTP 404 fails without retrying")
  try redesignExpect(RetryAndFallbackMockProtocol.snapshotRequests().count == 1, "HTTP 404 must make exactly 1 request")

  // 11f. Cancellation during exponential backoff exits promptly
  RetryAndFallbackMockProtocol.reset()
  let backoffArtifact = QwenModelArtifact(
    profile: .senseVoiceSmall,
    filename: "backoff-cancel.gguf",
    size: mockModelPayload.count,
    sha256: mockModelSHA256,
    variantLabel: "Q4_K",
    huggingFaceRepo: "cstr/sensevoice-small-GGUF"
  )
  let backoffStart = ProcessInfo.processInfo.systemUptime
  let backoffTask = Task {
    try await ModelDownloader.downloadAndInstall(
      artifact: backoffArtifact,
      source: ModelDownloadSourceConfig(mirror: .hfMirror, customBaseURL: ""),
      modelsRoot: customRoot,
      configuration: retrySessionConfig,
      maxRetries: 2,
      retryBaseDelay: 5.0
    )
  }
  try await Task.sleep(nanoseconds: 120_000_000)
  backoffTask.cancel()
  var caughtBackoffCancel = false
  do {
    _ = try await backoffTask.value
  } catch is CancellationError {
    caughtBackoffCancel = true
  }
  let backoffElapsed = ProcessInfo.processInfo.systemUptime - backoffStart
  try redesignExpect(caughtBackoffCancel && backoffElapsed < 1.5, "Cancellation during backoff exits promptly (\(backoffElapsed)s)")

  // 11g. Stale .part cleanup removes only regular .part files older than threshold, preserves fresh/non-part/symlink targets, and runs on downloadAndInstall
  let staleRoot = tempDir.appendingPathComponent("models-stale-cleanup", isDirectory: true)
  let staleDownloads = staleRoot.appendingPathComponent(".downloads", isDirectory: true)
  try FileManager.default.createDirectory(at: staleDownloads, withIntermediateDirectories: true)
  let refNow = Date(timeIntervalSince1970: 1_900_000_000)
  let stalePart = staleDownloads.appendingPathComponent("old-stale.part")
  let freshPart = staleDownloads.appendingPathComponent("recent-active.part")
  let nonPartFile = staleDownloads.appendingPathComponent("keep-me.gguf")
  let symlinkTarget = tempDir.appendingPathComponent("protected-target.txt")
  let symlinkPart = staleDownloads.appendingPathComponent("symlink.part")
  try Data("old".utf8).write(to: stalePart)
  try Data("fresh".utf8).write(to: freshPart)
  try Data("keep".utf8).write(to: nonPartFile)
  try Data("do-not-delete".utf8).write(to: symlinkTarget)
  try FileManager.default.createSymbolicLink(at: symlinkPart, withDestinationURL: symlinkTarget)
  try FileManager.default.setAttributes([.modificationDate: refNow.addingTimeInterval(-8 * 86_400)], ofItemAtPath: stalePart.path)
  try FileManager.default.setAttributes([.modificationDate: refNow.addingTimeInterval(-2 * 86_400)], ofItemAtPath: freshPart.path)
  try FileManager.default.setAttributes([.modificationDate: refNow.addingTimeInterval(-30 * 86_400)], ofItemAtPath: nonPartFile.path)

  let removedStale = ModelDownloader.cleanupStalePartialDownloads(in: staleRoot, olderThan: 7 * 86_400, now: refNow)
  try redesignExpect(removedStale == 1, "cleanupStalePartialDownloads removed exactly 1 stale .part file, got \(removedStale)")
  try redesignExpect(!FileManager.default.fileExists(atPath: stalePart.path), "8-day-old .part deleted")
  try redesignExpect(FileManager.default.fileExists(atPath: freshPart.path), "2-day-old .part preserved")
  try redesignExpect(FileManager.default.fileExists(atPath: nonPartFile.path), "30-day-old non-.part file preserved")
  try redesignExpect(FileManager.default.fileExists(atPath: symlinkTarget.path), "Symlink target preserved")

  // Best-effort cleanup at start of downloadAndInstall removes >7-day orphan .part files automatically
  let autoOrphanPart = staleDownloads.appendingPathComponent("orphan-auto.part")
  try Data("orphan".utf8).write(to: autoOrphanPart)
  try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-9 * 86_400)], ofItemAtPath: autoOrphanPart.path)
  _ = try await ModelDownloader.downloadAndInstall(
    artifact: testArtifact,
    source: ModelDownloadSourceConfig(mirror: .hfMirror, customBaseURL: ""),
    modelsRoot: staleRoot,
    configuration: sessionConfig
  )
  try redesignExpect(!FileManager.default.fileExists(atPath: autoOrphanPart.path), "downloadAndInstall auto-cleaned >7-day orphan .part file")

  // 12. PID file isolation via LINEA_QWEN_PID_FILE keeps test harnesses isolated from live app PID file
  let defaultPIDURL = resolvedQwenServerPIDFileURL(environment: [:])
  try redesignExpect(defaultPIDURL.lastPathComponent == "qwen-asr.pid", "Default PID file ends in qwen-asr.pid")
  try redesignExpect(defaultPIDURL.path.contains("/Linea Lite/"), "Default PID file resides under Linea Lite app support")
  let customPIDPath = tempDir.appendingPathComponent("isolated-test.pid").path
  let overriddenPIDURL = resolvedQwenServerPIDFileURL(environment: ["LINEA_QWEN_PID_FILE": "  \(customPIDPath) \n"])
  try redesignExpect(overriddenPIDURL.path == customPIDPath, "LINEA_QWEN_PID_FILE overrides and trims custom PID file path")
  let blankPIDURL = resolvedQwenServerPIDFileURL(environment: ["LINEA_QWEN_PID_FILE": "   \t\n  "])
  try redesignExpect(blankPIDURL == defaultPIDURL, "Whitespace-only LINEA_QWEN_PID_FILE falls back to default PID file")

  print("PASS: multi-engine ASR, model downloader & mirrors, quick phrases, vocab CRUD, custom system prompts, and PID isolation")
}
