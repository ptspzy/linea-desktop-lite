import CryptoKit
import Darwin
import Foundation
import Security

struct HardwareASRRecommendation: Equatable, Sendable {
  let profile: QwenModelProfile
  let chipLabel: String
  let memoryGB: Int
  let reason: String

  var summaryText: String {
    "\(chipLabel) · \(memoryGB) GB · 推荐 \(profile.displayName)"
  }
}

func recommendedASRProfile(
  physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
  isAppleSilicon: Bool = {
    #if arch(arm64)
    return true
    #else
    return false
    #endif
  }()
) -> HardwareASRRecommendation {
  let memoryGB = max(1, Int((Double(physicalMemoryBytes) / 1_073_741_824.0).rounded()))
  let chipLabel = isAppleSilicon ? "Apple Silicon" : "Intel Mac"
  if isAppleSilicon {
    if memoryGB >= 24 {
      return HardwareASRRecommendation(
        profile: .qwen1_7B,
        chipLabel: chipLabel,
        memoryGB: memoryGB,
        reason: "大内存 Apple Silicon 推荐 1.7B 旗舰精度，复杂长句与中英混说最稳"
      )
    }
    if memoryGB >= 8 {
      return HardwareASRRecommendation(
        profile: .qwen0_6B,
        chipLabel: chipLabel,
        memoryGB: memoryGB,
        reason: "均衡推荐 0.6B，响应约 130 ms 且兼顾中文研发词库准确率"
      )
    }
    return HardwareASRRecommendation(
      profile: .senseVoiceSmall,
      chipLabel: chipLabel,
      memoryGB: memoryGB,
      reason: "内存较紧凑，推荐超轻量 SenseVoice-Small"
    )
  }
  return HardwareASRRecommendation(
    profile: .senseVoiceSmall,
    chipLabel: chipLabel,
    memoryGB: memoryGB,
    reason: "Intel Mac 推荐轻量 SenseVoice-Small，毫秒级响应且低发热"
  )
}

enum QwenModelProfile: String, CaseIterable, Equatable, Hashable, Sendable {
  case senseVoiceSmall = "sensevoice-small"
  case whisperLargeV3Turbo = "whisper-large-v3-turbo"
  case qwen0_6B = "qwen3-asr-0.6b"
  case qwen1_7B = "qwen3-asr-1.7b"

  var displayName: String {
    switch self {
    case .senseVoiceSmall: "SenseVoice-Small"
    case .whisperLargeV3Turbo: "Whisper-Large-v3-Turbo"
    case .qwen0_6B: "Qwen3-ASR 0.6B"
    case .qwen1_7B: "Qwen3-ASR 1.7B"
    }
  }

  var shortLabel: String {
    switch self {
    case .senseVoiceSmall: "SenseVoice"
    case .whisperLargeV3Turbo: "Whisper"
    case .qwen0_6B: "0.6B"
    case .qwen1_7B: "1.7B"
    }
  }

  var roleTag: String {
    switch self {
    case .senseVoiceSmall: "默认轻量"
    case .whisperLargeV3Turbo: "GPU + 原生热词"
    case .qwen0_6B: "均衡推荐"
    case .qwen1_7B: "旗舰精度"
    }
  }

  var cardSubtitle: String {
    switch self {
    case .senseVoiceSmall: "超轻极速（约 129 MiB），毫秒级出字，低内存设备友好"
    case .whisperLargeV3Turbo: "多语通用（约 547 MiB），GPU 加速 + 提示词热词引导"
    case .qwen0_6B: "中英混说均衡（约 638 MiB），研发词库热词与标点俱佳"
    case .qwen1_7B: "旗舰高精度（约 1.50 GiB），复杂长句与专业术语最强"
    }
  }

  var crispBackendName: String {
    switch self {
    case .senseVoiceSmall: "sensevoice"
    case .whisperLargeV3Turbo: "whisper"
    case .qwen0_6B, .qwen1_7B: "qwen3"
    }
  }

  var supportsNativeHotwords: Bool {
    switch self {
    case .senseVoiceSmall: false
    case .whisperLargeV3Turbo, .qwen0_6B, .qwen1_7B: true
    }
  }

  var storageDirectoryName: String {
    switch self {
    case .senseVoiceSmall: "sensevoice-small"
    case .whisperLargeV3Turbo: "whisper-large-v3-turbo"
    // Keep the original directory name so existing 0.6B installs continue working without migration.
    case .qwen0_6B: "qwen3-asr-0.6b-q4-k"
    case .qwen1_7B: "qwen3-asr-1.7b"
    }
  }

  var recommendedFilename: String {
    switch self {
    case .senseVoiceSmall: "sensevoice-small-q4_k.gguf"
    case .whisperLargeV3Turbo: "ggml-large-v3-turbo-q5_0.bin"
    case .qwen0_6B: "qwen3-asr-0.6b-q4_k.gguf"
    case .qwen1_7B: "qwen3-asr-1.7b-q4_k.gguf"
    }
  }

  var approximateSizeLabel: String {
    switch self {
    case .senseVoiceSmall: "约 129 MiB"
    case .whisperLargeV3Turbo: "约 547 MiB"
    case .qwen0_6B: "约 638 MiB"
    case .qwen1_7B: "约 1.50 GiB"
    }
  }

  var artifacts: [QwenModelArtifact] {
    qwenModelCatalog.filter { $0.profile == self }
  }

  var downloadableArtifacts: [QwenModelArtifact] {
    artifacts.filter { !$0.isLegacy && !$0.huggingFaceRepo.isEmpty }
  }

  var defaultDownloadArtifact: QwenModelArtifact? {
    downloadableArtifacts.first
  }
}

struct QwenModelArtifact: Equatable, Hashable, Sendable {
  let profile: QwenModelProfile
  let filename: String
  let size: Int
  let sha256: String
  let variantLabel: String
  let huggingFaceRepo: String
  let huggingFaceRevision: String
  let isLegacy: Bool

  init(
    profile: QwenModelProfile,
    filename: String,
    size: Int,
    sha256: String,
    variantLabel: String,
    huggingFaceRepo: String = "",
    huggingFaceRevision: String = "main",
    isLegacy: Bool = false
  ) {
    self.profile = profile
    self.filename = filename
    self.size = size
    self.sha256 = sha256
    self.variantLabel = variantLabel
    self.huggingFaceRepo = huggingFaceRepo
    self.huggingFaceRevision = huggingFaceRevision
    self.isLegacy = isLegacy
  }

  var formattedSize: String {
    let bytes = Double(size)
    let gib = 1_073_741_824.0
    let mib = 1_048_576.0
    if bytes >= gib {
      return String(format: "%.2f GiB", bytes / gib)
    }
    return String(format: "%.0f MiB", bytes / mib)
  }
}

struct InstalledQwenModel: Equatable, Sendable {
  let artifact: QwenModelArtifact
  let modelURL: URL
  let receiptURL: URL

  var profile: QwenModelProfile { artifact.profile }
}

// Verified GGUF/GGML artifacts across SenseVoice, Whisper-Large-v3-Turbo, and Qwen3-ASR, ordered by preference per profile.
let qwenModelCatalog: [QwenModelArtifact] = [
  QwenModelArtifact(
    profile: .senseVoiceSmall,
    filename: "sensevoice-small-q4_k.gguf",
    size: 135_553_632,
    sha256: "8a41cfd32e6fd8f5ca330e2425e87bfbed128b42779b40dcc5d100040ec63cc9",
    variantLabel: "Q4_K",
    huggingFaceRepo: "cstr/sensevoice-small-GGUF"
  ),
  QwenModelArtifact(
    profile: .senseVoiceSmall,
    filename: "sensevoice-small-q8_0.gguf",
    size: 251_674_976,
    sha256: "6b84003db9da214c129bcdbb1c471d25b211775a905aecb253dd23aebf18b7f4",
    variantLabel: "Q8_0",
    huggingFaceRepo: "cstr/sensevoice-small-GGUF"
  ),
  QwenModelArtifact(
    profile: .whisperLargeV3Turbo,
    filename: "ggml-large-v3-turbo-q5_0.bin",
    size: 574_041_195,
    sha256: "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2",
    variantLabel: "Q5_0",
    huggingFaceRepo: "ggerganov/whisper.cpp"
  ),
  QwenModelArtifact(
    profile: .whisperLargeV3Turbo,
    filename: "ggml-large-v3-turbo-q8_0.bin",
    size: 874_188_075,
    sha256: "317eb69c11673c9de1e1f0d459b253999804ec71ac4c23c17ecf5fbe24e259a1",
    variantLabel: "Q8_0",
    huggingFaceRepo: "ggerganov/whisper.cpp"
  ),
  QwenModelArtifact(
    profile: .qwen0_6B,
    filename: "qwen3-asr-0.6b-q4_k.gguf",
    size: 669_367_968,
    sha256: "968e5695eaa8a6cafa2da1e080869072fdba8f3509c4b8dc1f489d519629bc91",
    variantLabel: "Q4_K",
    huggingFaceRepo: "cstr/qwen3-asr-0.6b-GGUF"
  ),
  QwenModelArtifact(
    profile: .qwen0_6B,
    filename: "qwen3-asr-0.6b-q4_k-imatrix.gguf",
    size: 669_367_968,
    sha256: "2f46312cca51dfdc5c65829199108c432d91183d0564148457b14c298e1ea1a7",
    variantLabel: "Q4_K imatrix",
    huggingFaceRepo: "cstr/qwen3-asr-0.6b-GGUF"
  ),
  QwenModelArtifact(
    profile: .qwen0_6B,
    filename: "qwen3-asr-0.6b-q8_0.gguf",
    size: 1_006_809_760,
    sha256: "f547589d5ca582e093b2d3312ad9ff13b609b43d413f972c0e92b823dde70a00",
    variantLabel: "Q8_0",
    huggingFaceRepo: "cstr/qwen3-asr-0.6b-GGUF"
  ),
  QwenModelArtifact(
    profile: .qwen0_6B,
    filename: "qwen3-asr-0.6b-q4_k.gguf",
    size: 631_026_336,
    sha256: "f63771c02dfa486d9399d41ab6ab8cd2d8ca24e077cd32130ea1f67f4fd8dade",
    variantLabel: "Q4_K (legacy)",
    isLegacy: true
  ),
  QwenModelArtifact(
    profile: .qwen1_7B,
    filename: "qwen3-asr-1.7b-q4_k.gguf",
    size: 1_607_208_832,
    sha256: "c63ddb13133829495c8317f5135b2b3a81dd5e4c5f9e3691f5e18c1b87ed8626",
    variantLabel: "Q4_K",
    huggingFaceRepo: "cstr/qwen3-asr-1.7b-GGUF"
  ),
  QwenModelArtifact(
    profile: .qwen1_7B,
    filename: "qwen3-asr-1.7b-q4_k-imatrix.gguf",
    size: 1_607_208_832,
    sha256: "361c9881dd8eaead03b4560798f91f69b3500694350a0f2ee6283026d21fb2a0",
    variantLabel: "Q4_K imatrix",
    huggingFaceRepo: "cstr/qwen3-asr-1.7b-GGUF"
  ),
  QwenModelArtifact(
    profile: .qwen1_7B,
    filename: "qwen3-asr-1.7b-q5_k.gguf",
    size: 1_744_867_200,
    sha256: "19cf933548253f5fa0f5ce029c816811e8c16478644e494767a49f64a94438ff",
    variantLabel: "Q5_K",
    huggingFaceRepo: "cstr/qwen3-asr-1.7b-GGUF"
  ),
  QwenModelArtifact(
    profile: .qwen1_7B,
    filename: "qwen3-asr-1.7b-q8_0.gguf",
    size: 2_506_723_200,
    sha256: "9851ab996591a2d0cb0efb216002764b509c86bd40c95e613d7b65b8e69c8a6e",
    variantLabel: "Q8_0",
    huggingFaceRepo: "cstr/qwen3-asr-1.7b-GGUF"
  ),
]

let defaultQwenModelsRootURL = FileManager.default
  .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
  .appendingPathComponent("Linea Lite/models", isDirectory: true)

enum QwenRecognitionLanguage: String, CaseIterable, Equatable, Sendable {
  case chinesePrimary = "zh"
  case autoDetect = "auto"

  var title: String {
    switch self {
    case .chinesePrimary: "中文为主（中英混说推荐）"
    case .autoDetect: "自动检测（多语种）"
    }
  }

  var shortTitle: String {
    switch self {
    case .chinesePrimary: "中文为主"
    case .autoDetect: "自动检测"
    }
  }
}

enum QwenIdlePolicy: Int, CaseIterable, Equatable, Sendable {
  case minutes5 = 300
  case minutes30 = 1_800
  case alwaysWarm = 0

  var timeout: TimeInterval? {
    rawValue > 0 ? TimeInterval(rawValue) : nil
  }

  var title: String {
    switch self {
    case .minutes5: "闲置 5 分钟后释放（默认）"
    case .minutes30: "闲置 30 分钟后释放"
    case .alwaysWarm: "始终常驻内存"
    }
  }

  var shortTitle: String {
    switch self {
    case .minutes5: "5 分钟"
    case .minutes30: "30 分钟"
    case .alwaysWarm: "始终常驻"
    }
  }
}

private let legacyQwenModelSHA256 = "f63771c02dfa486d9399d41ab6ab8cd2d8ca24e077cd32130ea1f67f4fd8dade"
private let legacyQwenModelSize = 631_026_336
private let qwenServer = QwenServer()

enum QwenModelStatus: Equatable {
  case missing
  case ready
}

enum QwenModelImportProgress: String, Sendable {
  case copying, verifying, installing, complete
}

struct QwenRuntimeConfiguration: Equatable, Sendable {
  enum Architecture: String, Sendable {
    case arm64, x86_64
  }

  let runtimeURL: URL
  let modelURL: URL
  var architecture: Architecture? = nil
  var backend: String = "qwen3"

  func command(arguments: [String]) -> (executableURL: URL, arguments: [String]) {
    guard let architecture else { return (runtimeURL, arguments) }
    return (URL(fileURLWithPath: "/usr/bin/arch"), ["-\(architecture.rawValue)", runtimeURL.path] + arguments)
  }
}

enum QwenRuntimeDiagnostic: Sendable {
  case serverReady(cold: Bool, seconds: TimeInterval)
  case retry(segment: Int, total: Int, reason: String)
  case silentSegmentSkipped(segment: Int, total: Int)
  case segmentCompleted(segment: Int, total: Int, attempts: Int, seconds: TimeInterval)
  case completed(seconds: TimeInterval)
}

private enum QwenRuntimeError: LocalizedError {
  case runtimeMissing
  case processFailed(String, Int32, String)
  case processTimedOut(String)
  case serverUnavailable
  case modelMissing(QwenModelProfile)
  case invalidModel
  case modelProfileMismatch(expected: QwenModelProfile, actual: QwenModelProfile)
  case emptyTranscript
  case unstableTranscript
  case incompleteTranscript(Int, Int, String)

  var errorDescription: String? {
    switch self {
    case .runtimeMissing:
      "Qwen ASR runtime is missing."
    case .processFailed(let name, let status, let details):
      details.isEmpty
        ? "\(name) failed with status \(status)."
        : "\(name) failed with status \(status): \(details)"
    case .processTimedOut(let name):
      "\(name) timed out."
    case .serverUnavailable:
      "Qwen ASR server is unavailable."
    case .modelMissing(let profile):
      "Choose the \(profile.displayName) model before dictating."
    case .invalidModel:
      "The selected Qwen ASR model did not pass verification."
    case .modelProfileMismatch(let expected, let actual):
      "Selected model is \(actual.displayName), not \(expected.displayName)."
    case .emptyTranscript:
      "Qwen ASR returned no speech."
    case .unstableTranscript:
      "Recognition became unstable. Please try again."
    case .incompleteTranscript(let segment, let total, let reason):
      "Recognition failed for segment \(segment) of \(total) after 2 attempts. No partial transcript was returned. \(reason)"
    }
  }
}

let qwenPromptHotwordLimit = 28

func qwenHotwordList(_ words: [String], maxTerms: Int = 64) -> String {
  var seen: Set<String> = []
  var selected: [String] = []
  var bytes = 0
  let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ._/-+#@"))
  for raw in words {
    let word = raw.trimmingCharacters(in: .whitespaces)
    guard (2...128).contains(word.count), word.rangeOfCharacter(from: allowed.inverted) == nil,
          !seen.contains(word.lowercased()) else { continue }
    let cost = word.utf8.count + (selected.isEmpty ? 0 : 2)
    guard bytes + cost <= 1_024, selected.count < maxTerms else { continue }
    selected.append(word)
    seen.insert(word.lowercased())
    bytes += cost
  }
  return selected.joined(separator: ", ")
}

func qwenPromptContext(_ words: [String]) -> String {
  qwenHotwordList(words, maxTerms: qwenPromptHotwordLimit)
}

func whisperInitialPrompt(
  hotwords: [String],
  language: QwenRecognitionLanguage = .chinesePrimary
) -> String {
  let words = qwenPromptContext(hotwords)
  switch language {
  case .chinesePrimary:
    if words.isEmpty {
      return "以下是普通话的句子。"
    }
    return "以下是普通话的句子。常用词：\(words)"
  case .autoDetect:
    return words
  }
}

func qwenCommandArguments(
  modelURL: URL, audioURL: URL,
  hotwords: [String] = defaultRecognitionHotwords,
  language: QwenRecognitionLanguage = .chinesePrimary,
  backend: String = "qwen3"
) -> [String] {
  switch backend {
  case "whisper":
    let prompt = whisperInitialPrompt(hotwords: hotwords, language: language)
    return [
      "--backend", "whisper", "-m", modelURL.path, "-f", audioURL.path,
      "-np", "-nt", "-l", language.rawValue,
    ] + (prompt.isEmpty ? [] : ["--prompt", prompt])
  case "sensevoice":
    return [
      "--backend", "sensevoice", "-m", modelURL.path, "-f", audioURL.path,
      "-np", "-nt", "-l", language.rawValue,
    ]
  default:
    let words = qwenPromptContext(hotwords)
    return [
      "--backend", backend, "-m", modelURL.path, "-f", audioURL.path,
      "-np", "-nt", "-l", language.rawValue, "--lid-backend", "off",
    ] + (words.isEmpty ? [] : ["--hotwords", words])
  }
}

func qwenServerArguments(
  modelURL: URL,
  port: Int,
  language: QwenRecognitionLanguage = .chinesePrimary,
  backend: String = "qwen3"
) -> [String] {
  var args = [
    "--server", "--host", "127.0.0.1", "--port", String(port),
    "--backend", backend, "-m", modelURL.path, "-np", "-nt",
    "-l", language.rawValue,
  ]
  if backend == "qwen3" {
    args += ["--lid-backend", "off"]
  }
  args += ["--ws-port", "-1", "--wyoming-port", "-1"]
  return args
}

// Strip verbatim hotword-prompt echoes (including CrispASR's system instruction prefix)
// that LLM decoders can emit on trailing noise.
func stripEchoedHotwords(from value: String, hotwords: [String]) -> String {
  var result = value
  // Strip Whisper initial prompt echoes on quiet audio ("以下是普通话的句子。常用词：...").
  if result.contains("以下是普通话的句子") || result.contains("以下是普通話的句子") {
    let whisperPrefix = #"(?:^|\s*)以下是普通[话話]的句子[。.,，]?\s*(?:常用[词詞]\s*[:：]\s*[^\n。！？!?]*)?[。.]?\s*"#
    result = removePromptEchoMatches(in: result, pattern: whisperPrefix)
  }

  let promptTerms = qwenHotwordList(hotwords, maxTerms: qwenPromptHotwordLimit)
    .components(separatedBy: ", ")
    .filter { !$0.isEmpty }
  guard !promptTerms.isEmpty else { return result.trimmingCharacters(in: .whitespacesAndNewlines) }

  let prefixLiteral = "The following words may appear in the audio"
  let hasPrefix = result.range(of: prefixLiteral, options: .caseInsensitive) != nil
  let minimumRun = promptTerms.count <= 8 ? min(4, promptTerms.count) : min(6, promptTerms.count)
  let tailRunThreshold = min(3, promptTerms.count)
  var sepCount = 0
  for scalar in result.unicodeScalars where scalar == "," || scalar == "\u{FF0C}" || scalar == "\u{3001}" {
    sepCount += 1
    if sepCount >= minimumRun - 1 { break }
  }
  let mayHaveTermRun = promptTerms.count >= 3 && minimumRun >= 3 && sepCount >= minimumRun - 1
  let mayHaveTailEcho = promptTerms.count >= 3 && tailRunThreshold >= 3 && sepCount >= tailRunThreshold - 1
  guard hasPrefix || mayHaveTermRun || mayHaveTailEcho else {
    return result.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  let prefixPattern = #"(?:The following words may appear in the audio\s*[:：]\s*)"#
  // Small default lists echo in 4+ terms; larger personal lists require 6+ consecutive terms in
  // exact prompt order so speaking 4-5 vocabulary terms aloud does not falsely wipe the transcript.
  let escapedTerms = promptTerms.map { NSRegularExpression.escapedPattern(for: $0) }
  if mayHaveTermRun {
    for start in 0...(escapedTerms.count - minimumRun) {
      guard result.range(of: promptTerms[start], options: .caseInsensitive) != nil else { continue }
      let run = escapedTerms[start...]
      let required = run.prefix(minimumRun).joined(separator: #"\s*[,，、]\s*"#)
      let optionalTail = run.dropFirst(minimumRun)
        .map { #"(?:\s*[,，、]\s*"# + $0 + #")?"# }
        .joined()
      let pattern = #"(?:^|[\s。！？!?.；;])"# + prefixPattern + "?" + required + optionalTail + #"\s*[.。!?！？,，;；]*"#
      result = removePromptEchoMatches(in: result, pattern: pattern)
    }
  }
  // Catch shorter 3+ term trailing hotword echoes strictly after sentence-ending punctuation at end of utterance.
  if mayHaveTailEcho, result.range(of: #"[。！？!?.；;]"#, options: .regularExpression) != nil {
    for start in 0...(escapedTerms.count - tailRunThreshold) {
      guard result.range(of: promptTerms[start], options: .caseInsensitive) != nil else { continue }
      let run = escapedTerms[start...]
      let required = run.prefix(tailRunThreshold).joined(separator: #"\s*[,，、]\s*"#)
      let optionalTail = run.dropFirst(tailRunThreshold)
        .map { #"(?:\s*[,，、]\s*"# + $0 + #")?"# }
        .joined()
      let pattern = #"[。！？!?.；;]\s*"# + prefixPattern + "?" + required + optionalTail + #"\s*[.。!?！？,，;；]*$"#
      result = removePromptEchoMatches(in: result, pattern: pattern)
    }
  }
  // Also strip CrispASR's verbatim hotword wrapper even when followed by fewer than 3 terms or nothing.
  if result.range(of: prefixLiteral, options: .caseInsensitive) != nil {
    // Sort by descending length so "develop" matches before "dev" (prevents leaking "elop").
    let longestFirstTerms = promptTerms
      .sorted { $0.count > $1.count }
      .map { NSRegularExpression.escapedPattern(for: $0) }
    let anyListed = longestFirstTerms.joined(separator: "|")
    let wrappedPattern = #"(?:^|[\s。！？!?.；;])"# + prefixPattern
      + #"(?:"# + anyListed + #"(?:\s*[,，、]\s*(?:"# + anyListed + #"))*)?\s*[.。!?！？,，;；]*"#
    result = removePromptEchoMatches(in: result, pattern: wrappedPattern)
  }
  return result.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func removePromptEchoMatches(in value: String, pattern: String) -> String {
  guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
    return value
  }
  let range = NSRange(value.startIndex..<value.endIndex, in: value)
  let matches = regex.matches(in: value, range: range)
  guard !matches.isEmpty else { return value }
  var result = value
  for match in matches.reversed() {
    guard let swiftRange = Range(match.range, in: result) else { continue }
    let matched = result[swiftRange]
    let leadingBoundary = matched.first.map { "。！？!?.；;".contains($0) } == true
    let removalStart = leadingBoundary ? result.index(after: swiftRange.lowerBound) : swiftRange.lowerBound
    result.replaceSubrange(removalStart..<swiftRange.upperBound, with: "")
  }
  return result
}

private let senseVoiceTagExpression = try! NSRegularExpression(pattern: #"<\|[^|<>]{1,24}\|>"#)
private let whisperBlankAudioExpression = try! NSRegularExpression(
  pattern: #"(?i)(?:\[\s*blank[_\s]?audio\s*\]|\(\s*blank[_\s]?audio\s*\)|\[\s*silence\s*\])"#
)

func cleanedQwenOutput(_ value: String) -> String {
  var sanitized = value
  if sanitized.contains("<|") {
    let range = NSRange(sanitized.startIndex..<sanitized.endIndex, in: sanitized)
    sanitized = senseVoiceTagExpression.stringByReplacingMatches(in: sanitized, range: range, withTemplate: "")
  }
  if sanitized.contains("[") || sanitized.contains("(") {
    let range = NSRange(sanitized.startIndex..<sanitized.endIndex, in: sanitized)
    sanitized = whisperBlankAudioExpression.stringByReplacingMatches(in: sanitized, range: range, withTemplate: "")
  }
  if sanitized.contains("```") { return sanitized.trimmingCharacters(in: .whitespacesAndNewlines) }
  return sanitized.replacingOccurrences(of: "\r\n", with: "\n")
    .components(separatedBy: "\n").map(cleanedTranscript)
    .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
}

func hasPathologicalRepetition(_ value: String) -> Bool {
  // Output cleanup trims the final word separator; include it when counting repeated phrases.
  let characters = Array(value + " ")
  guard characters.count >= 16 else { return false }

  for start in characters.indices {
    let remaining = characters.count - start
    let maximumUnitLength = min(48, remaining / 4)
    guard maximumUnitLength > 0 else { continue }
    for unitLength in 1...maximumUnitLength {
      let requiredRepeats: Int
      if unitLength == 1 {
        requiredRepeats = 20
      } else if unitLength <= 12 {
        requiredRepeats = 8
      } else {
        // Longer clauses (13..48 chars) are pathological when repeated >=4 times covering >50% of text.
        requiredRepeats = 4
      }
      guard start + unitLength * requiredRepeats <= characters.count else { continue }
      var repeats = 1
      var position = start + unitLength
      while position + unitLength <= characters.count,
            characters[start..<(start + unitLength)]
              .elementsEqual(characters[position..<(position + unitLength)]) {
        repeats += 1
        if repeats >= requiredRepeats {
          if unitLength <= 12 || repeats * unitLength * 2 > characters.count {
            return true
          }
        }
        position += unitLength
      }
    }
  }
  return false
}

private func validatedQwenOutput(_ value: String) throws -> String {
  let text = cleanedQwenOutput(value)
  guard !text.isEmpty else { throw QwenRuntimeError.emptyTranscript }
  guard !hasPathologicalRepetition(text) else { throw QwenRuntimeError.unstableTranscript }
  return text
}

func finalizeQwenChunkedTranscript(parts: [String]) throws -> String {
  try validatedQwenOutput(mergedTranscriptParts(parts))
}

func qwenServerTranscript(_ value: String) throws -> String {
  guard let data = value.data(using: .utf8),
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
        let rawText = json["text"] as? String else {
    throw QwenRuntimeError.serverUnavailable
  }
  return try validatedQwenOutput(rawText)
}

func setQwenIdlePolicy(_ policy: QwenIdlePolicy) {
  qwenServer.setIdlePolicy(policy)
}

func prepareQwen(
  profile: QwenModelProfile = .qwen0_6B,
  diagnostics: ((QwenRuntimeDiagnostic) -> Void)? = nil
) {
  if let event = try? qwenServer.prepare(configuration: qwenRuntimeAndModel(profile: profile)) {
    diagnostics?(event)
  }
}

@discardableResult
func reloadQwen(
  profile: QwenModelProfile,
  diagnostics: ((QwenRuntimeDiagnostic) -> Void)? = nil
) throws -> QwenRuntimeDiagnostic {
  qwenServer.stop()
  let configuration = try qwenRuntimeAndModel(profile: profile)
  let event = try qwenServer.prepare(configuration: configuration)
  diagnostics?(event)
  return event
}

func isQwenServerRunning() -> Bool {
  qwenServer.isRunning
}

func stopQwen() {
  qwenServer.stop()
}

/// Immediately cancels in-flight HTTP requests and terminates the tracked child server without blocking on `queue.sync`.
func beginQwenShutdown() {
  qwenServer.beginShutdown()
}

/// Reaps any orphaned `qwen-asr` child process left behind by a prior crash or `SIGKILL`.
func reapOrphanedQwenServer() {
  qwenServer.reapOrphanedServerFromPIDFile()
}

@discardableResult
func removeInstalledQwenModel(
  for profile: QwenModelProfile,
  modelsRoot: URL = defaultQwenModelsRootURL
) throws -> Bool {
  let profileRoot = modelsRoot
    .resolvingSymlinksInPath()
    .standardizedFileURL
    .appendingPathComponent(profile.storageDirectoryName, isDirectory: true)
  guard FileManager.default.fileExists(atPath: profileRoot.path) else { return false }
  try FileManager.default.removeItem(at: profileRoot)
  return true
}

func installedQwenModel(
  for profile: QwenModelProfile,
  modelsRoot: URL = defaultQwenModelsRootURL,
  catalog: [QwenModelArtifact] = qwenModelCatalog
) -> InstalledQwenModel? {
  for artifact in catalog where artifact.profile == profile {
    let locations = qwenModelLocations(for: artifact, modelsRoot: modelsRoot)
    if validModel(
      at: locations.modelURL,
      receiptURL: locations.receiptURL,
      expectedSize: artifact.size,
      expectedSHA256: artifact.sha256
    ) {
      return InstalledQwenModel(
        artifact: artifact,
        modelURL: locations.modelURL,
        receiptURL: locations.receiptURL
      )
    }
  }
  return nil
}

func installedQwenModels(
  modelsRoot: URL = defaultQwenModelsRootURL,
  catalog: [QwenModelArtifact] = qwenModelCatalog
) -> [InstalledQwenModel] {
  QwenModelProfile.allCases.compactMap {
    installedQwenModel(for: $0, modelsRoot: modelsRoot, catalog: catalog)
  }
}

func resolvedQwenModelProfile(
  preferred: QwenModelProfile?,
  modelsRoot: URL = defaultQwenModelsRootURL,
  catalog: [QwenModelArtifact] = qwenModelCatalog
) -> QwenModelProfile {
  if let preferred, installedQwenModel(for: preferred, modelsRoot: modelsRoot, catalog: catalog) != nil {
    return preferred
  }
  if let installed = installedQwenModels(modelsRoot: modelsRoot, catalog: catalog).first {
    return installed.profile
  }
  return preferred ?? .qwen0_6B
}

func currentQwenModelStatus(
  for profile: QwenModelProfile = .qwen0_6B,
  modelsRoot: URL = defaultQwenModelsRootURL,
  catalog: [QwenModelArtifact] = qwenModelCatalog
) -> QwenModelStatus {
  installedQwenModel(for: profile, modelsRoot: modelsRoot, catalog: catalog) != nil ? .ready : .missing
}

func installedQwenModelURL(
  for profile: QwenModelProfile = .qwen0_6B,
  modelsRoot: URL = defaultQwenModelsRootURL,
  catalog: [QwenModelArtifact] = qwenModelCatalog
) -> URL? {
  installedQwenModel(for: profile, modelsRoot: modelsRoot, catalog: catalog)?.modelURL
}

@discardableResult
func installQwenModel(
  from rawSourceURL: URL,
  expectedProfile: QwenModelProfile? = nil,
  modelsRoot: URL = defaultQwenModelsRootURL,
  catalog: [QwenModelArtifact] = qwenModelCatalog,
  removeSource: Bool = true,
  progress: ((QwenModelImportProgress) -> Void)? = nil
) throws -> InstalledQwenModel {
  let fileManager = FileManager.default
  let rawIsSymlink = (try? rawSourceURL.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
  let sourceURL = rawSourceURL.resolvingSymlinksInPath().standardizedFileURL
  guard let values = try? sourceURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
        values.isRegularFile == true,
        let fileSize = values.fileSize else {
    throw QwenRuntimeError.invalidModel
  }
  let sizeMatches = catalog.filter { $0.size == fileSize }
  guard !sizeMatches.isEmpty else {
    throw QwenRuntimeError.invalidModel
  }

  let rootURL = modelsRoot.resolvingSymlinksInPath().standardizedFileURL
  try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: true)
  let stagedURL = rootURL.appendingPathComponent(".model-\(UUID().uuidString).staged")
  defer { try? fileManager.removeItem(at: stagedURL) }

  progress?(.copying)
  try fileManager.copyItem(at: sourceURL, to: stagedURL)
  progress?(.verifying)
  guard let digest = computeFileSHA256(at: stagedURL),
        let artifact = sizeMatches.first(where: { $0.sha256 == digest }) else {
    throw QwenRuntimeError.invalidModel
  }
  if let expectedProfile, artifact.profile != expectedProfile {
    throw QwenRuntimeError.modelProfileMismatch(expected: expectedProfile, actual: artifact.profile)
  }

  let locations = qwenModelLocations(for: artifact, modelsRoot: rootURL)
  let destinationURL = locations.modelURL.resolvingSymlinksInPath().standardizedFileURL
  let destinationDir = destinationURL.deletingLastPathComponent()
  try fileManager.createDirectory(at: destinationDir, withIntermediateDirectories: true)

  let stagedFile = try FileHandle(forWritingTo: stagedURL)
  defer { try? stagedFile.close() }
  try stagedFile.synchronize()
  progress?(.installing)
  // Same-volume POSIX rename replaces atomically, leaving any existing model intact on failure.
  guard rename(stagedURL.path, destinationURL.path) == 0 else {
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
  try? artifact.sha256.write(to: locations.receiptURL, atomically: true, encoding: .utf8)

  // Clean older sibling hashes for this profile only after atomic commit succeeds.
  let profileRoot = rootURL.appendingPathComponent(artifact.profile.storageDirectoryName, isDirectory: true)
  if let siblings = try? fileManager.contentsOfDirectory(at: profileRoot, includingPropertiesForKeys: nil) {
    for sibling in siblings where sibling.lastPathComponent != artifact.sha256 {
      try? fileManager.removeItem(at: sibling)
    }
  }
  // Never delete symlink targets or user-selected files when caller requests non-destructive copy import.
  if removeSource, !rawIsSymlink, sourceURL != destinationURL {
    try? fileManager.removeItem(at: rawSourceURL)
  }
  progress?(.complete)
  return InstalledQwenModel(
    artifact: artifact,
    modelURL: destinationURL,
    receiptURL: locations.receiptURL
  )
}

func buildQwenMultipartBody(
  wavData: Data,
  filename: String = "audio.wav",
  hotwords: [String],
  language: QwenRecognitionLanguage = .chinesePrimary,
  maxNewTokens: Int? = nil,
  boundary: String,
  backend: String = "qwen3"
) -> Data {
  let words = qwenPromptContext(hotwords)
  var body = Data(capacity: wavData.count + 512 + words.utf8.count)
  func appendString(_ string: String) {
    body.append(contentsOf: string.utf8)
  }
  func appendField(name: String, value: String) {
    appendString("--\(boundary)\r\n")
    appendString("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
    appendString("\(value)\r\n")
  }

  let safeFilename = filename.replacingOccurrences(of: "\"", with: "_")
    .replacingOccurrences(of: "\r", with: "")
    .replacingOccurrences(of: "\n", with: "")
  appendString("--\(boundary)\r\n")
  appendString("Content-Disposition: form-data; name=\"file\"; filename=\"\(safeFilename)\"\r\n")
  appendString("Content-Type: audio/wav\r\n\r\n")
  body.append(wavData)
  appendString("\r\n")

  appendField(name: "language", value: language.rawValue)
  switch backend {
  case "whisper":
    appendField(name: "response_format", value: "json")
    appendField(name: "no_timestamps", value: "true")
    appendField(name: "temperature", value: "0")
    let prompt = whisperInitialPrompt(hotwords: hotwords, language: language)
    if !prompt.isEmpty {
      appendField(name: "prompt", value: prompt)
    }
  case "sensevoice":
    appendField(name: "no_timestamps", value: "true")
    appendField(name: "punctuation", value: "true")
  default:
    appendField(name: "lid_backend", value: "off")
    appendField(name: "no_timestamps", value: "true")
    if !words.isEmpty {
      appendField(name: "hotwords", value: words)
    }
    if let maxNewTokens {
      appendField(name: "max_new_tokens", value: String(maxNewTokens))
    }
  }
  appendString("--\(boundary)--\r\n")
  return body
}

func qwenWAVDurationSeconds(_ wavData: Data) -> Double? {
  guard wavData.count >= 44 else { return nil }
  return wavData.withUnsafeBytes { raw -> Double? in
    guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return nil }
    guard base[0] == 0x52, base[1] == 0x49, base[2] == 0x46, base[3] == 0x46, // RIFF
          base[8] == 0x57, base[9] == 0x41, base[10] == 0x56, base[11] == 0x45 else { // WAVE
      return nil
    }
    func readLE32(_ offset: Int) -> UInt32 {
      UInt32(base[offset])
        | (UInt32(base[offset + 1]) << 8)
        | (UInt32(base[offset + 2]) << 16)
        | (UInt32(base[offset + 3]) << 24)
    }
    var byteRate: UInt32 = 0
    var dataSize: UInt32 = 0
    var pos = 12
    while pos + 8 <= wavData.count {
      let chunkSize = Int(readLE32(pos + 4))
      let body = pos + 8
      guard chunkSize >= 0, body + chunkSize <= wavData.count else { break }
      if base[pos] == 0x66, base[pos + 1] == 0x6D, base[pos + 2] == 0x74, base[pos + 3] == 0x20,
         chunkSize >= 16 { // "fmt "
        byteRate = readLE32(body + 8)
      } else if base[pos] == 0x64, base[pos + 1] == 0x61, base[pos + 2] == 0x74, base[pos + 3] == 0x61 { // "data"
        dataSize = UInt32(chunkSize)
        break
      }
      pos = body + chunkSize + (chunkSize & 1)
    }
    guard byteRate > 0, dataSize > 0 else { return nil }
    return Double(dataSize) / Double(byteRate)
  }
}

func recommendedQwenMaxNewTokens(audioDuration: TimeInterval, isChunk: Bool = false) -> Int {
  guard audioDuration.isFinite, audioDuration > 0 else { return 512 }
  if isChunk {
    return min(512, max(64, Int(ceil(audioDuration * 16.0)) + 24))
  }
  let ceiling = audioDuration > 35.0 ? 768 : 512
  return min(ceiling, max(80, Int(ceil(audioDuration * 18.0)) + 32))
}

func transcribeWithQwen(
  audioURL: URL,
  profile: QwenModelProfile = .qwen0_6B,
  runtime: QwenRuntimeConfiguration? = nil,
  hotwords: [String] = defaultRecognitionHotwords,
  language: QwenRecognitionLanguage = .chinesePrimary,
  diagnostics: ((QwenRuntimeDiagnostic) -> Void)? = nil
) throws -> String {
  try Task.checkCancellation()
  let configuration = try qwenRuntimeAndModel(profile: profile, override: runtime)
  let supportsHotwords = configuration.backend != "sensevoice"
  let hasHotwords = supportsHotwords && !qwenPromptContext(hotwords).isEmpty
  var retryWithoutHotwords = false
  return try transcribeRecognitionSegments(audioURL: audioURL, diagnostics: diagnostics) { url, attempt in
    if attempt == 0 {
      retryWithoutHotwords = false
      do {
        let raw = try qwenServer.transcribe(
          audioURL: url, configuration: configuration, hotwords: supportsHotwords ? hotwords : [],
          language: language, diagnostics: diagnostics
        )
        let stripped = supportsHotwords ? stripEchoedHotwords(from: raw, hotwords: hotwords) : raw
        if hasHotwords {
          let cleaned = cleanedQwenOutput(stripped)
          if cleaned.isEmpty || hasPathologicalRepetition(cleaned) {
            retryWithoutHotwords = true
          }
        }
        return stripped
      } catch QwenRuntimeError.emptyTranscript where hasHotwords {
        retryWithoutHotwords = true
        throw QwenRuntimeError.emptyTranscript
      } catch QwenRuntimeError.unstableTranscript where hasHotwords {
        retryWithoutHotwords = true
        throw QwenRuntimeError.unstableTranscript
      }
    }
    if retryWithoutHotwords {
      // Recover hotword-induced echo/instability on the already-warm server without killing it.
      let raw = try qwenServer.transcribe(
        audioURL: url, configuration: configuration, hotwords: [], language: language, diagnostics: diagnostics
      )
      return stripEchoedHotwords(from: raw, hotwords: [])
    }
    // One independent CLI attempt also recovers unstable responses from a live server.
    qwenServer.stop()
    let command = configuration.command(
      arguments: qwenCommandArguments(
        modelURL: configuration.modelURL, audioURL: url, hotwords: supportsHotwords ? hotwords : [],
        language: language, backend: configuration.backend
      )
    )
    let raw = try processOutput(executableURL: command.executableURL, arguments: command.arguments, timeout: 180)
    return supportsHotwords ? stripEchoedHotwords(from: raw, hotwords: hotwords) : raw
  }
}

/// Zero-disk happy-path recognition for a single in-memory 16 kHz mono PCM slice (used for live chunks and tails).
/// Returns `nil` when the slice contains only near-silence or produces no speech.
func transcribePCMChunkWithQwen(
  samples: [Float],
  sampleRate: Double = 16_000,
  profile: QwenModelProfile = .qwen0_6B,
  runtime: QwenRuntimeConfiguration? = nil,
  hotwords: [String] = defaultRecognitionHotwords,
  language: QwenRecognitionLanguage = .chinesePrimary,
  nearFieldSoftGate: Bool = false,
  referencePeakRMS: Double? = nil,
  diagnostics: ((QwenRuntimeDiagnostic) -> Void)? = nil
) throws -> String? {
  try Task.checkCancellation()
  guard let wavData = recognitionAudioTrimmedWAVData(
    from: samples,
    sampleRate: sampleRate,
    nearFieldSoftGate: nearFieldSoftGate,
    referencePeakRMS: referencePeakRMS
  ) else {
    return nil
  }
  let configuration = try qwenRuntimeAndModel(profile: profile, override: runtime)
  let supportsHotwords = configuration.backend != "sensevoice"
  let hasHotwords = supportsHotwords && !qwenPromptContext(hotwords).isEmpty
  let maxTokens = qwenWAVDurationSeconds(wavData).map { recommendedQwenMaxNewTokens(audioDuration: $0, isChunk: true) }

  func retryChunkWithoutHotwords() throws -> String? {
    try Task.checkCancellation()
    do {
      let raw = try qwenServer.transcribe(
        wavData: wavData, configuration: configuration, hotwords: [], language: language,
        maxNewTokens: maxTokens, diagnostics: diagnostics
      )
      let cleaned = cleanedQwenOutput(stripEchoedHotwords(from: raw, hotwords: []))
      guard !cleaned.isEmpty else { return nil }
      guard !hasPathologicalRepetition(cleaned) else { throw QwenRuntimeError.unstableTranscript }
      return cleaned
    } catch QwenRuntimeError.emptyTranscript {
      return nil
    }
  }

  let raw: String
  do {
    raw = try qwenServer.transcribe(
      wavData: wavData, configuration: configuration, hotwords: supportsHotwords ? hotwords : [],
      language: language, maxNewTokens: maxTokens, diagnostics: diagnostics
    )
  } catch QwenRuntimeError.emptyTranscript where hasHotwords {
    return try retryChunkWithoutHotwords()
  } catch QwenRuntimeError.emptyTranscript {
    return nil
  } catch QwenRuntimeError.unstableTranscript where hasHotwords {
    return try retryChunkWithoutHotwords()
  }
  let stripped = cleanedQwenOutput(supportsHotwords ? stripEchoedHotwords(from: raw, hotwords: hotwords) : raw)
  if stripped.isEmpty {
    if hasHotwords { return try retryChunkWithoutHotwords() }
    return nil
  }
  if hasPathologicalRepetition(stripped) {
    if hasHotwords { return try retryChunkWithoutHotwords() }
    throw QwenRuntimeError.unstableTranscript
  }
  return stripped
}

/// Zero-disk happy-path recognition for a full in-memory 16 kHz mono PCM recording.
/// Falls back to a temporary WAV only if a segment requires a CLI retry.
func transcribePCMWithQwen(
  samples: [Float],
  sampleRate: Double = 16_000,
  profile: QwenModelProfile = .qwen0_6B,
  runtime: QwenRuntimeConfiguration? = nil,
  hotwords: [String] = defaultRecognitionHotwords,
  language: QwenRecognitionLanguage = .chinesePrimary,
  nearFieldSoftGate: Bool = false,
  diagnostics: ((QwenRuntimeDiagnostic) -> Void)? = nil
) throws -> String {
  try Task.checkCancellation()
  let started = ProcessInfo.processInfo.systemUptime
  let configuration = try qwenRuntimeAndModel(profile: profile, override: runtime)
  let supportsHotwords = configuration.backend != "sensevoice"
  let hasHotwords = supportsHotwords && !qwenPromptContext(hotwords).isEmpty
  let processedSamples = nearFieldSoftGate
    ? applyNearFieldSoftGate(samples: samples[...], sampleRate: sampleRate)
    : samples
  let ranges = silenceAwareSegmentRanges(samples: processedSamples, sampleRate: sampleRate)
  var parts: [String] = []

  for (index, range) in ranges.enumerated() {
    try Task.checkCancellation()
    let segmentStarted = ProcessInfo.processInfo.systemUptime
    guard let wavData = recognitionAudioTrimmedWAVData(from: processedSamples[range], sampleRate: sampleRate) else {
      diagnostics?(.silentSegmentSkipped(segment: index + 1, total: ranges.count))
      continue
    }
    var retryWithoutHotwords = false
    for attempt in 0..<2 {
      do {
        try Task.checkCancellation()
        let text: String
        if attempt == 0 {
          do {
            let raw = try qwenServer.transcribe(
              wavData: wavData, configuration: configuration, hotwords: supportsHotwords ? hotwords : [],
              language: language, diagnostics: diagnostics
            )
            let stripped = supportsHotwords ? stripEchoedHotwords(from: raw, hotwords: hotwords) : raw
            text = try validatedQwenOutput(stripped)
          } catch QwenRuntimeError.emptyTranscript where hasHotwords {
            retryWithoutHotwords = true
            throw QwenRuntimeError.emptyTranscript
          } catch QwenRuntimeError.unstableTranscript where hasHotwords {
            retryWithoutHotwords = true
            throw QwenRuntimeError.unstableTranscript
          }
        } else if retryWithoutHotwords {
          let raw = try qwenServer.transcribe(
            wavData: wavData, configuration: configuration, hotwords: [], language: language, diagnostics: diagnostics
          )
          text = try validatedQwenOutput(stripEchoedHotwords(from: raw, hotwords: []))
        } else {
          qwenServer.stop()
          let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("linea-lite-retry-\(UUID().uuidString).wav")
          defer { try? FileManager.default.removeItem(at: tempURL) }
          try wavData.write(to: tempURL, options: .atomic)
          try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tempURL.path)
          let command = configuration.command(
            arguments: qwenCommandArguments(
              modelURL: configuration.modelURL, audioURL: tempURL, hotwords: supportsHotwords ? hotwords : [],
              language: language, backend: configuration.backend
            )
          )
          let raw = try processOutput(executableURL: command.executableURL, arguments: command.arguments, timeout: 180)
          text = try validatedQwenOutput(supportsHotwords ? stripEchoedHotwords(from: raw, hotwords: hotwords) : raw)
        }
        try Task.checkCancellation()
        parts.append(text)
        diagnostics?(.segmentCompleted(
          segment: index + 1, total: ranges.count, attempts: attempt + 1,
          seconds: ProcessInfo.processInfo.systemUptime - segmentStarted
        ))
        break
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        try Task.checkCancellation()
        guard attempt == 0 else {
          throw QwenRuntimeError.incompleteTranscript(index + 1, ranges.count, error.localizedDescription)
        }
        diagnostics?(.retry(segment: index + 1, total: ranges.count, reason: error.localizedDescription))
      }
    }
  }

  try Task.checkCancellation()
  let result = try validatedQwenOutput(mergedTranscriptParts(parts))
  diagnostics?(.completed(seconds: ProcessInfo.processInfo.systemUptime - started))
  return result
}

// Own only the generated segments; the original recording always belongs to the caller.
func transcribeRecognitionSegments(
  audioURL: URL,
  diagnostics: ((QwenRuntimeDiagnostic) -> Void)? = nil,
  transcribe: (URL, Int) throws -> String
) throws -> String {
  try Task.checkCancellation()
  let started = ProcessInfo.processInfo.systemUptime
  let audioURLs = try recognitionAudioSegments(at: audioURL)
  defer {
    for url in audioURLs where url != audioURL {
      try? FileManager.default.removeItem(at: url)
    }
  }
  var parts: [String] = []
  for (index, url) in audioURLs.enumerated() {
    try Task.checkCancellation()
    let segmentStarted = ProcessInfo.processInfo.systemUptime
    guard let inferenceURL = try recognitionAudioForInference(at: url) else {
      diagnostics?(.silentSegmentSkipped(segment: index + 1, total: audioURLs.count))
      continue
    }
    defer {
      if inferenceURL != url { try? FileManager.default.removeItem(at: inferenceURL) }
    }
    for attempt in 0..<2 {
      do {
        try Task.checkCancellation()
        let text = try validatedQwenOutput(transcribe(inferenceURL, attempt))
        try Task.checkCancellation()
        parts.append(text)
        diagnostics?(.segmentCompleted(
          segment: index + 1, total: audioURLs.count, attempts: attempt + 1,
          seconds: ProcessInfo.processInfo.systemUptime - segmentStarted
        ))
        break
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        try Task.checkCancellation()
        guard attempt == 0 else {
          throw QwenRuntimeError.incompleteTranscript(index + 1, audioURLs.count, error.localizedDescription)
        }
        diagnostics?(.retry(segment: index + 1, total: audioURLs.count, reason: error.localizedDescription))
      }
    }
  }
  try Task.checkCancellation()
  let result = try validatedQwenOutput(mergedTranscriptParts(parts))
  diagnostics?(.completed(seconds: ProcessInfo.processInfo.systemUptime - started))
  return result
}

private func qwenRuntimeAndModel(
  profile: QwenModelProfile = .qwen0_6B,
  override: QwenRuntimeConfiguration? = nil,
  modelsRoot: URL = defaultQwenModelsRootURL,
  catalog: [QwenModelArtifact] = qwenModelCatalog
) throws -> QwenRuntimeConfiguration {
  if let override {
    guard FileManager.default.isExecutableFile(atPath: override.runtimeURL.path) else {
      throw QwenRuntimeError.runtimeMissing
    }
    guard let artifact = verifiedQwenArtifact(at: override.modelURL, modelsRoot: modelsRoot, catalog: catalog) else {
      throw QwenRuntimeError.invalidModel
    }
    try Task.checkCancellation()
    var resolved = override
    if resolved.backend == "qwen3" && artifact.profile.crispBackendName != "qwen3" {
      resolved.backend = artifact.profile.crispBackendName
    }
    return resolved
  }
  guard let resourceURL = Bundle.main.resourceURL else {
    throw QwenRuntimeError.runtimeMissing
  }
  let runtimeURL = resourceURL.appendingPathComponent("bin/qwen-asr")
  guard FileManager.default.isExecutableFile(atPath: runtimeURL.path) else {
    throw QwenRuntimeError.runtimeMissing
  }
  return QwenRuntimeConfiguration(
    runtimeURL: runtimeURL,
    modelURL: try ensureQwenModel(for: profile, modelsRoot: modelsRoot, catalog: catalog),
    backend: profile.crispBackendName
  )
}

private final class SyncHTTPResponseBox: @unchecked Sendable {
  var data: Data?
  var statusCode: Int = 0
  var error: Error?
}

private func pickFreeLoopbackPort(fallback: Int) -> Int {
  let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
  guard fd >= 0 else { return fallback }
  defer { _ = Darwin.close(fd) }
  var addr = sockaddr_in()
  addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
  addr.sin_family = sa_family_t(AF_INET)
  addr.sin_port = 0
  addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
  let bound = withUnsafePointer(to: &addr) { ptr in
    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
      Darwin.bind(fd, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
    }
  }
  guard bound == 0 else { return fallback }
  var assigned = sockaddr_in()
  var assignedLen = socklen_t(MemoryLayout<sockaddr_in>.size)
  let named = withUnsafeMutablePointer(to: &assigned) { ptr in
    ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
      Darwin.getsockname(fd, sockPtr, &assignedLen)
    }
  }
  guard named == 0 else { return fallback }
  let chosen = Int(UInt16(bigEndian: assigned.sin_port))
  return chosen > 0 ? chosen : fallback
}

private func residentMemoryBytes(pid: Int32) -> UInt64? {
  guard pid > 0 else { return nil }
  var info = proc_taskinfo()
  let size = Int32(MemoryLayout<proc_taskinfo>.size)
  let result = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size)
  guard result == size else { return nil }
  return info.pti_resident_size
}

private func generateLoopbackBearerToken() -> String {
  var bytes = [UInt8](repeating: 0, count: 32)
  let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
  if status == errSecSuccess {
    return bytes.map { String(format: "%02x", $0) }.joined()
  }
  return UUID().uuidString.replacingOccurrences(of: "-", with: "")
    + UUID().uuidString.replacingOccurrences(of: "-", with: "")
}

func resolvedQwenServerPIDFileURL(
  environment: [String: String] = ProcessInfo.processInfo.environment
) -> URL {
  if let override = environment["LINEA_QWEN_PID_FILE"]?.trimmingCharacters(in: .whitespacesAndNewlines),
     !override.isEmpty {
    return URL(fileURLWithPath: override)
  }
  return FileManager.default
    .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Linea Lite/qwen-asr.pid")
}

private var qwenServerPIDFileURL: URL { resolvedQwenServerPIDFileURL() }

// Mutable process state is confined to queue; lightweight status mirrors live under stateLock
// so @MainActor UI checks and app shutdown never block behind in-flight ASR inference.
private final class QwenServer: @unchecked Sendable {
  private let queue = DispatchQueue(label: "com.linea.lite.qwen-server")
  private let stateLock = NSLock()
  private var cachedRunning = false
  private var shuttingDown = false
  private var trackedPID: Int32 = 0
  private var activeHTTPTasks: [UUID: URLSessionTask] = [:]

  private let fallbackPort = 30_000 + Int(getpid() % 10_000)
  private var port = 30_000 + Int(getpid() % 10_000)
  private var authToken = ""
  private let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.connectionProxyDictionary = [:]
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.httpMaximumConnectionsPerHost = 4
    config.waitsForConnectivity = false
    config.timeoutIntervalForRequest = 180
    config.timeoutIntervalForResource = 185
    return URLSession(configuration: config)
  }()
  private var process: Process?
  private var configuration: QwenRuntimeConfiguration?
  private var serverWarmedUp = false
  private var baselineRSSBytes: UInt64?
  private var overCeilingHits = 0
  private var pendingMemoryRecycle = false
  private var idleStopWorkItem: DispatchWorkItem?
  private var idlePolicy: QwenIdlePolicy = .minutes5

  deinit {
    stopLocked()
    session.invalidateAndCancel()
  }

  /// Non-blocking O(1) liveness check safe to call on `@MainActor`.
  var isRunning: Bool {
    stateLock.withLock {
      guard cachedRunning, trackedPID > 0 else { return false }
      return kill(trackedPID, 0) == 0
    }
  }

  /// Non-blocking emergency shutdown used by `applicationWillTerminate`: immediately cancels
  /// in-flight HTTP waits and terminates the tracked child server without blocking on `queue.sync`.
  func beginShutdown() {
    let (pid, tasks): (Int32, [URLSessionTask]) = stateLock.withLock {
      shuttingDown = true
      cachedRunning = false
      let p = trackedPID
      trackedPID = 0
      let t = Array(activeHTTPTasks.values)
      activeHTTPTasks.removeAll()
      return (p, t)
    }
    for task in tasks {
      task.cancel()
    }
    if pid > 0 {
      _ = kill(pid, SIGTERM)
      for _ in 0..<4 where kill(pid, 0) == 0 {
        Thread.sleep(forTimeInterval: 0.03)
      }
      if kill(pid, 0) == 0 {
        _ = kill(pid, SIGKILL)
      }
    }
    try? FileManager.default.removeItem(at: qwenServerPIDFileURL)
  }

  /// Reaps an orphaned `qwen-asr` process left behind if a previous Linea Lite process crashed or was `SIGKILL`ed.
  func reapOrphanedServerFromPIDFile() {
    guard let content = try? String(contentsOf: qwenServerPIDFileURL, encoding: .utf8) else { return }
    let lines = content.split(whereSeparator: \.isNewline).map(String.init)
    guard let first = lines.first, let pid = Int32(first), pid > 1, pid != getpid() else {
      try? FileManager.default.removeItem(at: qwenServerPIDFileURL)
      return
    }
    if kill(pid, 0) == 0 {
      var pathBuf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
      let pathLen = proc_pidpath(pid, &pathBuf, UInt32(pathBuf.count))
      let procPath: String = pathLen > 0 ? String(cString: pathBuf) : ""
      if procPath.hasSuffix("/qwen-asr") {
        _ = kill(pid, SIGTERM)
        for _ in 0..<4 where kill(pid, 0) == 0 {
          Thread.sleep(forTimeInterval: 0.03)
        }
        if kill(pid, 0) == 0 {
          _ = kill(pid, SIGKILL)
        }
      }
    }
    try? FileManager.default.removeItem(at: qwenServerPIDFileURL)
  }

  private func writePIDFileLocked(pid: Int32, executablePath: String) {
    let dir = qwenServerPIDFileURL.deletingLastPathComponent()
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let payload = "\(pid)\n\(executablePath)\n"
    try? payload.write(to: qwenServerPIDFileURL, atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: qwenServerPIDFileURL.path)
  }

  private func removePIDFileLocked() {
    try? FileManager.default.removeItem(at: qwenServerPIDFileURL)
  }

  func setIdlePolicy(_ policy: QwenIdlePolicy) {
    queue.sync {
      idlePolicy = policy
      if process != nil { scheduleStopLocked() }
    }
  }

  func prepare(configuration: QwenRuntimeConfiguration) throws -> QwenRuntimeDiagnostic {
    try queue.sync {
      try Task.checkCancellation()
      guard !stateLock.withLock({ shuttingDown }) else { throw CancellationError() }
      defer {
        if process != nil { scheduleStopLocked() }
      }
      if pendingMemoryRecycle { stopLocked() }
      let ready = try startIfNeeded(configuration: configuration, forceHealthCheck: !serverWarmedUp)
      if !serverWarmedUp {
        warmUpPipelinesLocked()
      }
      return ready
    }
  }

  func transcribe(
    audioURL: URL,
    configuration: QwenRuntimeConfiguration,
    hotwords: [String],
    language: QwenRecognitionLanguage,
    maxNewTokens: Int? = nil,
    diagnostics: ((QwenRuntimeDiagnostic) -> Void)?
  ) throws -> String {
    let wavData = try Data(contentsOf: audioURL)
    return try transcribe(
      wavData: wavData,
      filename: audioURL.lastPathComponent,
      configuration: configuration,
      hotwords: hotwords,
      language: language,
      maxNewTokens: maxNewTokens,
      diagnostics: diagnostics
    )
  }

  func transcribe(
    wavData: Data,
    filename: String = "audio.wav",
    configuration: QwenRuntimeConfiguration,
    hotwords: [String],
    language: QwenRecognitionLanguage,
    maxNewTokens: Int? = nil,
    diagnostics: ((QwenRuntimeDiagnostic) -> Void)?
  ) throws -> String {
    var ready: QwenRuntimeDiagnostic?
    // Invoke caller code outside the server queue so diagnostics cannot deadlock stop/prepare.
    defer { if let ready { diagnostics?(ready) } }
    let effectiveMaxNewTokens = maxNewTokens
      ?? qwenWAVDurationSeconds(wavData).map { recommendedQwenMaxNewTokens(audioDuration: $0, isChunk: false) }

    return try queue.sync {
      try Task.checkCancellation()
      guard !stateLock.withLock({ shuttingDown }) else { throw CancellationError() }
      defer {
        // Keep an already-healthy warm server alive on request cancellation so the next dictation stays fast.
        if process != nil { scheduleStopLocked() }
      }
      if pendingMemoryRecycle { stopLocked() }
      // Optimistically skip the pre-flight /health roundtrip when our server is already warm and running.
      let optimistic = (process?.isRunning == true && self.configuration == configuration && serverWarmedUp)
      ready = try startIfNeeded(configuration: configuration, forceHealthCheck: !optimistic)

      func executeOnce(closeConnection: Bool) throws -> String {
        let output = try postInferenceLocked(
          wavData: wavData, filename: filename, hotwords: hotwords, language: language,
          maxNewTokens: effectiveMaxNewTokens, backend: configuration.backend,
          timeout: 180, closeConnection: closeConnection
        )
        serverWarmedUp = true
        return try qwenServerTranscript(output)
      }

      do {
        let transcript = try executeOnce(closeConnection: false)
        recordServerMemoryHealthLocked()
        return transcript
      } catch is CancellationError {
        throw CancellationError()
      } catch let runtimeError as QwenRuntimeError {
        switch runtimeError {
        case .emptyTranscript, .unstableTranscript:
          // Healthy server returned a valid JSON payload; never double-run on the server.
          recordServerMemoryHealthLocked()
          throw runtimeError
        case .processFailed(_, let status, _) where (400..<500).contains(status):
          throw runtimeError
        case .processFailed, .processTimedOut, .serverUnavailable:
          // HTTP 5xx, hang/timeout, or malformed response: restart cleanly (health check alone may stay 200).
          try Task.checkCancellation()
          stopLocked()
          ready = try startIfNeeded(configuration: configuration, forceHealthCheck: true)
          let transcript = try executeOnce(closeConnection: false)
          recordServerMemoryHealthLocked()
          return transcript
        default:
          throw runtimeError
        }
      } catch let urlError as URLError where urlError.code == .timedOut {
        // URLRequest timeout on a deadlocked Metal decode must hard-restart the child server.
        try Task.checkCancellation()
        stopLocked()
        ready = try startIfNeeded(configuration: configuration, forceHealthCheck: true)
        let transcript = try executeOnce(closeConnection: false)
        recordServerMemoryHealthLocked()
        return transcript
      } catch {
        // Transport / socket drop (e.g. cpp-httplib 5s keep-alive expiry or child crash): recover once transparently.
        try Task.checkCancellation()
        let keepWarm = process?.isRunning == true && self.configuration == configuration && serverReady(expectedBackend: configuration.backend)
        if keepWarm {
          ready = .serverReady(cold: false, seconds: 0)
        } else {
          stopLocked()
          ready = try startIfNeeded(configuration: configuration, forceHealthCheck: true)
        }
        let transcript = try executeOnce(closeConnection: keepWarm)
        recordServerMemoryHealthLocked()
        return transcript
      }
    }
  }

  func stop() {
    queue.sync { stopLocked() }
  }

  private func startIfNeeded(
    configuration: QwenRuntimeConfiguration,
    forceHealthCheck: Bool
  ) throws -> QwenRuntimeDiagnostic {
    try Task.checkCancellation()
    guard !stateLock.withLock({ shuttingDown }) else { throw CancellationError() }
    let started = ProcessInfo.processInfo.systemUptime
    if let process, process.isRunning, self.configuration == configuration {
      if !forceHealthCheck || serverReady(expectedBackend: configuration.backend) {
        try Task.checkCancellation()
        return .serverReady(cold: false, seconds: ProcessInfo.processInfo.systemUptime - started)
      }
    }
    try Task.checkCancellation()
    stopLocked()

    let chosenPort = pickFreeLoopbackPort(fallback: fallbackPort)
    let token = generateLoopbackBearerToken()
    self.port = chosenPort
    self.authToken = token
    let process = Process()
    let command = configuration.command(
      arguments: qwenServerArguments(
        modelURL: configuration.modelURL, port: chosenPort, backend: configuration.backend
      )
    )
    process.executableURL = command.executableURL
    process.arguments = command.arguments
    var env = ProcessInfo.processInfo.environment
    let residencyKeepAlive = max(300, Int(idlePolicy.timeout ?? 1_800))
    env["GGML_METAL_RESIDENCY_KEEP_ALIVE_S"] = String(residencyKeepAlive)
    // Require per-launch bearer auth on all loopback endpoints (/inference, /load, /v1/models) to block localhost CSRF.
    env["CRISPASR_API_KEYS"] = token
    process.environment = env
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try Task.checkCancellation()
    guard !stateLock.withLock({ shuttingDown }) else { throw CancellationError() }
    try process.run()
    let pid = process.processIdentifier
    self.process = process
    self.configuration = configuration
    self.serverWarmedUp = false
    self.baselineRSSBytes = nil
    self.overCeilingHits = 0
    self.pendingMemoryRecycle = false
    stateLock.withLock {
      trackedPID = pid
      cachedRunning = true
    }
    writePIDFileLocked(pid: pid, executablePath: command.executableURL.path)
    var becameReady = false
    defer { if !becameReady { stopLocked() } }

    let deadline = ProcessInfo.processInfo.systemUptime + 60
    while ProcessInfo.processInfo.systemUptime < deadline {
      try Task.checkCancellation()
      guard !stateLock.withLock({ shuttingDown }) else { throw CancellationError() }
      if process.isRunning, serverReady(expectedBackend: configuration.backend), process.isRunning {
        try Task.checkCancellation()
        becameReady = true
        return .serverReady(cold: true, seconds: ProcessInfo.processInfo.systemUptime - started)
      }
      if !process.isRunning {
        let status = process.terminationStatus
        throw QwenRuntimeError.processFailed("ASR server startup (\(configuration.backend))", status, "Exited before becoming healthy.")
      }
      Thread.sleep(forTimeInterval: 0.03)
    }
    try Task.checkCancellation()
    throw QwenRuntimeError.processTimedOut("ASR server startup (60s limit)")
  }

  // Trigger tiny silent inferences so Metal pipelines finish compiling before dictation.
  private func warmUpPipelinesLocked() {
    guard process?.isRunning == true, let backend = configuration?.backend, !Task.isCancelled else { return }
    let shortWAV = encodePCM16WAV(samples: [Float](repeating: 0, count: 4_000), sampleRate: 16_000)
    guard (try? postInferenceLocked(
      wavData: shortWAV, filename: "warmup-short.wav", hotwords: [], language: .chinesePrimary,
      maxNewTokens: 2, backend: backend, timeout: 15, closeConnection: false
    )) != nil else { return }
    serverWarmedUp = true
    guard backend == "qwen3", process?.isRunning == true, !Task.isCancelled else {
      recordServerMemoryHealthLocked()
      return
    }
    let longWAV = encodePCM16WAV(samples: [Float](repeating: 0, count: 40_000), sampleRate: 16_000)
    _ = try? postInferenceLocked(
      wavData: longWAV, filename: "warmup-long.wav", hotwords: [], language: .chinesePrimary,
      maxNewTokens: 2, backend: backend, timeout: 15, closeConnection: false
    )
    recordServerMemoryHealthLocked()
  }

  private func recordServerMemoryHealthLocked() {
    guard let process, process.isRunning,
          let rss = residentMemoryBytes(pid: process.processIdentifier), rss > 0 else { return }
    guard let baseline = baselineRSSBytes else {
      baselineRSSBytes = rss
      overCeilingHits = 0
      return
    }
    let softCeiling = max(baseline + 1_536 * 1024 * 1024, 4_096 * 1024 * 1024)
    let hardCeiling = max(baseline + 2_560 * 1024 * 1024, 5_120 * 1024 * 1024)
    if rss >= hardCeiling {
      pendingMemoryRecycle = true
    } else if rss >= softCeiling {
      overCeilingHits += 1
      if overCeilingHits >= 2 { pendingMemoryRecycle = true }
    } else {
      overCeilingHits = 0
    }
    if pendingMemoryRecycle {
      queue.async { [weak self] in
        guard let self, self.pendingMemoryRecycle else { return }
        self.stopLocked()
      }
    }
  }

  private func serverReady(expectedBackend: String) -> Bool {
    guard let healthURL = URL(string: "http://127.0.0.1:\(port)/health") else { return false }
    var healthReq = URLRequest(url: healthURL, timeoutInterval: 0.5)
    healthReq.httpMethod = "GET"
    guard let (data, status) = try? performLoopbackHTTP(request: healthReq, timeout: 0.6),
          status == 200,
          let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          json["status"] as? String == "ok",
          json["backend"] as? String == expectedBackend else {
      return false
    }
    // Verify per-launch bearer auth on /v1/models so port collisions with another local server are rejected.
    guard !authToken.isEmpty, let modelsURL = URL(string: "http://127.0.0.1:\(port)/v1/models") else {
      return false
    }
    var authReq = URLRequest(url: modelsURL, timeoutInterval: 0.5)
    authReq.httpMethod = "GET"
    authReq.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
    guard let (_, authStatus) = try? performLoopbackHTTP(request: authReq, timeout: 0.6),
          authStatus == 200 else {
      return false
    }
    return true
  }

  private func postInferenceLocked(
    wavData: Data,
    filename: String,
    hotwords: [String],
    language: QwenRecognitionLanguage,
    maxNewTokens: Int?,
    backend: String,
    timeout: TimeInterval,
    closeConnection: Bool
  ) throws -> String {
    let endpointPath = backend == "whisper" ? "/v1/audio/transcriptions" : "/inference"
    guard let url = URL(string: "http://127.0.0.1:\(port)\(endpointPath)") else {
      throw QwenRuntimeError.serverUnavailable
    }
    let boundary = "LineaLiteBoundary\(UUID().uuidString.replacingOccurrences(of: "-", with: ""))"
    let body = buildQwenMultipartBody(
      wavData: wavData, filename: filename, hotwords: hotwords, language: language,
      maxNewTokens: maxNewTokens, boundary: boundary, backend: backend
    )
    var request = URLRequest(url: url, timeoutInterval: timeout)
    request.httpMethod = "POST"
    request.httpBody = body
    request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    request.setValue(closeConnection ? "close" : "keep-alive", forHTTPHeaderField: "Connection")
    if !authToken.isEmpty {
      request.setValue("Bearer \(authToken)", forHTTPHeaderField: "Authorization")
    }
    let (data, status) = try performLoopbackHTTP(request: request, timeout: timeout)
    guard (200..<300).contains(status) else {
      let details = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      throw QwenRuntimeError.processFailed("ASR HTTP (\(backend))", Int32(status), String(details.prefix(500)))
    }
    return String(decoding: data, as: UTF8.self)
  }

  private func performLoopbackHTTP(request: URLRequest, timeout: TimeInterval) throws -> (Data, Int) {
    try Task.checkCancellation()
    let semaphore = DispatchSemaphore(value: 0)
    let box = SyncHTTPResponseBox()
    let taskID = UUID()
    let task = session.dataTask(with: request) { [weak self] data, response, error in
      self?.stateLock.withLock {
        _ = self?.activeHTTPTasks.removeValue(forKey: taskID)
      }
      box.data = data
      box.statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
      box.error = error
      semaphore.signal()
    }
    let abortEarly = stateLock.withLock { () -> Bool in
      if shuttingDown { return true }
      activeHTTPTasks[taskID] = task
      return false
    }
    if abortEarly {
      throw CancellationError()
    }
    task.resume()
    defer {
      stateLock.withLock {
        _ = activeHTTPTasks.removeValue(forKey: taskID)
      }
    }

    let deadline = DispatchTime.now() + timeout
    while semaphore.wait(timeout: min(deadline, .now() + 0.005)) == .timedOut {
      if Task.isCancelled || stateLock.withLock({ shuttingDown }) {
        task.cancel()
        throw CancellationError()
      }
      if DispatchTime.now() >= deadline {
        task.cancel()
        throw QwenRuntimeError.processTimedOut("Qwen ASR HTTP")
      }
    }
    try Task.checkCancellation()
    if let error = box.error {
      throw error
    }
    return (box.data ?? Data(), box.statusCode)
  }

  private func stopLocked() {
    idleStopWorkItem?.cancel()
    idleStopWorkItem = nil
    serverWarmedUp = false
    baselineRSSBytes = nil
    overCeilingHits = 0
    pendingMemoryRecycle = false
    authToken = ""
    let runningProcess = process
    self.process = nil
    configuration = nil
    stateLock.withLock {
      cachedRunning = false
      trackedPID = 0
    }
    if let runningProcess {
      if runningProcess.isRunning {
        let pid = runningProcess.processIdentifier
        runningProcess.terminate()
        for _ in 0..<4 where runningProcess.isRunning {
          Thread.sleep(forTimeInterval: 0.04)
        }
        if runningProcess.isRunning { kill(pid, SIGKILL) }
      }
      runningProcess.waitUntilExit()
      session.reset {}
    }
    removePIDFileLocked()
  }

  private func scheduleStopLocked() {
    idleStopWorkItem?.cancel()
    idleStopWorkItem = nil
    guard let timeout = idlePolicy.timeout else { return }
    let workItem = DispatchWorkItem { [weak self] in self?.stopLocked() }
    idleStopWorkItem = workItem
    queue.asyncAfter(deadline: .now() + timeout, execute: workItem)
  }
}

func qwenInferenceArguments(
  audioURL: URL,
  port: Int,
  hotwords: [String],
  language: QwenRecognitionLanguage = .chinesePrimary
) -> [String] {
  [
    "--fail", "--silent", "--show-error", "--noproxy", "*",
    "--connect-timeout", "2", "--max-time", "180",
    "--form", qwenAudioFormArgument(audioURL),
    "--form", "language=\(language.rawValue)", "--form", "lid_backend=off",
    "--form", "no_timestamps=true",
    // Literal form data: never interpret vocabulary as curl file uploads.
    "--form-string", "hotwords=\(qwenPromptContext(hotwords))",
    "http://127.0.0.1:\(port)/inference",
  ]
}

func qwenAudioFormArgument(_ url: URL) -> String {
  let escaped = url.path.replacingOccurrences(of: "\\", with: "\\\\")
    .replacingOccurrences(of: "\"", with: "\\\"")
  return "file=@\"\(escaped)\""
}

private func ensureQwenModel(
  for profile: QwenModelProfile = .qwen0_6B,
  modelsRoot: URL = defaultQwenModelsRootURL,
  catalog: [QwenModelArtifact] = qwenModelCatalog
) throws -> URL {
  if let installed = installedQwenModel(for: profile, modelsRoot: modelsRoot, catalog: catalog) {
    try Task.checkCancellation()
    try? installed.artifact.sha256.write(to: installed.receiptURL, atomically: true, encoding: .utf8)
    return installed.modelURL
  }
  try Task.checkCancellation()
  for artifact in catalog where artifact.profile == profile {
    let locations = qwenModelLocations(for: artifact, modelsRoot: modelsRoot)
    if FileManager.default.fileExists(atPath: locations.modelURL.path) {
      throw QwenRuntimeError.invalidModel
    }
  }
  throw QwenRuntimeError.modelMissing(profile)
}

func verifiedQwenArtifact(
  at url: URL,
  modelsRoot: URL = defaultQwenModelsRootURL,
  catalog: [QwenModelArtifact] = qwenModelCatalog
) -> QwenModelArtifact? {
  guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
        values.isRegularFile == true,
        let fileSize = values.fileSize else { return nil }
  let candidates = catalog.filter { $0.size == fileSize }
  guard !candidates.isEmpty else { return nil }
  let resolvedURL = url.resolvingSymlinksInPath().standardizedFileURL
  for artifact in candidates {
    let locations = qwenModelLocations(for: artifact, modelsRoot: modelsRoot)
    if resolvedURL == locations.modelURL.resolvingSymlinksInPath().standardizedFileURL,
       (try? String(contentsOf: locations.receiptURL, encoding: .utf8)) == artifact.sha256 {
      return artifact
    }
  }
  guard let digest = computeFileSHA256(at: url),
        let matched = candidates.first(where: { $0.sha256 == digest }) else { return nil }
  let locations = qwenModelLocations(for: matched, modelsRoot: modelsRoot)
  if resolvedURL == locations.modelURL.resolvingSymlinksInPath().standardizedFileURL {
    try? matched.sha256.write(to: locations.receiptURL, atomically: true, encoding: .utf8)
  }
  return matched
}

func installVerifiedModel(
  from sourceURL: URL,
  to destinationURL: URL,
  receiptURL: URL,
  expectedSize: Int,
  expectedSHA256: String,
  progress: ((QwenModelImportProgress) -> Void)? = nil
) throws {
  let fileManager = FileManager.default
  let sourceURL = sourceURL.resolvingSymlinksInPath().standardizedFileURL
  let destinationURL = destinationURL.resolvingSymlinksInPath().standardizedFileURL
  let directory = destinationURL.deletingLastPathComponent()
  try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
  let stagedURL = directory.appendingPathComponent(".model-\(UUID().uuidString).staged")
  defer { try? fileManager.removeItem(at: stagedURL) }

  progress?(.copying)
  try fileManager.copyItem(at: sourceURL, to: stagedURL)
  progress?(.verifying)
  guard validModel(at: stagedURL, receiptURL: nil, expectedSize: expectedSize, expectedSHA256: expectedSHA256) else {
    throw QwenRuntimeError.invalidModel
  }
  let stagedFile = try FileHandle(forWritingTo: stagedURL)
  defer { try? stagedFile.close() }
  try stagedFile.synchronize()
  progress?(.installing)
  // Same-directory POSIX rename replaces atomically, leaving the old model intact on failure.
  guard rename(stagedURL.path, destinationURL.path) == 0 else {
    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
  }
  try? expectedSHA256.write(to: receiptURL, atomically: true, encoding: .utf8)
  if sourceURL != destinationURL {
    try? fileManager.removeItem(at: sourceURL)
  }
  progress?(.complete)
}

func qwenModelLocations(
  for artifact: QwenModelArtifact,
  modelsRoot: URL = defaultQwenModelsRootURL
) -> (modelURL: URL, receiptURL: URL) {
  let directory = modelsRoot
    .appendingPathComponent(artifact.profile.storageDirectoryName, isDirectory: true)
    .appendingPathComponent(artifact.sha256, isDirectory: true)
  return (
    directory.appendingPathComponent(artifact.filename),
    directory.appendingPathComponent("verified.sha256")
  )
}

private func computeFileSHA256(at url: URL) -> String? {
  guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
  defer { try? handle.close() }
  var hasher = SHA256()
  while let chunk = try? handle.read(upToCount: 4 * 1024 * 1024), !chunk.isEmpty {
    hasher.update(data: chunk)
  }
  return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

func validModel(
  at url: URL,
  receiptURL: URL?,
  expectedSize: Int = legacyQwenModelSize,
  expectedSHA256: String = legacyQwenModelSHA256
) -> Bool {
  guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
        values.isRegularFile == true,
        values.fileSize == expectedSize else { return false }
  if let receiptURL,
     (try? String(contentsOf: receiptURL, encoding: .utf8)) == expectedSHA256 {
    return true
  }
  guard computeFileSHA256(at: url) == expectedSHA256 else { return false }
  if let receiptURL {
    try? expectedSHA256.write(to: receiptURL, atomically: true, encoding: .utf8)
  }
  return true
}

func processOutput(
  executableURL: URL,
  arguments: [String],
  timeout: TimeInterval? = nil
) throws -> String {
  try Task.checkCancellation()
  let process = Process()
  let outputURL = FileManager.default.temporaryDirectory
    .appendingPathComponent("linea-lite-process-\(UUID().uuidString).log")
  let errorURL = outputURL.appendingPathExtension("stderr")
  var files: [FileHandle] = []
  defer {
    for file in files { try? file.close() }
    for url in [outputURL, errorURL] { try? FileManager.default.removeItem(at: url) }
  }
  for url in [outputURL, errorURL] {
    guard FileManager.default.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
      throw CocoaError(.fileWriteUnknown)
    }
    files.append(try FileHandle(forWritingTo: url))
  }
  let finished = DispatchSemaphore(value: 0)
  process.executableURL = executableURL
  process.arguments = arguments
  process.standardInput = FileHandle.nullDevice
  process.standardOutput = files[0]
  process.standardError = files[1]
  process.terminationHandler = { _ in finished.signal() }
  try Task.checkCancellation()
  try process.run()
  defer {
    if process.isRunning {
      process.terminate()
      if finished.wait(timeout: .now() + 1) == .timedOut, process.isRunning {
        kill(process.processIdentifier, SIGKILL)
        _ = finished.wait(timeout: .now() + 1)
      }
    }
  }
  let deadline = timeout.map { DispatchTime.now() + $0 } ?? .distantFuture
  while finished.wait(timeout: min(deadline, .now() + 0.05)) == .timedOut {
    try Task.checkCancellation()
    if DispatchTime.now() >= deadline {
      throw QwenRuntimeError.processTimedOut(executableURL.lastPathComponent)
    }
  }
  try Task.checkCancellation()
  for file in files { try? file.close() }
  files.removeAll()
  let data = try Data(contentsOf: outputURL)
  guard process.terminationStatus == 0 else {
    let details = String(decoding: data + (try Data(contentsOf: errorURL)), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    throw QwenRuntimeError.processFailed(
      executableURL.lastPathComponent,
      process.terminationStatus,
      String(details.prefix(500))
    )
  }
  return String(decoding: data, as: UTF8.self)
}
