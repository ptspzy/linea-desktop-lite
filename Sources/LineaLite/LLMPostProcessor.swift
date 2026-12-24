import Foundation
import Security

enum LLMProcessingMode: String, CaseIterable, Codable, Equatable, Sendable {
  case appAdaptive = "app_adaptive"
  case oralPolish = "oral_polish"
  case typoOnly = "typo_only"

  var title: String {
    switch self {
    case .appAdaptive: "智能自适应（推荐：终端单行 / IDE 保代码 / 聊天润色）"
    case .oralPolish: "口语润色 + 改口修正 + 智能排版"
    case .typoOnly: "仅纠错（保守，不改句式）"
    }
  }

  var shortTitle: String {
    switch self {
    case .appAdaptive: "自适应"
    case .oralPolish: "润色"
    case .typoOnly: "纠错"
    }
  }
}

enum EffectiveLLMStrategy: Equatable, Sendable {
  case typoOnly
  case terminalSingleLine
  case codeEditorPolish
  case oralPolish

  var isPolishStyle: Bool {
    self == .codeEditorPolish || self == .oralPolish
  }

  var allowsSelfCorrectionTrim: Bool {
    self != .typoOnly
  }

  var label: String {
    switch self {
    case .typoOnly: "typo"
    case .terminalSingleLine: "terminal"
    case .codeEditorPolish: "code"
    case .oralPolish: "polish"
    }
  }
}

func resolvedEffectiveLLMMode(
  configured: LLMProcessingMode,
  appName: String?,
  bundleIdentifier: String? = nil
) -> EffectiveLLMStrategy {
  if !paragraphFormattingAllowed(appName: appName, bundleIdentifier: bundleIdentifier) {
    return .terminalSingleLine
  }
  switch configured {
  case .typoOnly:
    return .typoOnly
  case .oralPolish:
    return .oralPolish
  case .appAdaptive:
    if isCodeEditorApp(appName: appName, bundleIdentifier: bundleIdentifier) {
      return .codeEditorPolish
    }
    return .oralPolish
  }
}

struct LLMCorrectionConfig: Codable, Equatable, Sendable {
  var enabled: Bool
  var baseURL: String
  var model: String
  var timeoutSeconds: TimeInterval
  var sendWindowContext: Bool
  var mode: LLMProcessingMode
  var customPrompts: SystemPromptOverrides

  static let defaultOllamaBaseURL = "http://127.0.0.1:11434/v1"
  static let defaultModel = "qwen2.5:3b"

  static let `default` = LLMCorrectionConfig(
    enabled: false,
    baseURL: defaultOllamaBaseURL,
    model: defaultModel,
    timeoutSeconds: 4.0,
    sendWindowContext: true,
    mode: .appAdaptive,
    customPrompts: .default
  )

  private enum CodingKeys: String, CodingKey {
    case enabled, baseURL, model, timeoutSeconds, sendWindowContext, mode, customPrompts
  }

  init(
    enabled: Bool,
    baseURL: String,
    model: String,
    timeoutSeconds: TimeInterval,
    sendWindowContext: Bool,
    mode: LLMProcessingMode = .appAdaptive,
    customPrompts: SystemPromptOverrides = .default
  ) {
    self.enabled = enabled
    self.baseURL = baseURL
    self.model = model
    self.timeoutSeconds = timeoutSeconds
    self.sendWindowContext = sendWindowContext
    self.mode = mode
    self.customPrompts = customPrompts
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    enabled = try container.decode(Bool.self, forKey: .enabled)
    baseURL = try container.decode(String.self, forKey: .baseURL)
    model = try container.decode(String.self, forKey: .model)
    timeoutSeconds = try container.decode(TimeInterval.self, forKey: .timeoutSeconds)
    sendWindowContext = try container.decode(Bool.self, forKey: .sendWindowContext)
    mode = try container.decodeIfPresent(LLMProcessingMode.self, forKey: .mode) ?? .appAdaptive
    customPrompts = try container.decodeIfPresent(SystemPromptOverrides.self, forKey: .customPrompts) ?? .default
  }

  var clampedTimeout: TimeInterval {
    min(max(timeoutSeconds, 1.0), 10.0)
  }

  func effectiveTimeout(forTranscriptLength length: Int) -> TimeInterval {
    let dynamicFloor = min(10.0, 2.5 + Double(length) * 0.025)
    return min(10.0, max(clampedTimeout, dynamicFloor))
  }

  var isReadyToRun: Bool {
    enabled
      && resolvedLLMChatCompletionsURL(from: baseURL) != nil
      && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  var isLocalEndpoint: Bool {
    guard let url = resolvedLLMChatCompletionsURL(from: baseURL),
          let host = url.host?.lowercased() else { return false }
    return host == "127.0.0.1" || host == "localhost" || host == "::1"
  }

  var isOllamaEndpoint: Bool {
    guard isLocalEndpoint,
          let url = resolvedLLMChatCompletionsURL(from: baseURL) else { return false }
    return url.port == 11434
  }

  var summaryLabel: String {
    guard enabled else { return "关闭" }
    let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
    let locality = isLocalEndpoint ? "本地" : "云端"
    return trimmedModel.isEmpty ? "未配置" : "\(locality) · \(mode.shortTitle) · \(trimmedModel)"
  }
}

struct LLMCorrectionOutcome: Equatable, Sendable {
  let text: String
  let applied: Bool
  let elapsedSeconds: TimeInterval
  let note: String
}

enum LLMKeychainStore {
  private static let service = "com.linea.lite"
  private static let legacyService = "io.github.linea.desktop-lite"
  private static let account = "llm-correction-api-key"
  private static let cacheLock = NSLock()
  nonisolated(unsafe) private static var cachedAPIKey: String?

  private static func queryKey(service: String) -> (status: OSStatus, key: String?) {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne,
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    if status == errSecSuccess, let data = item as? Data, let key = String(data: data, encoding: .utf8) {
      return (status, key)
    }
    return (status, nil)
  }

  static func loadAPIKey() -> String {
    cacheLock.lock()
    if let cached = cachedAPIKey {
      cacheLock.unlock()
      return cached
    }
    cacheLock.unlock()

    let primary = queryKey(service: service)
    if primary.status == errSecSuccess, let key = primary.key {
      cacheLock.withLock { cachedAPIKey = key }
      return key
    }
    // Seamless migration for existing v0.3.0 users upgrading from the legacy bundle identifier.
    if primary.status == errSecItemNotFound {
      let legacy = queryKey(service: legacyService)
      if legacy.status == errSecSuccess, let legacyKey = legacy.key {
        cacheLock.withLock { cachedAPIKey = legacyKey }
        return legacyKey
      }
      if legacy.status == errSecItemNotFound {
        cacheLock.withLock { cachedAPIKey = "" }
      }
      return ""
    }
    // Transient Keychain errors (e.g. locked before login unlock / user cancelled ACL) must NOT poison the cache.
    return ""
  }

  @discardableResult
  static func saveAPIKey(_ apiKey: String) -> Bool {
    let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    let baseQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
    ]
    cacheLock.lock()
    defer { cacheLock.unlock() }
    let ok: Bool
    if trimmed.isEmpty {
      let primaryDelete = SecItemDelete(baseQuery as CFDictionary)
      let legacyQuery: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: legacyService,
        kSecAttrAccount as String: account,
      ]
      _ = SecItemDelete(legacyQuery as CFDictionary)
      ok = (primaryDelete == errSecSuccess || primaryDelete == errSecItemNotFound)
    } else {
      let updateAttrs: [String: Any] = [
        kSecValueData as String: Data(trimmed.utf8),
        kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
      ]
      let updateStatus = SecItemUpdate(baseQuery as CFDictionary, updateAttrs as CFDictionary)
      if updateStatus == errSecSuccess {
        ok = true
      } else if updateStatus == errSecItemNotFound {
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = Data(trimmed.utf8)
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ok = SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
      } else {
        ok = false
      }
    }
    if ok {
      cachedAPIKey = trimmed
    }
    return ok
  }
}

/// Resolves the native Ollama `/api/chat` endpoint for loopback port 11434 so we can pass
/// `keep_alive`, `num_ctx`, `format`, and `think: false` directly without 5-minute model unloads.
func resolvedOllamaNativeChatURL(from rawBaseURL: String) -> URL? {
  guard let openAIURL = resolvedLLMChatCompletionsURL(from: rawBaseURL),
        let host = openAIURL.host?.lowercased(),
        (host == "127.0.0.1" || host == "localhost" || host == "::1"),
        openAIURL.port == 11434,
        var components = URLComponents(url: openAIURL, resolvingAgainstBaseURL: false) else {
    return nil
  }
  components.path = "/api/chat"
  return components.url
}

/// Normalizes an OpenAI-compatible base URL into its `/chat/completions` endpoint.
/// Plain HTTP is strictly limited to loopback addresses so API keys and transcripts never cross the network unencrypted.
func resolvedLLMChatCompletionsURL(from rawBaseURL: String) -> URL? {
  let trimmed = rawBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !trimmed.isEmpty, var components = URLComponents(string: trimmed),
        let scheme = components.scheme?.lowercased(),
        let host = components.host?.lowercased(), !host.isEmpty else {
    return nil
  }
  let isLoopback = host == "127.0.0.1" || host == "localhost" || host == "::1"
  guard scheme == "https" || (scheme == "http" && isLoopback) else { return nil }
  guard components.query == nil, components.fragment == nil else { return nil }

  var path = components.path
  while path.hasSuffix("/") { path.removeLast() }
  if path.hasSuffix("/chat/completions") {
    components.path = path
  } else if path.hasSuffix("/v1") || path.hasSuffix("/v1beta") || path.hasSuffix("/openai") {
    components.path = path + "/chat/completions"
  } else if path.isEmpty {
    components.path = "/v1/chat/completions"
  } else {
    components.path = path + "/chat/completions"
  }
  return components.url
}

private let chineseStrongSelfCorrectionCues: [String] = [
  "不对", "哦不", "算了", "等等", "改成", "换成", "说错了", "更正",
]

private let chineseWeakSelfCorrectionCues: [String] = [
  "不用", "不是",
]

private let chineseNonCorrectionNegationPhrases: [String] = [
  "是不是", "并不是", "而不是", "可不是", "还不是",
]

private let chineseHuanShiStativePhrases: [String] = [
  "还是有点", "还是很", "还是挺", "还是太", "还是非常", "还是比较", "还是蛮",
  "还是不", "还是没", "还是慢", "还是卡", "还是错", "还是报错", "还是失败",
  "还是不行", "还是这样", "还是那样", "还是老", "还是有", "还是会", "还是在",
  "还是能", "还是需", "还是缺", "还是偏", "还是略", "还是低", "还是高",
  "还是大", "还是小", "还是少", "还是多", "还是难", "我感觉还是", "我觉得还是",
  "感觉还是", "觉得还是", "目前还是", "现在还是", "依然还是", "仍然还是",
  "看起来还是", "听起来还是", "用起来还是", "本来还是",
]

private let chineseHuanShiPivotExpression = try! NSRegularExpression(
  pattern: #"(?:还是(?:改|换|用|写|发|走|选|别|算|取消|定|放|先|直接|不要|切到)|(?:，|,|。|；|算了|要不|不如|宁愿)[^，。！？；,!?]{0,6}还是)"#
)

private let chinesePolishFillerCues: [String] = [
  "其实", "那个", "就是", "嗯", "呃", "额",
]

private let chineseStutterTokens: [String] = [
  "我们我们", "你们你们", "他们他们", "这个这个", "那个那个", "就是就是",
  "然后然后", "可以可以", "应该应该", "因为因为", "所以所以", "但是但是",
  "其实其实", "如果如果", "或者或者", "需要需要", "可能可能", "觉得觉得",
  "感觉感觉", "先先", "再再",
]

private let asciiStutterExpression = try! NSRegularExpression(
  pattern: #"(?i)\b([a-z]{2,})\s+\1\b"#
)

private let chineseImplicitListExpression = try! NSRegularExpression(
  pattern: #"(?:(?:两|二|三|四|五|几|多|以下)(?:件事|个事|点|个点|个问题|个方案|个步骤|个方面|项|条|个需求|个风险)|先.{1,20}再.{1,20}最后|首先.{1,24}其次|第一.{1,24}第二)"#
)

private let asciiPolishTriggerExpression = try! NSRegularExpression(
  pattern: #"(?i)\b(?:um|uh|er|actually|wait|no[,\s]+wait|i\s+mean|scratch\s+that|instead)\b"#
)

private let asciiSelfCorrectionExpression = try! NSRegularExpression(
  pattern: #"(?i)\b(?:actually[,\s]+no|wait[,\s]+no|no[,\s]+wait|i\s+mean|scratch\s+that|make\s+that|instead)\b"#
)

private func containsChineseHuanShiCorrection(in trimmed: String) -> Bool {
  guard trimmed.contains("还是") else { return false }
  if chineseHuanShiStativePhrases.contains(where: { trimmed.contains($0) }) {
    return false
  }
  let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
  return chineseHuanShiPivotExpression.firstMatch(in: trimmed, range: range) != nil
}

func containsSelfCorrectionCue(in text: String) -> Bool {
  if chineseStrongSelfCorrectionCues.contains(where: { text.contains($0) }) {
    return true
  }
  let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
  let looksLikeQuestion = trimmed.hasSuffix("？") || trimmed.hasSuffix("?")
    || trimmed.hasSuffix("吗") || trimmed.hasSuffix("呢")
  if !looksLikeQuestion {
    var sanitized = trimmed
    for phrase in chineseNonCorrectionNegationPhrases {
      sanitized = sanitized.replacingOccurrences(of: phrase, with: "", options: .literal)
    }
    if chineseWeakSelfCorrectionCues.contains(where: { sanitized.contains($0) })
        || containsChineseHuanShiCorrection(in: sanitized) {
      return true
    }
  }
  let range = NSRange(text.startIndex..<text.endIndex, in: text)
  return asciiSelfCorrectionExpression.firstMatch(in: text, range: range) != nil
}

private func containsAnyPolishCue(in text: String) -> Bool {
  if containsSelfCorrectionCue(in: text) {
    return true
  }
  if chinesePolishFillerCues.contains(where: { text.contains($0) }) {
    return true
  }
  let range = NSRange(text.startIndex..<text.endIndex, in: text)
  return asciiPolishTriggerExpression.firstMatch(in: text, range: range) != nil
}

private func containsStutterRepetition(in text: String) -> Bool {
  if chineseStutterTokens.contains(where: { text.contains($0) }) {
    return true
  }
  let range = NSRange(text.startIndex..<text.endIndex, in: text)
  return asciiStutterExpression.firstMatch(in: text, range: range) != nil
}

private func containsImplicitListCue(in text: String) -> Bool {
  let range = NSRange(text.startIndex..<text.endIndex, in: text)
  return chineseImplicitListExpression.firstMatch(in: text, range: range) != nil
}

private func containsUnpunctuatedRunOn(in text: String) -> Bool {
  guard text.count >= 22 else { return false }
  return !text.contains(where: { "，。！？；：,.?!;:\n".contains($0) })
}

/// Smart cue-triggered 0 ms fast-path: skips local/remote LLM completely on already-clean,
/// properly punctuated utterances that contain no self-correction cues, fillers, stutters,
/// implicit list cues, or glossary spelling mismatches — slashing everyday dictation latency by 600–1,000 ms.
func shouldBypassLLMPolish(
  transcript: String,
  strategy: EffectiveLLMStrategy,
  hasGlossaryHint: Bool = false
) -> Bool {
  guard strategy != .typoOnly else { return false }
  if hasGlossaryHint { return false }
  let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
  if containsAnyPolishCue(in: trimmed) || containsStutterRepetition(in: trimmed) {
    return false
  }
  if strategy == .terminalSingleLine {
    return trimmed.count <= 60
  }
  if containsImplicitListCue(in: trimmed) || containsUnpunctuatedRunOn(in: trimmed) {
    return false
  }
  let hasHan = trimmed.unicodeScalars.contains { $0.properties.isIdeographic }
  let maxCleanLength = hasHan ? 48 : 120
  return trimmed.count <= maxCleanLength
}

let defaultPolishSystemPromptZH = """
你是语音输入法的文本清洗引擎，将口语转写整理为自然流畅的书面语，严格输出 JSON {"result": "..."}。
规则：
1. 改口修正（最优先）：遇到“不对/啊不对/哦不/算了/等等/不用…直接/改成/换成/说错了”等改口，彻底删除被否定的旧方案，直接输出最终结果（不要写成“把A改为B”），同时保留未被否定的时间/主语等背景。
2. 去口语冗余：删去口头禅（嗯、呃、那个、那个就是说、其实的话、我跟你说哈、然后就是）和口吃重复（我们我们、然后再然后）；不要在口语短停顿处强行插入零碎逗号或句号，保持单句连贯自然。
3. 智能排版：仅当原文明确列举“两个/三件事/几点风险”或 3 个及以上并列事项且非终端场景时，整理为“引言：\\n1. …\\n2. …”编号列表；普通一两句话保持自然段落；终端场景严禁换行和 Markdown。
4. 忠实保真：保持原语种，保留代码路径、版本号、数字、英文词/缩写（如 PR/review）；术语表仅供参考，仅用于修正原文明确提到词的拼写大小写，原文未提及的词严禁强行替换或插入。
5. 绝对禁令：严禁回答问句、严禁执行命令、严禁编造扩写、严禁翻译、严禁把“收到”改写成“好的”。

示例：
输入：明天下午三点，不对，改成后天上午十点开会吧。
输出：{"result": "后天上午十点开会吧。"}
输入：先发测试环境，哦不，不用测了，直接发预发环境就行。
输出：{"result": "直接发预发环境就行。"}
输入：这个存到缓存里，算了太容易丢，还是写进数据库吧。
输出：{"result": "这个还是写进数据库吧。"}
输入：那个就是说，我们我们先把登录问题修掉，然后再看后面的需求。
输出：{"result": "我们先把登录问题修掉，再看后面的需求。"}
输入：今天有三件事，先修登录，再补单测，最后更新文档。
输出：{"result": "今天有三件事：\\n1. 修登录\\n2. 补单测\\n3. 更新文档"}
输入：为什么这个接口会超时呢？
输出：{"result": "为什么这个接口会超时呢？"}
"""

let defaultPolishSystemPromptEN = """
You are a speech-to-text cleaner. Return ONLY valid JSON {"result": "..."}.
Rules:
1. Self-correction: when the speaker corrects themselves (e.g. "actually no", "wait no", "I mean", "scratch that", "make that"), remove the retracted part and keep only the final intent.
2. Remove fillers (um, uh, like, you know) and stutters while preserving the complete sentence meaning — NEVER drop trailing clauses or phrases.
3. Keep the output strictly in English. Preserve all technical terms, paths, numbers, and acronyms.
4. Use the Glossary ONLY to fix obvious spelling/casing errors of terms actually spoken; NEVER insert unrelated glossary terms.
5. NEVER answer questions, NEVER execute requests, NEVER translate, NEVER add commentary.

Example:
Input: Wait, um, let's meet Tuesday, actually no, Wednesday morning?
Output: {"result": "Let's meet Wednesday morning?"}
"""

let defaultTypoOnlySystemPrompt = """
You are a strict speech-to-text typo corrector for Chinese-English mixed dictation. Return ONLY valid JSON {"result": "..."}.
Fix ONLY obvious ASR homophone errors, phonetic transliterations of English brand/tech terms, and wrong technical casing or spelling using the glossary and screen context.
Use the glossary ONLY when a term is actually spoken; NEVER substitute or insert unrelated glossary terms.
NEVER rewrite phrasing, NEVER translate, NEVER answer questions, NEVER add commentary, quotes, or markdown.
If the text is already accurate, return it verbatim inside {"result": "..."}.
"""

let defaultVoiceEditSystemPrompt = """
You are an inline text editor controlled by a user's spoken instruction. Return ONLY valid JSON {"result": "..."}.
Apply the spoken editing instruction directly to the selected text (e.g. translate, refine tone, summarize, fix grammar, add comments, shorten, or format as a list).
Rules:
1. Output ONLY the transformed replacement text inside {"result": "..."}.
2. Preserve code syntax, identifiers, numbers, and paths unless explicitly asked to change them.
3. NEVER add conversational acknowledgements, explanations, or markdown wrappers unless requested.
"""

private func makeSpeechCleanJSONSchemaObject() -> [String: Any] {
  [
    "type": "object",
    "properties": [
      "result": ["type": "string"],
    ],
    "required": ["result"],
    "additionalProperties": false,
  ]
}

private func makeSpeechCleanResponseSchema() -> [String: Any] {
  [
    "type": "json_schema",
    "json_schema": [
      "name": "speech_clean",
      "strict": true,
      "schema": makeSpeechCleanJSONSchemaObject(),
    ],
  ]
}

private func shouldUseChinesePrompt(for transcript: String) -> Bool {
  let han = countIdeographicCharacters(in: transcript)
  guard han > 0 else { return false }
  let nonSpace = transcript.reduce(0) { $0 + ($1.isWhitespace ? 0 : 1) }
  return han >= 2 || han * 4 >= max(1, nonSpace)
}

private func buildCorrectionPromptMessages(
  transcript: String,
  context: CapturedContextSnapshot,
  glossary: [String],
  config: LLMCorrectionConfig,
  strategy: EffectiveLLMStrategy? = nil,
  punctuationStyle: PunctuationStyle = .smart
) -> (messages: [[String: String]], effective: EffectiveLLMStrategy) {
  let effective = strategy ?? resolvedEffectiveLLMMode(
    configured: config.mode,
    appName: context.appName,
    bundleIdentifier: context.bundleIdentifier
  )
  let hasChinese = shouldUseChinesePrompt(for: transcript)
  let systemPrompt: String
  switch effective {
  case .typoOnly:
    systemPrompt = config.customPrompts.effectivePrompt(for: .typoOnly)
  case .terminalSingleLine, .codeEditorPolish, .oralPolish:
    systemPrompt = config.customPrompts.effectivePrompt(for: hasChinese ? .polishZH : .polishEN)
  }

  var userSections: [String] = []
  if effective == .terminalSingleLine {
    userSections.append(hasChinese ? "场景：终端命令行（必须单行，禁止换行和 Markdown）" : "Context: Terminal (keep single line, no markdown)")
  } else if effective == .codeEditorPolish {
    userSections.append(hasChinese ? "场景：代码编辑器（严保所有代码路径、标识符、版本号与英文术语）" : "Context: Code editor (preserve all identifiers, paths, and versions)")
  }
  switch punctuationStyle {
  case .smart:
    break
  case .spaceOnPause:
    userSections.append(
      hasChinese
        ? "标点要求：不要输出中文逗号「，」、句号「。」或分号「；」，语义停顿用单个空格分隔；仅保留问号/感叹号与代码/版本号/小数/路径。"
        : "Punctuation: Omit routine commas and periods; separate pauses with a single space, keeping ?/! and technical tokens."
    )
  case .none:
    userSections.append(
      hasChinese
        ? "标点要求：不要输出任何日常标点符号，仅保留代码、版本号、小数和路径中的技术符号。"
        : "Punctuation: Omit all prose punctuation, keeping only technical symbols inside code, versions, numbers, and paths."
    )
  }
  if config.sendWindowContext {
    let redactedWindowTitle = context.windowTitle.map(redactedSensitiveContext)
    let appWindow = [context.appName, redactedWindowTitle]
      .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .joined(separator: " — ")
    if !appWindow.isEmpty {
      let label = hasChinese && effective != .typoOnly ? "窗口" : "Window"
      userSections.append("\(label): \(String(appWindow.prefix(140)))")
    }
    if let rawSurrounding = context.surroundingText?.trimmingCharacters(in: .whitespacesAndNewlines),
       !rawSurrounding.isEmpty {
      let surrounding = redactedSensitiveContext(rawSurrounding)
      let label = hasChinese && effective != .typoOnly ? "上下文" : "Context"
      userSections.append("\(label): \(String(surrounding.suffix(240)))")
    }
  }
  let trimmedGlossary = glossary
    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    .filter { !$0.isEmpty }
    .prefix(16)
  if !trimmedGlossary.isEmpty {
    let label = hasChinese && effective != .typoOnly ? "术语表" : "Glossary"
    userSections.append("\(label): \(trimmedGlossary.joined(separator: ", "))")
  }
  if hasChinese && effective != .typoOnly {
    userSections.append("输入：\(transcript)")
  } else {
    userSections.append("Input: \(transcript)")
  }

  return (
    messages: [
      ["role": "system", "content": systemPrompt],
      ["role": "user", "content": userSections.joined(separator: "\n")],
    ],
    effective: effective
  )
}

func buildLLMCorrectionRequestBody(
  transcript: String,
  context: CapturedContextSnapshot,
  glossary: [String],
  config: LLMCorrectionConfig,
  strategy: EffectiveLLMStrategy? = nil,
  punctuationStyle: PunctuationStyle = .smart
) throws -> Data {
  let built = buildCorrectionPromptMessages(
    transcript: transcript,
    context: context,
    glossary: glossary,
    config: config,
    strategy: strategy,
    punctuationStyle: punctuationStyle
  )
  let trimmedModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
  let responseFormat: [String: Any] = config.isLocalEndpoint
    ? makeSpeechCleanResponseSchema()
    : ["type": "json_object"]
  var payload: [String: Any] = [
    "model": trimmedModel,
    "temperature": 0,
    "max_tokens": min(2_048, max(64, Int(Double(transcript.count) * 1.8) + 32)),
    "response_format": responseFormat,
    "messages": built.messages,
  ]
  if config.isLocalEndpoint && trimmedModel.lowercased().contains("qwen3") {
    payload["reasoning_effort"] = "none"
  }
  return try JSONSerialization.data(withJSONObject: payload)
}

/// Unified Ollama `num_ctx` across warmup, dictation polish, voice-to-edit, and connection tests
/// so Ollama never evicts and reloads the model mid-session due to KV-cache size mismatches.
let ollamaUnifiedNumCtx = 4_096

func buildOllamaNativeChatRequestBody(
  transcript: String,
  context: CapturedContextSnapshot,
  glossary: [String],
  config: LLMCorrectionConfig,
  strategy: EffectiveLLMStrategy? = nil,
  keepAlive: String = "30m",
  punctuationStyle: PunctuationStyle = .smart
) throws -> Data {
  let built = buildCorrectionPromptMessages(
    transcript: transcript,
    context: context,
    glossary: glossary,
    config: config,
    strategy: strategy,
    punctuationStyle: punctuationStyle
  )
  let trimmedModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
  let maxTokens = min(2_048, max(64, Int(Double(transcript.count) * 1.8) + 32))
  var payload: [String: Any] = [
    "model": trimmedModel,
    "stream": false,
    "keep_alive": keepAlive,
    "format": makeSpeechCleanJSONSchemaObject(),
    "options": [
      "temperature": 0,
      "num_ctx": ollamaUnifiedNumCtx,
      "num_predict": maxTokens,
    ],
    "messages": built.messages,
  ]
  if trimmedModel.lowercased().contains("qwen3") {
    payload["think"] = false
  }
  return try JSONSerialization.data(withJSONObject: payload)
}

func buildLLMVoiceEditRequestBody(
  selectedText: String,
  instruction: String,
  context: CapturedContextSnapshot,
  config: LLMCorrectionConfig,
  useOllamaNative: Bool = false,
  keepAlive: String = "30m"
) throws -> Data {
  var userParts: [String] = []
  if !paragraphFormattingAllowed(appName: context.appName, bundleIdentifier: context.bundleIdentifier) {
    userParts.append("Constraint: Terminal app — keep output single line without markdown.")
  }
  userParts.append("Selected text:\n\(String(selectedText.prefix(4_000)))")
  userParts.append("Spoken instruction:\n\(instruction)")
  let messages: [[String: String]] = [
    ["role": "system", "content": config.customPrompts.effectivePrompt(for: .voiceEdit)],
    ["role": "user", "content": userParts.joined(separator: "\n\n")],
  ]
  let trimmedModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
  let maxTokens = min(2_048, max(160, selectedText.count * 2 + 128))
  if useOllamaNative {
    var payload: [String: Any] = [
      "model": trimmedModel,
      "stream": false,
      "keep_alive": keepAlive,
      "format": makeSpeechCleanJSONSchemaObject(),
      "options": [
        "temperature": 0,
        "num_ctx": ollamaUnifiedNumCtx,
        "num_predict": maxTokens,
      ],
      "messages": messages,
    ]
    if trimmedModel.lowercased().contains("qwen3") { payload["think"] = false }
    return try JSONSerialization.data(withJSONObject: payload)
  }
  let responseFormat: [String: Any] = config.isLocalEndpoint
    ? makeSpeechCleanResponseSchema()
    : ["type": "json_object"]
  var payload: [String: Any] = [
    "model": trimmedModel,
    "temperature": 0,
    "max_tokens": maxTokens,
    "response_format": responseFormat,
    "messages": messages,
  ]
  if config.isLocalEndpoint && trimmedModel.lowercased().contains("qwen3") {
    payload["reasoning_effort"] = "none"
  }
  return try JSONSerialization.data(withJSONObject: payload)
}

private let markdownCodeFenceWrapperExpression = try! NSRegularExpression(
  pattern: #"^```(?:json|JSON)?\s*\n([\s\S]*?)\n```$"#
)

func parseLLMChatCompletionContent(from data: Data) -> String? {
  guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
    return nil
  }
  let content: String?
  if let choices = json["choices"] as? [[String: Any]],
     let first = choices.first,
     let message = first["message"] as? [String: Any],
     let c = message["content"] as? String {
    content = c
  } else if let message = json["message"] as? [String: Any],
            let c = message["content"] as? String {
    content = c
  } else {
    content = nil
  }
  guard let rawContent = content else { return nil }
  // Reject truncated unclosed reasoning blocks instead of leaking thought text.
  if containsUnclosedReasoningTag(in: rawContent) {
    return nil
  }
  var stripped = stripReasoningTags(from: rawContent)
  guard !stripped.isEmpty else { return nil }
  // Unwrap single outer ```json ... ``` wrapper if a provider added one around JSON.
  if stripped.hasPrefix("```"), stripped.hasSuffix("```") {
    let range = NSRange(stripped.startIndex..<stripped.endIndex, in: stripped)
    if let match = markdownCodeFenceWrapperExpression.firstMatch(in: stripped, range: range),
       let innerRange = Range(match.range(at: 1), in: stripped) {
      let inner = String(stripped[innerRange]).trimmingCharacters(in: .whitespacesAndNewlines)
      if inner.hasPrefix("{") && inner.hasSuffix("}") {
        stripped = inner
      }
    }
  }
  // Unwrap structured JSON {"result": "..."} and reject truncated/malformed JSON objects
  // so partial `{"result": "...` output is never pasted into the user's active app.
  if stripped.hasPrefix("{") {
    guard stripped.hasSuffix("}"),
          let contentData = stripped.data(using: .utf8),
          let object = try? JSONSerialization.jsonObject(with: contentData) as? [String: Any],
          let extracted = (object["result"] as? String) ?? (object["text"] as? String) else {
      return nil
    }
    if containsUnclosedReasoningTag(in: extracted) {
      return nil
    }
    let clean = stripReasoningTags(from: extracted)
    return clean.isEmpty ? nil : clean
  }
  return stripped
}

private let llmReasoningTagExpression = try! NSRegularExpression(
  pattern: #"(?si)<think>.*?</think>"#
)

private let voiceEditOuterFenceExpression = try! NSRegularExpression(
  pattern: #"^```[A-Za-z0-9_+#.-]*[ \t]*\r?\n([\s\S]*?)\r?\n```$"#
)

private func containsUnclosedReasoningTag(in value: String) -> Bool {
  let lower = value.lowercased()
  guard let openRange = lower.range(of: "<think>", options: .backwards) else {
    return false
  }
  return lower.range(of: "</think>", range: openRange.upperBound..<lower.endIndex) == nil
}

private func stripStrayOuterMarkdownFence(from value: String, selectedText: String) -> String {
  guard !selectedText.contains("```") else { return value }
  let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
  guard trimmed.hasPrefix("```"), trimmed.hasSuffix("```"), trimmed.count > 6 else {
    return trimmed
  }
  let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
  if let match = voiceEditOuterFenceExpression.firstMatch(in: trimmed, range: range),
     let innerRange = Range(match.range(at: 1), in: trimmed) {
    let inner = String(trimmed[innerRange])
    if !inner.contains("```") {
      return inner.trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }
  if !trimmed.contains("\n") {
    let inner = String(trimmed.dropFirst(3).dropLast(3))
    if !inner.contains("```") {
      return inner.trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }
  return trimmed
}

private let llmWrappingQuotePairs: [(String, String)] = [
  ("\"", "\""), ("「", "」"), ("“", "”"),
]

private let llmForbiddenPrefixes: [String] = [
  "修正后：", "修正后:", "纠正后：", "纠正后:", "纠错结果：", "纠错结果:", "修改后：", "修改后:",
  "整理后：", "整理后:", "润色后：", "润色后:", "输出：", "输出:",
  "Corrected:", "Output:", "Result:", "Transcript:", "Here is", "Sure,", "好的，", "当然，",
]

func stripReasoningTags(from value: String) -> String {
  let lower = value.lowercased()
  if lower.contains("<think>") && lower.contains("</think>") {
    return autoreleasepool {
      let range = NSRange(value.startIndex..<value.endIndex, in: value)
      return llmReasoningTagExpression
        .stringByReplacingMatches(in: value, range: range, withTemplate: "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }
  return value.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func countIdeographicCharacters(in value: String) -> Int {
  var count = 0
  for ch in value {
    if ch.unicodeScalars.contains(where: { $0.properties.isIdeographic }) {
      count += 1
    }
  }
  return count
}

enum LLMValidationResult: Equatable, Sendable {
  case accepted(String)
  case rejected(reason: String)
}

func validatedLLMCorrection(
  original: String,
  candidate rawCandidate: String,
  strategy: EffectiveLLMStrategy = .typoOnly
) -> String? {
  switch validatedLLMCorrectionDetailed(original: original, candidate: rawCandidate, strategy: strategy) {
  case .accepted(let value): return value
  case .rejected: return nil
  }
}

/// Validates an LLM-processed transcript against mode-aware anti-hallucination, anti-translation,
/// anti-question-answering, and anti-assistant-chatter guards, returning structured rejection reasons.
func validatedLLMCorrectionDetailed(
  original: String,
  candidate rawCandidate: String,
  strategy: EffectiveLLMStrategy = .typoOnly
) -> LLMValidationResult {
  let originalTrimmed = original.trimmingCharacters(in: .whitespacesAndNewlines)
  if containsUnclosedReasoningTag(in: rawCandidate) {
    return .rejected(reason: "unclosed-think")
  }
  var candidate = stripReasoningTags(from: rawCandidate)
  guard !originalTrimmed.isEmpty, !candidate.isEmpty else { return .rejected(reason: "empty") }
  if candidate == originalTrimmed { return .accepted(candidate) }

  // Strip accidental single pair of wrapping quotes ONLY if original was not quoted and interior has no quotes of that pair.
  for (open, close) in llmWrappingQuotePairs {
    if candidate.hasPrefix(open), candidate.hasSuffix(close),
       !originalTrimmed.hasPrefix(open), candidate.count >= 3 {
      let inner = String(candidate.dropFirst().dropLast())
      if !inner.contains(open) && !inner.contains(close) {
        candidate = inner.trimmingCharacters(in: .whitespacesAndNewlines)
      }
    }
  }
  guard !candidate.isEmpty else { return .rejected(reason: "empty") }
  if candidate.contains("```") && !originalTrimmed.contains("```") {
    return .rejected(reason: "markdown-fence")
  }
  if strategy == .terminalSingleLine && candidate.contains("\n") && !originalTrimmed.contains("\n") {
    return .rejected(reason: "terminal-newline")
  }

  // Reject assistant-style wrappers or conversational replies that did not exist in the original.
  let candidateLower = candidate.lowercased()
  let originalLower = originalTrimmed.lowercased()
  for prefix in llmForbiddenPrefixes {
    let prefixLower = prefix.lowercased()
    if candidateLower.hasPrefix(prefixLower) && !originalLower.hasPrefix(prefixLower) {
      // Allow "好的，" / "当然，" if the speaker genuinely said those words.
      if prefix == "好的，" && originalTrimmed.contains("好的") { continue }
      if prefix == "当然，" && originalTrimmed.contains("当然") { continue }
      return .rejected(reason: "forbidden-prefix")
    }
  }

  // Bidirectional anti-translation guard: never turn Chinese prose into pure English or pure English into Chinese,
  // while permitting mixed-language self-corrections where the Chinese words were the retracted cue (e.g. "git checkout main，不对，改成 git checkout dev" -> "git checkout dev").
  let originalHanCount = countIdeographicCharacters(in: originalTrimmed)
  let candidateHanCount = countIdeographicCharacters(in: candidate)
  let originalASCIILetterCount = originalTrimmed.utf8.reduce(0) { $0 + ((($1 >= 65 && $1 <= 90) || ($1 >= 97 && $1 <= 122)) ? 1 : 0) }
  let hasSelfCorrection = containsSelfCorrectionCue(in: originalTrimmed)
  if originalHanCount >= 4 && candidateHanCount == 0 && !(hasSelfCorrection && originalASCIILetterCount >= 6) {
    return .rejected(reason: "translation-zh-en")
  }
  if originalHanCount == 0 && candidateHanCount >= 2 { return .rejected(reason: "translation-en-zh") }

  let origCount = originalTrimmed.count
  let candCount = candidate.count

  // Anti-question-answering guard: if a plain question (without self-correction) drops "?"/"？"
  // and diverges heavily, the model likely answered the question instead of cleaning it.
  if (originalTrimmed.hasSuffix("？") || originalTrimmed.hasSuffix("?")),
     !hasSelfCorrection,
     !candidate.hasSuffix("？") && !candidate.hasSuffix("?") {
    let origChars = Array(originalTrimmed.lowercased())
    let candChars = Array(candidate.lowercased())
    let maxEdits = max(2, max(origChars.count, candChars.count) / 3)
    if !llmEditDistanceWithinLimit(origChars, candChars, limit: maxEdits) {
      return .rejected(reason: "question-answered")
    }
  }

  if strategy.allowsSelfCorrectionTrim {
    // Polish, code editor, and terminal self-correction can legitimately trim retracted clauses,
    // but must NEVER balloon into an explanation or silently drop trailing content when no correction occurred.
    let hasPolishCue = containsAnyPolishCue(in: originalTrimmed)
    let minRatio: Double
    if hasSelfCorrection {
      minRatio = 0.08
    } else if hasPolishCue {
      minRatio = 0.45
    } else {
      minRatio = 0.78
    }
    if origCount >= 6 {
      let ratio = Double(candCount) / Double(origCount)
      if ratio < minRatio { return .rejected(reason: "ratio-low") }
      if ratio > 1.38 { return .rejected(reason: "ratio-high") }
    } else {
      guard candCount <= max(16, origCount * 3) else { return .rejected(reason: "ratio-high") }
    }
    if !hasSelfCorrection, origCount >= 20, candCount < origCount - 6,
       appearsTailTruncated(original: originalTrimmed, candidate: candidate) {
      return .rejected(reason: "tail-truncated")
    }
    return .accepted(candidate)
  }

  // Strict typo-only mode: tight length ratio + bounded edit distance.
  if origCount >= 6 {
    let ratio = Double(candCount) / Double(origCount)
    if ratio < 0.55 { return .rejected(reason: "ratio-low") }
    if ratio > 1.75 { return .rejected(reason: "ratio-high") }
  } else {
    guard candCount <= max(24, origCount * 4) else { return .rejected(reason: "ratio-high") }
  }

  if origCount >= 14 {
    let maxAllowedEdits = max(origCount, candCount) / 2
    guard llmEditDistanceWithinLimit(
      Array(originalTrimmed.lowercased()),
      Array(candidate.lowercased()),
      limit: maxAllowedEdits
    ) else { return .rejected(reason: "edit-distance") }
  }

  return .accepted(candidate)
}

func validatedVoiceEditResult(selectedText: String, candidate rawCandidate: String, singleLineOnly: Bool) -> String? {
  if containsUnclosedReasoningTag(in: rawCandidate) { return nil }
  var candidate = stripReasoningTags(from: rawCandidate)
  candidate = stripStrayOuterMarkdownFence(from: candidate, selectedText: selectedText)
  if containsUnclosedReasoningTag(in: candidate) { return nil }
  candidate = stripReasoningTags(from: candidate)
  guard !candidate.isEmpty else { return nil }
  if singleLineOnly && candidate.contains("\n") { return nil }
  let maxChars = max(2_000, selectedText.count * 4)
  guard candidate.count <= maxChars else { return nil }
  let lower = candidate.lowercased()
  for prefix in ["好的，已为您", "好的，这是", "修改后：", "改写后：", "here is the edited", "sure, here"] {
    if lower.hasPrefix(prefix) { return nil }
  }
  return candidate
}

private let tailTruncationASCIIStopWords: Set<String> = [
  "the", "and", "for", "with", "from", "this", "that", "into", "over",
  "then", "just", "like", "well", "okay", "yeah", "please", "now", "here", "there",
]

private let tailTruncationCJKParticles: Set<Character> = [
  "啊", "吧", "呢", "嘛", "哦", "哈", "呀", "了", "啦", "哟", "的",
]

/// Detects silent trailing-clause drops on non-self-correction utterances (e.g., an LLM truncating
/// `"check the election result in code preview."` to `"check the election results"`).
private func appearsTailTruncated(original: String, candidate: String) -> Bool {
  let trimmedOrig = original.trimmingCharacters(
    in: CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)
  )
  guard !trimmedOrig.isEmpty else { return false }
  let candidateLower = candidate.lowercased()

  if let last = trimmedOrig.last, last.isASCII {
    var words: [String] = []
    var current = ""
    for ch in trimmedOrig.lowercased() {
      if (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") {
        current.append(ch)
      } else if !current.isEmpty {
        if current.count >= 3 && !tailTruncationASCIIStopWords.contains(current) {
          words.append(current)
        }
        current.removeAll(keepingCapacity: true)
      }
    }
    if current.count >= 3 && !tailTruncationASCIIStopWords.contains(current) {
      words.append(current)
    }
    let tailWords = Array(words.suffix(2))
    guard !tailWords.isEmpty else { return false }
    let preserved = tailWords.contains { word in
      if candidateLower.contains(word) { return true }
      if word.count >= 5 {
        let stem = String(word.prefix(word.count - 1))
        if candidateLower.contains(stem) { return true }
      }
      return false
    }
    return !preserved
  }

  // CJK ending: collect last 4 non-particle Han characters and verify at least one trailing bigram survived.
  var hanChars: [Character] = []
  for ch in trimmedOrig {
    if ch.unicodeScalars.contains(where: { $0.properties.isIdeographic }) {
      hanChars.append(ch)
    }
  }
  while let last = hanChars.last, tailTruncationCJKParticles.contains(last) {
    hanChars.removeLast()
  }
  guard hanChars.count >= 2 else { return false }
  let tail = Array(hanChars.suffix(4))
  var bigrams: [String] = []
  for i in 0..<(tail.count - 1) {
    bigrams.append(String(tail[i...(i + 1)]))
  }
  return !bigrams.contains(where: { candidate.contains($0) })
}

private func llmEditDistanceWithinLimit(
  _ lhs: [Character],
  _ rhs: [Character],
  limit: Int
) -> Bool {
  var start = 0
  var lhsEnd = lhs.count
  var rhsEnd = rhs.count
  while start < lhsEnd && start < rhsEnd && lhs[start] == rhs[start] {
    start += 1
  }
  while lhsEnd > start && rhsEnd > start && lhs[lhsEnd - 1] == rhs[rhsEnd - 1] {
    lhsEnd -= 1
    rhsEnd -= 1
  }
  let aLen = lhsEnd - start
  let bLen = rhsEnd - start
  if abs(aLen - bLen) > limit { return false }
  if aLen == 0 { return bLen <= limit }
  if bLen == 0 { return aLen <= limit }

  let outer: ArraySlice<Character>
  let inner: ArraySlice<Character>
  if aLen >= bLen {
    outer = lhs[start..<lhsEnd]
    inner = rhs[start..<rhsEnd]
  } else {
    outer = rhs[start..<rhsEnd]
    inner = lhs[start..<lhsEnd]
  }
  let outerBase = outer.startIndex
  let innerBase = inner.startIndex
  let m = outer.count
  let n = inner.count

  var previous = Array(0...n)
  var current = Array(repeating: 0, count: n + 1)
  for i in 0..<m {
    let left = outer[outerBase + i]
    current[0] = i + 1
    var rowMin = i + 1
    for j in 0..<n {
      let cost = min(
        current[j] + 1,
        previous[j + 1] + 1,
        previous[j] + (left == inner[innerBase + j] ? 0 : 1)
      )
      current[j + 1] = cost
      if cost < rowMin { rowMin = cost }
    }
    if rowMin > limit { return false }
    swap(&previous, &current)
  }
  return previous[n] <= limit
}

private final class LLMNoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    // Never automatically redirect LLM API calls (prevents HTTPS->HTTP downgrade & localhost SSRF with Bearer/transcripts).
    completionHandler(nil)
  }
}

private final class LLMSessionPool: @unchecked Sendable {
  private let lock = NSLock()
  private let delegate = LLMNoRedirectDelegate()
  private var localSession: URLSession?
  private var remoteSession: URLSession?

  /// Keeps one persistent local session and one persistent remote session across dictations
  /// so HTTP keep-alive and TLS sessions are reused instead of torn down per transcript length.
  func acquireSession(
    isLocal: Bool,
    requestTimeout: TimeInterval,
    resourceTimeout: TimeInterval,
    customConfiguration: URLSessionConfiguration?
  ) -> (session: URLSession, ownsLifecycle: Bool) {
    if let customConfiguration {
      let sessionConfig = (customConfiguration.copy() as? URLSessionConfiguration) ?? URLSessionConfiguration.ephemeral
      if isLocal {
        sessionConfig.connectionProxyDictionary = [:]
      }
      sessionConfig.urlCache = nil
      sessionConfig.httpCookieStorage = nil
      sessionConfig.timeoutIntervalForRequest = requestTimeout
      sessionConfig.timeoutIntervalForResource = resourceTimeout
      return (URLSession(configuration: sessionConfig, delegate: delegate, delegateQueue: nil), true)
    }

    lock.lock()
    defer { lock.unlock() }
    if let existing = isLocal ? localSession : remoteSession {
      return (existing, false)
    }

    let sessionConfig = URLSessionConfiguration.ephemeral
    if isLocal {
      sessionConfig.connectionProxyDictionary = [:]
    }
    sessionConfig.urlCache = nil
    sessionConfig.httpCookieStorage = nil
    sessionConfig.timeoutIntervalForRequest = 20.0
    sessionConfig.timeoutIntervalForResource = 25.0
    let created = URLSession(configuration: sessionConfig, delegate: delegate, delegateQueue: nil)
    if isLocal {
      localSession = created
    } else {
      remoteSession = created
    }
    return (created, false)
  }
}

private let llmSessionPool = LLMSessionPool()

private struct LLMHardTimeoutError: LocalizedError {
  var errorDescription: String? { "request timed out" }
}

private func performLLMRequestWithHardTimeout(
  session: URLSession,
  request: URLRequest,
  hardTimeout: TimeInterval
) async throws -> (data: Data, statusCode: Int?) {
  let nanos = UInt64(max(0.2, hardTimeout) * 1_000_000_000)
  return try await withThrowingTaskGroup(of: (data: Data, statusCode: Int?).self) { group in
    group.addTask {
      let (data, response) = try await session.data(for: request)
      return (data, (response as? HTTPURLResponse)?.statusCode)
    }
    group.addTask {
      try await Task.sleep(nanoseconds: nanos)
      throw LLMHardTimeoutError()
    }
    defer { group.cancelAll() }
    guard let first = try await group.next() else {
      throw CancellationError()
    }
    return first
  }
}

private final class OllamaWarmupCoordinator: @unchecked Sendable {
  private let lock = NSLock()
  private var inFlightKey: String?
  private var lastWarmKey: String?
  private var lastWarmAt: TimeInterval = 0

  func beginWarmupIfNeeded(key: String, cooldownSeconds: TimeInterval, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if inFlightKey == key { return false }
    if lastWarmKey == key && (now - lastWarmAt) < cooldownSeconds { return false }
    inFlightKey = key
    return true
  }

  func finishWarmup(key: String, succeeded: Bool, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
    lock.lock()
    defer { lock.unlock() }
    if inFlightKey == key { inFlightKey = nil }
    if succeeded {
      lastWarmKey = key
      lastWarmAt = now
    }
  }

  func markWarm(key: String, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
    lock.lock()
    defer { lock.unlock() }
    lastWarmKey = key
    lastWarmAt = now
  }

  func invalidate() {
    lock.lock()
    defer { lock.unlock() }
    lastWarmKey = nil
    lastWarmAt = 0
  }
}

private let ollamaWarmupCoordinator = OllamaWarmupCoordinator()

func invalidateLocalLLMWarmupCache() {
  ollamaWarmupCoordinator.invalidate()
}

private func ollamaWarmupKey(url: URL, model: String, mode: LLMProcessingMode, keepAlive: String) -> String {
  "\(url.absoluteString)|\(model)|\(mode.rawValue)|\(keepAlive)"
}

private func ollamaWarmupCooldownSeconds(for keepAlive: String) -> TimeInterval {
  let trimmed = keepAlive.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
  if trimmed.hasSuffix("m"), let mins = Double(trimmed.dropLast()), mins > 0 {
    return min(240.0, max(30.0, mins * 30.0))
  }
  if trimmed.hasSuffix("h"), let hours = Double(trimmed.dropLast()), hours > 0 {
    return 240.0
  }
  return 180.0
}

/// Speculatively warms a local Ollama model with a 1-turn structured request using the active
/// system prompt, `json_schema` grammar, and unified `num_ctx`, coalesced with a single-flight TTL
/// so weights, Metal shaders, GBNF grammar, and the system-prompt KV prefix are ready before dictation #1.
func warmupLocalLLMEndpoint(
  config: LLMCorrectionConfig,
  keepAlive: String = "30m",
  force: Bool = false,
  sessionConfiguration: URLSessionConfiguration? = nil
) async {
  guard config.isReadyToRun,
        let ollamaChatURL = resolvedOllamaNativeChatURL(from: config.baseURL) else {
    return
  }
  let trimmedModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !trimmedModel.isEmpty else { return }
  let key = ollamaWarmupKey(url: ollamaChatURL, model: trimmedModel, mode: config.mode, keepAlive: keepAlive)
  let useCoordinator = sessionConfiguration == nil && !force
  if useCoordinator {
    guard ollamaWarmupCoordinator.beginWarmupIfNeeded(
      key: key,
      cooldownSeconds: ollamaWarmupCooldownSeconds(for: keepAlive)
    ) else { return }
  }
  let systemPrompt = config.customPrompts.effectivePrompt(for: config.mode == .typoOnly ? .typoOnly : .polishZH)
  let userContent = config.mode == .typoOnly ? "Input: ok" : "输入：好"
  var payload: [String: Any] = [
    "model": trimmedModel,
    "stream": false,
    "keep_alive": keepAlive,
    "format": makeSpeechCleanJSONSchemaObject(),
    "options": [
      "temperature": 0,
      "num_ctx": ollamaUnifiedNumCtx,
      "num_predict": 16,
    ],
    "messages": [
      ["role": "system", "content": systemPrompt],
      ["role": "user", "content": userContent],
    ],
  ]
  if trimmedModel.lowercased().contains("qwen3") {
    payload["think"] = false
  }
  guard let body = try? JSONSerialization.data(withJSONObject: payload) else {
    if useCoordinator { ollamaWarmupCoordinator.finishWarmup(key: key, succeeded: false) }
    return
  }
  let (session, ownsLifecycle) = llmSessionPool.acquireSession(
    isLocal: true,
    requestTimeout: 18.0,
    resourceTimeout: 20.0,
    customConfiguration: sessionConfiguration
  )
  defer {
    if ownsLifecycle { session.finishTasksAndInvalidate() }
  }
  var request = URLRequest(url: ollamaChatURL, timeoutInterval: 18.0)
  request.httpMethod = "POST"
  request.httpBody = body
  request.setValue("application/json", forHTTPHeaderField: "Content-Type")
  var succeeded = false
  if let (_, statusCode) = try? await performLLMRequestWithHardTimeout(session: session, request: request, hardTimeout: 18.5),
     let code = statusCode, (200..<300).contains(code) {
    succeeded = true
  }
  if useCoordinator {
    ollamaWarmupCoordinator.finishWarmup(key: key, succeeded: succeeded)
  } else if succeeded && sessionConfiguration == nil {
    ollamaWarmupCoordinator.markWarm(key: key)
  }
}

func correctTranscriptWithLLM(
  transcript: String,
  context: CapturedContextSnapshot,
  glossary: [String],
  config: LLMCorrectionConfig,
  apiKey: String,
  hasTranscriptGlossaryMatch: Bool? = nil,
  keepAlive: String = "30m",
  punctuationStyle: PunctuationStyle = .smart,
  sessionConfiguration: URLSessionConfiguration? = nil
) async -> LLMCorrectionOutcome {
  let started = ProcessInfo.processInfo.systemUptime
  guard !Task.isCancelled else {
    return LLMCorrectionOutcome(text: transcript, applied: false, elapsedSeconds: 0, note: "LLM cancelled")
  }
  guard config.isReadyToRun,
        transcript.count >= 2,
        transcript.count <= 2_000,
        let openAIEndpoint = resolvedLLMChatCompletionsURL(from: config.baseURL) else {
    return LLMCorrectionOutcome(text: transcript, applied: false, elapsedSeconds: 0, note: "LLM off")
  }
  let strategy = resolvedEffectiveLLMMode(
    configured: config.mode,
    appName: context.appName,
    bundleIdentifier: context.bundleIdentifier
  )
  let hasGlossaryHint = hasTranscriptGlossaryMatch ?? !glossary.isEmpty
  if shouldBypassLLMPolish(transcript: transcript, strategy: strategy, hasGlossaryHint: hasGlossaryHint) {
    return LLMCorrectionOutcome(text: transcript, applied: false, elapsedSeconds: 0, note: "LLM fast-path (\(strategy.label))")
  }
  do {
    let ollamaURL = sessionConfiguration == nil ? resolvedOllamaNativeChatURL(from: config.baseURL) : nil
    let endpoint = ollamaURL ?? openAIEndpoint
    let body: Data
    if ollamaURL != nil {
      body = try buildOllamaNativeChatRequestBody(
        transcript: transcript,
        context: context,
        glossary: glossary,
        config: config,
        strategy: strategy,
        keepAlive: keepAlive,
        punctuationStyle: punctuationStyle
      )
    } else {
      body = try buildLLMCorrectionRequestBody(
        transcript: transcript,
        context: context,
        glossary: glossary,
        config: config,
        strategy: strategy,
        punctuationStyle: punctuationStyle
      )
    }
    let timeout = config.effectiveTimeout(forTranscriptLength: transcript.count)
    let (session, ownsLifecycle) = llmSessionPool.acquireSession(
      isLocal: config.isLocalEndpoint,
      requestTimeout: timeout,
      resourceTimeout: timeout + 0.5,
      customConfiguration: sessionConfiguration
    )
    var didFinishNormally = false
    defer {
      if ownsLifecycle {
        if didFinishNormally {
          session.finishTasksAndInvalidate()
        } else {
          session.invalidateAndCancel()
        }
      }
    }

    var request = URLRequest(url: endpoint, timeoutInterval: timeout)
    request.httpMethod = "POST"
    request.httpBody = body
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedKey.isEmpty {
      request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
    }

    let (data, statusCode) = try await performLLMRequestWithHardTimeout(
      session: session, request: request, hardTimeout: timeout + 0.5
    )
    didFinishNormally = true
    try Task.checkCancellation()
    let elapsed = ProcessInfo.processInfo.systemUptime - started
    guard let code = statusCode, (200..<300).contains(code) else {
      return LLMCorrectionOutcome(text: transcript, applied: false, elapsedSeconds: elapsed, note: "LLM HTTP \(statusCode ?? 0)")
    }
    if let ollamaURL {
      let trimmedModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
      ollamaWarmupCoordinator.markWarm(
        key: ollamaWarmupKey(url: ollamaURL, model: trimmedModel, mode: config.mode, keepAlive: keepAlive)
      )
    }
    guard let rawContent = parseLLMChatCompletionContent(from: data) else {
      return LLMCorrectionOutcome(text: transcript, applied: false, elapsedSeconds: elapsed, note: "LLM rejected:json-parse")
    }
    switch validatedLLMCorrectionDetailed(original: transcript, candidate: rawContent, strategy: strategy) {
    case .rejected(let reason):
      return LLMCorrectionOutcome(text: transcript, applied: false, elapsedSeconds: elapsed, note: "LLM rejected:\(reason)")
    case .accepted(let validated):
      return LLMCorrectionOutcome(
        text: validated,
        applied: validated != transcript,
        elapsedSeconds: elapsed,
        note: validated == transcript ? "LLM unchanged (\(strategy.label))" : "LLM refined (\(strategy.label))"
      )
    }
  } catch is CancellationError {
    let elapsed = ProcessInfo.processInfo.systemUptime - started
    return LLMCorrectionOutcome(text: transcript, applied: false, elapsedSeconds: elapsed, note: "LLM cancelled")
  } catch {
    let elapsed = ProcessInfo.processInfo.systemUptime - started
    return LLMCorrectionOutcome(
      text: transcript,
      applied: false,
      elapsedSeconds: elapsed,
      note: "LLM fallback (\(error.localizedDescription))"
    )
  }
}

private let voiceEditChineseSelectionRefExpression = try! NSRegularExpression(
  pattern: #"^(?:(?:请|麻烦|帮我|帮忙)?(?:把|将|给)(?:这[段句行]|上面(?:那|这)?[段句]?的?|下面(?:那|这)?[段句]?的?|选中的?)(?:话|内容|文字|代码|文本)?.*(?:翻译|翻成|译成|改写|润色|精简|缩短|扩写|总结|概括|整理|改成|换成|重写|优化|修正|加注释|写注释|补注释|修语法|格式化|分点|列表|(?:改得更|写得更|变得更|调得更|更)?(?:正式|委婉|礼貌|专业|口语|简洁)(?:一点|一些)?)|(?:请|麻烦|帮我|帮忙)?(?:翻译|改写|润色|精简|缩短|扩写|总结|概括|整理|重写|优化|修正)(?:一下)?(?:这[段句行]|上面(?:那|这)?[段句]?的?|下面(?:那|这)?[段句]?的?|选中的?)(?:话|内容|文字|代码|文本)?|(?:请|麻烦|帮我|帮忙)(?:这[段句行]|上面(?:那|这)?[段句]?的?|下面(?:那|这)?[段句]?的?|选中的?)(?:话|内容|文字|代码|文本)?.*(?:翻译|翻成|译成|改写|润色|精简|缩短|扩写|总结|概括|整理|改成|换成|重写|优化|修正|加注释|写注释|补注释|修语法|格式化|分点|列表|(?:改得更|写得更|变得更|调得更)(?:正式|委婉|礼貌|专业|口语|简洁)|(?:正式|委婉|礼貌|专业|口语|简洁)(?:一点|一些)))"#
)

private let voiceEditChineseImperativeExpression = try! NSRegularExpression(
  pattern: #"^(?:请|麻烦|帮我|帮忙)?(?:(?:翻译成|翻成|译成|改写成|润色成|总结成|概括成|整理成)[^，。！？,!?\s]{1,14}|(?:翻译一下|改写一下|润色一下|精简一下|缩短一点|缩短一下|扩写一下|总结一下|概括一下|整理一下|分点整理|加注释|加上注释|写注释|补注释|修一下语法|修正语法|格式化一下|正式一点|委婉一点|礼貌一点|专业一点|口语一点|简洁一点|写得更(?:正式|委婉|礼貌|专业|简洁)))(?:[，,\s]+(?:(?:翻译成|翻成|译成|改成|改写成|润色成|总结成|整理成)[^，。！？,!?\s]{1,12}|(?:用|换成)(?:中文|英文|英语|日语|韩语|法语|德语|地道英文|书面语|口语|列表|分点)|(?:更|写得更|改得更)?(?:正式|委婉|礼貌|专业|口语|简洁|地道|自然)(?:一点|一些)?|分点(?:整理|列出)?))?(?:吧|哈|啊|呀|哦)?[。！!.]*$"#
)

private let voiceEditEnglishImperativeExpression = try! NSRegularExpression(
  pattern: #"^(?i)(?:(?:please\s+|can\s+you\s+|could\s+you\s+)?(?:(?:translate|rewrite|polish|summarize|shorten|expand|rephrase)(?:\s+(?:this(?:\s+(?:text|paragraph|sentence|line|code|selection|message|part))?|it|these|the\s+selected(?:\s+(?:text|paragraph|sentence|line|code|part))?|the\s+selection)(?:\s+(?:to|into|in|as|for|more|with)\b.*)?|\s+(?:to|into|in|as)\s+\S.*)|(?:make|turn)\s+(?:this(?:\s+(?:text|paragraph|sentence|line|code))?|it)\s+\S.*|convert\s+(?:(?:this(?:\s+(?:text|code))?|it)\s+)?to\s+\S.*|fix\s+(?:the\s+)?grammar(?:\s+(?:here|in\s+(?:this|it)|of\s+(?:this|it)))?|add\s+(?:inline\s+|brief\s+|concise\s+|chinese\s+|english\s+)?comments(?:\s+(?:here|to\s+(?:this(?:\s+code)?|it)))?|format(?:\s+(?:this|it))?\s+as\s+bullet(?:s|\s+points?)?)|(?:please\s+|can\s+you\s+|could\s+you\s+)(?:translate|rewrite|polish|summarize|shorten|expand|rephrase))(?:\s+please)?[.!?]*$"#
)

private let voiceEditNonCommandMarkers: [String] = [
  "不对", "哦不", "算了", "说错了", "actually no", "wait no", "scratch that",
  "已经", "写得很", "写得挺", "写得太", "写得非常", "写得不错", "听起来", "看起来",
  "不太", "不用", "还没", "没有", "感觉", "我觉得",
]

/// Returns true ONLY when the user has text selected AND spoke an explicit, command-shaped editing
/// instruction — preventing ordinary self-correction dictation ("明天三点，不对，改成后天十点"),
/// descriptive statements ("这段代码已经很简洁了"), or questions ("为什么这段代码要加注释？")
/// from accidentally overwriting highlighted text.
func isVoiceEditIntent(instruction: String, selectedText: String?) -> Bool {
  guard let selected = selectedText?.trimmingCharacters(in: .whitespacesAndNewlines),
        selected.count >= 2, selected.count <= 4_000 else {
    return false
  }
  let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
  guard trimmed.count >= 2, trimmed.count <= 55 else { return false }
  let lower = trimmed.lowercased()
  let endsWithQuestion = trimmed.hasSuffix("？") || trimmed.hasSuffix("?")
  if endsWithQuestion {
    // Only polite English request questions ("Can you translate this to English?") may pass.
    guard lower.hasPrefix("can you ") || lower.hasPrefix("could you ") else { return false }
  }
  for marker in voiceEditNonCommandMarkers {
    if lower.contains(marker) { return false }
  }
  let fullRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
  if trimmed.count <= 45,
     voiceEditChineseSelectionRefExpression.firstMatch(in: trimmed, range: fullRange) != nil {
    return true
  }
  if trimmed.count <= 22,
     voiceEditChineseImperativeExpression.firstMatch(in: trimmed, range: fullRange) != nil {
    return true
  }
  if voiceEditEnglishImperativeExpression.firstMatch(in: trimmed, range: fullRange) != nil {
    return true
  }
  return false
}

func editSelectedTextWithLLM(
  selectedText: String,
  instruction: String,
  context: CapturedContextSnapshot,
  config: LLMCorrectionConfig,
  apiKey: String,
  keepAlive: String = "30m",
  sessionConfiguration: URLSessionConfiguration? = nil
) async -> LLMCorrectionOutcome {
  let started = ProcessInfo.processInfo.systemUptime
  guard !Task.isCancelled else {
    return LLMCorrectionOutcome(text: instruction, applied: false, elapsedSeconds: 0, note: "VoiceEdit cancelled")
  }
  guard config.isReadyToRun,
        let openAIEndpoint = resolvedLLMChatCompletionsURL(from: config.baseURL) else {
    return LLMCorrectionOutcome(text: instruction, applied: false, elapsedSeconds: 0, note: "VoiceEdit off")
  }
  let singleLineOnly = !paragraphFormattingAllowed(appName: context.appName, bundleIdentifier: context.bundleIdentifier)
  do {
    let ollamaURL = sessionConfiguration == nil ? resolvedOllamaNativeChatURL(from: config.baseURL) : nil
    let endpoint = ollamaURL ?? openAIEndpoint
    let body = try buildLLMVoiceEditRequestBody(
      selectedText: selectedText,
      instruction: instruction,
      context: context,
      config: config,
      useOllamaNative: ollamaURL != nil,
      keepAlive: keepAlive
    )
    let timeout = min(10.0, max(config.clampedTimeout, 6.0))
    let (session, ownsLifecycle) = llmSessionPool.acquireSession(
      isLocal: config.isLocalEndpoint,
      requestTimeout: timeout,
      resourceTimeout: timeout + 1.0,
      customConfiguration: sessionConfiguration
    )
    var didFinishNormally = false
    defer {
      if ownsLifecycle {
        if didFinishNormally { session.finishTasksAndInvalidate() } else { session.invalidateAndCancel() }
      }
    }
    var request = URLRequest(url: endpoint, timeoutInterval: timeout)
    request.httpMethod = "POST"
    request.httpBody = body
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedKey.isEmpty {
      request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
    }
    let (data, statusCode) = try await performLLMRequestWithHardTimeout(
      session: session, request: request, hardTimeout: timeout + 0.5
    )
    didFinishNormally = true
    try Task.checkCancellation()
    let elapsed = ProcessInfo.processInfo.systemUptime - started
    guard let code = statusCode, (200..<300).contains(code) else {
      return LLMCorrectionOutcome(text: instruction, applied: false, elapsedSeconds: elapsed, note: "VoiceEdit HTTP \(statusCode ?? 0)")
    }
    if let ollamaURL {
      let trimmedModel = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
      ollamaWarmupCoordinator.markWarm(
        key: ollamaWarmupKey(url: ollamaURL, model: trimmedModel, mode: config.mode, keepAlive: keepAlive)
      )
    }
    guard let raw = parseLLMChatCompletionContent(from: data),
          let validated = validatedVoiceEditResult(selectedText: selectedText, candidate: raw, singleLineOnly: singleLineOnly) else {
      return LLMCorrectionOutcome(text: instruction, applied: false, elapsedSeconds: elapsed, note: "VoiceEdit rejected")
    }
    return LLMCorrectionOutcome(text: validated, applied: true, elapsedSeconds: elapsed, note: "VoiceEdit applied")
  } catch is CancellationError {
    return LLMCorrectionOutcome(text: instruction, applied: false, elapsedSeconds: ProcessInfo.processInfo.systemUptime - started, note: "VoiceEdit cancelled")
  } catch {
    return LLMCorrectionOutcome(text: instruction, applied: false, elapsedSeconds: ProcessInfo.processInfo.systemUptime - started, note: "VoiceEdit fallback (\(error.localizedDescription))")
  }
}

func testLLMCorrectionEndpoint(
  config: LLMCorrectionConfig,
  apiKey: String,
  sessionConfiguration: URLSessionConfiguration? = nil
) async -> Result<String, Error> {
  guard let openAIEndpoint = resolvedLLMChatCompletionsURL(from: config.baseURL) else {
    return .failure(NSError(
      domain: "io.github.linea.llm",
      code: 1,
      userInfo: [NSLocalizedDescriptionKey: "接口地址无效（远程地址必须使用 https://，本地可使用 http://127.0.0.1:...）。"]
    ))
  }
  let model = config.model.trimmingCharacters(in: .whitespacesAndNewlines)
  guard !model.isEmpty else {
    return .failure(NSError(
      domain: "io.github.linea.llm",
      code: 2,
      userInfo: [NSLocalizedDescriptionKey: "请填写模型名称（例如 qwen2.5:3b 或 deepseek-chat）。"]
    ))
  }
  var testConfig = config
  testConfig.enabled = true
  testConfig.timeoutSeconds = max(config.clampedTimeout, config.isLocalEndpoint ? 10.0 : 6.0)
  let started = ProcessInfo.processInfo.systemUptime
  do {
    let sampleText = config.mode == .typoOnly
      ? "检查一下 Type script 的类型定义"
      : "明天下午三点，不对，改成后天上午十点开会吧。"
    let sampleGlossary = config.mode == .typoOnly ? ["TypeScript"] : []
    let strategy = resolvedEffectiveLLMMode(configured: testConfig.mode, appName: nil)
    let ollamaURL = sessionConfiguration == nil ? resolvedOllamaNativeChatURL(from: testConfig.baseURL) : nil
    let endpoint = ollamaURL ?? openAIEndpoint
    let body: Data
    if ollamaURL != nil {
      body = try buildOllamaNativeChatRequestBody(
        transcript: sampleText,
        context: .empty,
        glossary: sampleGlossary,
        config: testConfig,
        strategy: strategy
      )
    } else {
      body = try buildLLMCorrectionRequestBody(
        transcript: sampleText,
        context: .empty,
        glossary: sampleGlossary,
        config: testConfig,
        strategy: strategy
      )
    }
    let (session, ownsLifecycle) = llmSessionPool.acquireSession(
      isLocal: testConfig.isLocalEndpoint,
      requestTimeout: testConfig.clampedTimeout,
      resourceTimeout: testConfig.clampedTimeout + 1,
      customConfiguration: sessionConfiguration
    )
    var didFinishNormally = false
    defer {
      if ownsLifecycle {
        if didFinishNormally {
          session.finishTasksAndInvalidate()
        } else {
          session.invalidateAndCancel()
        }
      }
    }

    var request = URLRequest(url: endpoint, timeoutInterval: testConfig.clampedTimeout)
    request.httpMethod = "POST"
    request.httpBody = body
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmedKey.isEmpty {
      request.setValue("Bearer \(trimmedKey)", forHTTPHeaderField: "Authorization")
    }
    let (data, statusCode) = try await performLLMRequestWithHardTimeout(
      session: session, request: request, hardTimeout: testConfig.clampedTimeout + 1.0
    )
    didFinishNormally = true
    let elapsedMs = Int((ProcessInfo.processInfo.systemUptime - started) * 1000)
    guard let code = statusCode else {
      throw NSError(domain: "io.github.linea.llm", code: 3, userInfo: [NSLocalizedDescriptionKey: "未收到有效 HTTP 响应。"])
    }
    guard (200..<300).contains(code) else {
      let detail = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
      throw NSError(
        domain: "io.github.linea.llm",
        code: code,
        userInfo: [NSLocalizedDescriptionKey: "HTTP \(code): \(String(detail.prefix(240)))"]
      )
    }
    guard let reply = parseLLMChatCompletionContent(from: data), !reply.isEmpty else {
      throw NSError(domain: "io.github.linea.llm", code: 4, userInfo: [NSLocalizedDescriptionKey: "接口返回的 JSON 缺少 choices[0].message.content。"])
    }
    let timingSummary = formatLLMConnectionTimingSummary(responseData: data, elapsedMs: elapsedMs)
    return .success("连接成功（\(timingSummary)）\n示例输出：\(reply)")
  } catch {
    return .failure(error)
  }
}

func formatLLMConnectionTimingSummary(responseData: Data, elapsedMs: Int) -> String {
  guard let json = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
        let loadNs = (json["load_duration"] as? NSNumber)?.doubleValue else {
    return "\(elapsedMs) ms"
  }
  let loadMs = Int((loadNs / 1_000_000.0).rounded())
  guard loadMs >= 200 else {
    return "\(elapsedMs) ms"
  }
  let promptNs = (json["prompt_eval_duration"] as? NSNumber)?.doubleValue ?? 0
  let evalNs = (json["eval_duration"] as? NSNumber)?.doubleValue ?? 0
  let inferMs = max(1, Int(((promptNs + evalNs) / 1_000_000.0).rounded()))
  return "推理 \(inferMs) ms · 含首次加载 \(loadMs) ms"
}
