import Foundation

private func dynamicExpect(
  _ condition: @autoclosure () -> Bool,
  _ message: String,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  guard condition() else {
    fputs("FAIL: dynamic/LLM regression: \(message) (\(file):\(line))\n", stderr)
    exit(1)
  }
}

func runDynamicAndLLMRegressionTests() async throws {
  // 1. Built-in general tech lexicon sanity & normalization
  dynamicExpect(defaultTechLexicon.count >= 120, "tech lexicon has broad coverage")
  let lowerTechKeys = defaultTechLexicon.map { $0.canonical.lowercased() }
  dynamicExpect(Set(lowerTechKeys).count == lowerTechKeys.count, "tech lexicon has unique canonicals")
  dynamicExpect(
    applyWorkspaceVocabulary(
      to: "用 Type script 和 Post gres 搭一个 Graph QL 服务，部署到 Cloud flare，并用 Cloud Code 写 CI CD。",
      entries: defaultTechLexicon
    ) == "用 TypeScript 和 PostgreSQL 搭一个 GraphQL 服务，部署到 Cloudflare，并用 Claude Code 写 CI/CD。",
    "tech lexicon normalizes common mixed zh-en engineering terms"
  )

  // 2. Context identifier extraction
  let extracted = extractContextIdentifiers(
    from: "NovaDeck — billing-api/src/user_id.ts | V2X & OAuth on Next.js (https://localhost:3000/README.md true null)"
  )
  dynamicExpect(extracted.contains("NovaDeck"), "extracts CamelCase identifier: \(extracted)")
  dynamicExpect(extracted.contains("billing-api"), "extracts hyphenated slug: \(extracted)")
  dynamicExpect(extracted.contains("user_id"), "extracts snake_case identifier: \(extracted)")
  dynamicExpect(extracted.contains("V2X"), "extracts short acronym: \(extracted)")
  dynamicExpect(extracted.contains("Next.js"), "extracts dotted tech term: \(extracted)")
  dynamicExpect(!extracted.contains("localhost") && !extracted.contains("true") && !extracted.contains("https"), "filters stop words")

  // 3. Recent LRU vocabulary tracker
  let now = Date(timeIntervalSince1970: 1_800_000_000)
  let tracker = RecentVocabularyTracker(ttl: 600, limit: 3)
  let sampleEntries = [
    WorkspaceVocabularyEntry(canonical: "NovaDeck"),
    WorkspaceVocabularyEntry(canonical: "AlphaSync"),
    WorkspaceVocabularyEntry(canonical: "FluxGate"),
    WorkspaceVocabularyEntry(canonical: "VelaCore"),
  ]
  tracker.recordMatches(in: "检查 NovaDeck 和 AlphaSync 的状态", entries: sampleEntries, now: now)
  tracker.recordBoost("FluxGate", now: now.addingTimeInterval(5))
  dynamicExpect(tracker.activeTerms(now: now.addingTimeInterval(10)).first == "FluxGate", "most recent boost ranks first")
  tracker.recordBoost("VelaCore", now: now.addingTimeInterval(20))
  dynamicExpect(tracker.activeTerms(now: now.addingTimeInterval(25)).count == 3, "enforces LRU limit")
  dynamicExpect(tracker.activeTerms(now: now.addingTimeInterval(700)).isEmpty, "prunes expired terms after TTL")

  // 4. Dynamic top-28 ASR context recall across a large 80-term personal vocabulary
  let largePersonal = (1...80).map { WorkspaceVocabularyEntry(canonical: "ServiceTerm\($0)") }
  let activeContext = CapturedContextSnapshot(
    appName: "Cursor",
    windowTitle: "ServiceTerm75 — repo/OrderGateway",
    surroundingText: "排查一下 ServiceTerm68 和 FluxEngineX 的回调延迟"
  )
  let selectedHotwords = selectDynamicRecognitionHotwords(
    context: activeContext,
    recentTerms: ["ServiceTerm52", "ServiceTerm60"],
    branchHotwords: ["feat/order-v2", "fix/timeout", "old-branch"],
    personalEntries: largePersonal,
    workspaceEntries: [WorkspaceVocabularyEntry(canonical: "WorkspacePkg")],
    techLexiconEntries: defaultTechLexicon,
    maxCount: 28
  )
  dynamicExpect(selectedHotwords.count == 28, "strictly respects 28-term ASR prompt budget: got \(selectedHotwords.count)")
  dynamicExpect(selectedHotwords.prefix(4).contains("ServiceTerm75"), "window-matched term #75 promoted to Tier 1: \(selectedHotwords)")
  dynamicExpect(selectedHotwords.prefix(4).contains("ServiceTerm68"), "input-box-matched term #68 promoted to Tier 1: \(selectedHotwords)")
  dynamicExpect(selectedHotwords.contains("OrderGateway"), "unseen on-screen CamelCase identifier injected dynamically")
  dynamicExpect(selectedHotwords.contains("FluxEngineX"), "unseen surrounding-text identifier injected dynamically")
  dynamicExpect(selectedHotwords.contains("feat/order-v2"), "active git branch included in Tier 2")
  dynamicExpect(selectedHotwords.contains("ServiceTerm52") && selectedHotwords.contains("ServiceTerm60"), "recent LRU terms included in Tier 3")
  dynamicExpect(selectedHotwords.contains("ServiceTerm1"), "remaining slots filled from top personal priority")
  dynamicExpect(Set(selectedHotwords.map { $0.lowercased() }).count == selectedHotwords.count, "no duplicate terms in dynamic hotwords")

  // 5. Directory scanner & personal vocabulary promotion/merge
  let tempRoot = FileManager.default.temporaryDirectory
    .appendingPathComponent("linea-discover-\(UUID().uuidString)")
  defer { try? FileManager.default.removeItem(at: tempRoot) }
  let reposDir = tempRoot.appendingPathComponent("repos/OrderEngine", isDirectory: true)
  let swiftDir = tempRoot.appendingPathComponent("SwiftTool", isDirectory: true)
  try FileManager.default.createDirectory(at: reposDir, withIntermediateDirectories: true)
  try FileManager.default.createDirectory(at: swiftDir, withIntermediateDirectories: true)
  try Data(#"{"name":"@acme/order-engine"}"#.utf8).write(to: reposDir.appendingPathComponent("package.json"))
  try Data(#"{"terms":[{"canonical":"CustomBeacon"}]}"#.utf8).write(to: reposDir.appendingPathComponent(".linea-vocabulary.json"))
  try Data(#"// swift-tools-version: 5.9\nlet package = Package(name: "SwiftToolKit")"#.utf8)
    .write(to: swiftDir.appendingPathComponent("Package.swift"))

  let discovered = discoverVocabularyCandidates(in: tempRoot)
  dynamicExpect(discovered.contains("OrderEngine"), "discovers nested repo directory")
  dynamicExpect(discovered.contains("@acme/order-engine"), "discovers package.json name")
  dynamicExpect(discovered.contains("CustomBeacon"), "discovers .linea-vocabulary.json terms")
  dynamicExpect(discovered.contains("SwiftToolKit"), "discovers Package.swift package name")

  let personalFile = tempRoot.appendingPathComponent("personal-vocabulary.json")
  let firstImport = try importDiscoveredPersonalVocabulary(from: tempRoot, to: personalFile)
  dynamicExpect(firstImport.addedCount >= 4, "imports discovered candidates into personal vocabulary")
  let secondImport = try importDiscoveredPersonalVocabulary(from: tempRoot, to: personalFile)
  dynamicExpect(secondImport.addedCount == 0 && secondImport.entries == firstImport.entries, "re-scanning same folder adds zero duplicates")
  let promoted = try savePersonalVocabularyCorrection(alias: "Custom B", canonical: "CustomBeacon", to: personalFile)
  dynamicExpect(promoted.first?.canonical == "CustomBeacon", "saving correction promotes term to top priority")

  // 6. LLM URL normalization & security rules
  dynamicExpect(
    resolvedLLMChatCompletionsURL(from: "http://127.0.0.1:11434/v1")?.absoluteString == "http://127.0.0.1:11434/v1/chat/completions",
    "normalizes Ollama /v1 URL"
  )
  dynamicExpect(
    resolvedLLMChatCompletionsURL(from: "http://localhost:1234")?.absoluteString == "http://localhost:1234/v1/chat/completions",
    "normalizes loopback root URL"
  )
  dynamicExpect(
    resolvedLLMChatCompletionsURL(from: "https://api.deepseek.com/")?.absoluteString == "https://api.deepseek.com/v1/chat/completions",
    "normalizes HTTPS provider root URL"
  )
  dynamicExpect(
    resolvedLLMChatCompletionsURL(from: "https://api.openai.com/v1/chat/completions")?.absoluteString == "https://api.openai.com/v1/chat/completions",
    "keeps explicit /chat/completions path"
  )
  dynamicExpect(resolvedLLMChatCompletionsURL(from: "http://api.deepseek.com/v1") == nil, "rejects plaintext HTTP for remote hosts")
  dynamicExpect(resolvedLLMChatCompletionsURL(from: "https://api.openai.com/v1?key=1") == nil, "rejects query params in base URL")
  dynamicExpect(resolvedLLMChatCompletionsURL(from: "") == nil, "rejects empty URL")

  // 7. LLM config metadata, processing modes, fast-path, payload builder, parser, and guardrails
  var llmConfig = LLMCorrectionConfig.default
  dynamicExpect(!llmConfig.isReadyToRun && llmConfig.summaryLabel == "关闭" && llmConfig.isLocalEndpoint, "default LLM config is off and local")
  dynamicExpect(llmConfig.mode == .appAdaptive && llmConfig.model == "qwen2.5:3b", "default LLM config uses appAdaptive + qwen2.5:3b")
  llmConfig.enabled = true
  dynamicExpect(llmConfig.isReadyToRun && llmConfig.summaryLabel == "本地 · 自适应 · qwen2.5:3b", "enabled local config summary: \(llmConfig.summaryLabel)")
  llmConfig.timeoutSeconds = 99
  dynamicExpect(llmConfig.clampedTimeout == 10.0, "clamps excessive timeout")
  llmConfig.timeoutSeconds = 0.1
  dynamicExpect(llmConfig.clampedTimeout == 1.0, "clamps tiny timeout")
  dynamicExpect(llmConfig.effectiveTimeout(forTranscriptLength: 200) >= 7.5, "scales timeout dynamically for long transcripts")

  // Backwards-compatible Codable decode when legacy saved JSON lacks "mode"
  let legacyJSON = Data(#"{"enabled":true,"baseURL":"http://127.0.0.1:11434/v1","model":"qwen2.5:3b","timeoutSeconds":3.5,"sendWindowContext":true}"#.utf8)
  let decodedLegacy = try JSONDecoder().decode(LLMCorrectionConfig.self, from: legacyJSON)
  dynamicExpect(decodedLegacy.mode == .appAdaptive && decodedLegacy.enabled, "legacy JSON defaults to appAdaptive mode")

  // App-adaptive strategy resolution (including Chinese macOS "终端" and Bundle IDs)
  dynamicExpect(resolvedEffectiveLLMMode(configured: .appAdaptive, appName: "Terminal") == .terminalSingleLine, "Terminal maps to single-line mode")
  dynamicExpect(resolvedEffectiveLLMMode(configured: .appAdaptive, appName: "终端") == .terminalSingleLine, "Chinese macOS 终端 maps to single-line mode")
  dynamicExpect(resolvedEffectiveLLMMode(configured: .appAdaptive, appName: "Shell", bundleIdentifier: "com.mitchellh.ghostty") == .terminalSingleLine, "Ghostty bundle ID maps to single-line mode")
  dynamicExpect(resolvedEffectiveLLMMode(configured: .oralPolish, appName: "iTerm2") == .terminalSingleLine, "iTerm2 forces single-line safety even in oralPolish")
  dynamicExpect(resolvedEffectiveLLMMode(configured: .appAdaptive, appName: "Cursor") == .codeEditorPolish, "Cursor maps to codeEditorPolish in adaptive mode")
  dynamicExpect(resolvedEffectiveLLMMode(configured: .appAdaptive, appName: "IDE", bundleIdentifier: "com.apple.dt.Xcode") == .codeEditorPolish, "Xcode bundle ID maps to codeEditorPolish")
  dynamicExpect(resolvedEffectiveLLMMode(configured: .appAdaptive, appName: "WeChat") == .oralPolish, "WeChat maps to oralPolish in adaptive mode")
  dynamicExpect(resolvedEffectiveLLMMode(configured: .typoOnly, appName: "WeChat") == .typoOnly, "explicit typoOnly stays typoOnly")
  dynamicExpect(resolvedEffectiveLLMMode(configured: .oralPolish, appName: "Cursor") == .oralPolish, "explicit oralPolish overrides codeEditorPolish")

  // Word-boundary Tier-1 matching & dedicated selectLLMGlossary (zero blind Tier-4 dumping!)
  let proseContext = CapturedContextSnapshot(appName: "WeChat", windowTitle: "paragraph format rapid click", surroundingText: "report.pdf notes.txt node_modules")
  let proseHotwords = selectDynamicRecognitionHotwords(
    context: proseContext,
    recentTerms: [],
    branchHotwords: [],
    personalEntries: [],
    workspaceEntries: [],
    techLexiconEntries: defaultTechLexicon,
    maxCount: 16,
    unconditionalPersonalLimit: 0,
    includeWorkspaceInTier4: false
  )
  dynamicExpect(!proseHotwords.contains("RAG") && !proseHotwords.contains("ORM") && !proseHotwords.contains("API") && !proseHotwords.contains("CLI"), "Tier-1 respects word boundaries: \(proseHotwords)")
  dynamicExpect(!proseHotwords.contains("report.pdf") && !proseHotwords.contains("node_modules"), "filters asset filenames and node_modules: \(proseHotwords)")

  let llmGlossaryUnrelated = selectLLMGlossary(
    transcript: "它在 macOS 上有哪些优化空间？",
    context: CapturedContextSnapshot(appName: "WeChat", windowTitle: "对话", surroundingText: nil),
    recentTerms: [],
    branchHotwords: ["feat/secret-branch"],
    personalEntries: [WorkspaceVocabularyEntry(canonical: "UnrelatedBrandXYZ")],
    workspaceEntries: [WorkspaceVocabularyEntry(canonical: "InternalRepoABC")],
    techLexiconEntries: defaultTechLexicon,
    maxCount: 14
  )
  dynamicExpect(llmGlossaryUnrelated.contains("macOS"), "selectLLMGlossary includes spoken term macOS: \(llmGlossaryUnrelated)")
  dynamicExpect(!llmGlossaryUnrelated.contains("UnrelatedBrandXYZ") && !llmGlossaryUnrelated.contains("InternalRepoABC") && !llmGlossaryUnrelated.contains("feat/secret-branch"), "selectLLMGlossary never dumps unrelated Tier-4 personal/workspace/branch terms: \(llmGlossaryUnrelated)")

  // Fast-path 0ms bypass for clean short utterances & short terminal commands (word-boundary safe for "um"/"uh")
  dynamicExpect(shouldBypassLLMPolish(transcript: "收到，我马上看一下。", strategy: .oralPolish), "clean short reply bypasses LLM")
  dynamicExpect(shouldBypassLLMPolish(transcript: "Check summary", strategy: .oralPolish), "ASCII cue 'um' must not match substring in 'summary'")
  dynamicExpect(!shouldBypassLLMPolish(transcript: "Um check this", strategy: .oralPolish), "standalone 'Um' triggers LLM")
  dynamicExpect(!shouldBypassLLMPolish(transcript: "明天三点，不对，后天十点", strategy: .oralPolish), "self-correction cue never bypasses LLM")
  dynamicExpect(!shouldBypassLLMPolish(transcript: "检查泰普脚本", strategy: .oralPolish, hasGlossaryHint: true), "glossary hint prevents bypassing short typo")
  dynamicExpect(!shouldBypassLLMPolish(transcript: "帮我看一下这个接口为什么一直报错然后把日志发群里", strategy: .oralPolish), "longer utterance runs LLM")
  dynamicExpect(shouldBypassLLMPolish(transcript: "帮我查一下当前分支的 git status 状态", strategy: .terminalSingleLine), "clean short terminal utterance bypasses LLM")
  dynamicExpect(!shouldBypassLLMPolish(transcript: "发布到测试，不对，发布到预发", strategy: .terminalSingleLine), "terminal self-correction runs LLM")
  dynamicExpect(!shouldBypassLLMPolish(transcript: "收到，我马上看一下。", strategy: .typoOnly), "typoOnly never bypasses")

  // Payload builder: adaptive code-editor polish (local json_schema + Chinese labels)
  let adaptiveBodyData = try buildLLMCorrectionRequestBody(
    transcript: "明天下午三点，不对，改成后天上午十点开会吧。",
    context: activeContext,
    glossary: ["TypeScript", "OrderGateway"],
    config: llmConfig
  )
  let adaptiveJSON = try JSONSerialization.jsonObject(with: adaptiveBodyData) as? [String: Any]
  let adaptiveMessages = adaptiveJSON?["messages"] as? [[String: String]]
  let adaptiveRF = adaptiveJSON?["response_format"] as? [String: Any]
  dynamicExpect(adaptiveRF?["type"] as? String == "json_schema", "local endpoint uses strict json_schema")
  dynamicExpect(adaptiveMessages?.count == 2 && adaptiveMessages?[1]["content"]?.contains("术语表: TypeScript, OrderGateway") == true, "adaptive ZH payload includes glossary")
  dynamicExpect(adaptiveMessages?[1]["content"]?.contains("窗口: Cursor") == true, "adaptive ZH payload includes window context")
  dynamicExpect(adaptiveMessages?[1]["content"]?.contains("场景：代码编辑器") == true, "adaptive Cursor payload marks code editor context")

  // Payload builder: pure English uses English system prompt; local qwen3 sets reasoning_effort=none; remote uses json_object
  var qwen3LocalConfig = llmConfig
  qwen3LocalConfig.model = "qwen3:1.7b"
  let enBodyData = try buildLLMCorrectionRequestBody(
    transcript: "Let's deploy to staging, actually no, deploy to production.",
    context: .empty,
    glossary: [],
    config: qwen3LocalConfig
  )
  let enJSON = try JSONSerialization.jsonObject(with: enBodyData) as? [String: Any]
  let enMessages = enJSON?["messages"] as? [[String: String]]
  dynamicExpect(enJSON?["reasoning_effort"] as? String == "none", "local qwen3 disables thinking via reasoning_effort=none")
  dynamicExpect(enMessages?[0]["content"]?.contains("strictly in English") == true, "pure English transcript selects English polish prompt")

  let remoteTypoConfig = LLMCorrectionConfig(
    enabled: true, baseURL: "https://api.deepseek.com/v1", model: "deepseek-chat", timeoutSeconds: 4.0, sendWindowContext: true, mode: .typoOnly
  )
  let typoBodyData = try buildLLMCorrectionRequestBody(
    transcript: "检查一下泰普脚本的类型定义",
    context: activeContext,
    glossary: ["TypeScript", "OrderGateway"],
    config: remoteTypoConfig
  )
  let typoJSON = try JSONSerialization.jsonObject(with: typoBodyData) as? [String: Any]
  let typoMessages = typoJSON?["messages"] as? [[String: String]]
  let typoRF = typoJSON?["response_format"] as? [String: Any]
  dynamicExpect(typoRF?["type"] as? String == "json_object", "remote HTTPS endpoint uses universal json_object")
  dynamicExpect(typoMessages?.count == 2 && typoMessages?[1]["content"]?.contains("Glossary: TypeScript, OrderGateway") == true, "typoOnly payload includes Glossary")
  dynamicExpect(typoMessages?[1]["content"]?.contains("Window: Cursor") == true, "typoOnly payload includes Window when enabled")

  var noCtxConfig = llmConfig
  noCtxConfig.sendWindowContext = false
  let noCtxData = try buildLLMCorrectionRequestBody(transcript: "测试文本内容足够长不走快速路径", context: activeContext, glossary: [], config: noCtxConfig)
  let noCtxString = String(decoding: noCtxData, as: UTF8.self)
  dynamicExpect(!noCtxString.contains("Cursor") && !noCtxString.contains("FluxEngineX"), "omits window context when privacy toggle is off")

  // Response parser: structured JSON {"result"}, {"text"}, Ollama native, fenced JSON, unclosed <think> rejection
  let sampleResponse = Data(#"{"choices":[{"message":{"content":"<think>check typo</think>\n检查一下 TypeScript 的类型定义"}}]}"#.utf8)
  dynamicExpect(parseLLMChatCompletionContent(from: sampleResponse) == "检查一下 TypeScript 的类型定义", "strips reasoning tags and parses plain content")
  let structuredResponse = Data(#"{"choices":[{"message":{"content":"{\"result\": \"后天上午十点开会吧。\"}"}}]}"#.utf8)
  dynamicExpect(parseLLMChatCompletionContent(from: structuredResponse) == "后天上午十点开会吧。", "unwraps structured result JSON")
  let ollamaNativeResponse = Data(#"{"message":{"role":"assistant","content":"{\"result\": \"后天上午十点开会吧。\"}"}}"#.utf8)
  dynamicExpect(parseLLMChatCompletionContent(from: ollamaNativeResponse) == "后天上午十点开会吧。", "parses Ollama native /api/chat JSON")
  let fencedJSONResponse = Data(#"{"choices":[{"message":{"content":"```json\n{\"result\": \"直接发预发环境就行。\"}\n```"}}]}"#.utf8)
  dynamicExpect(parseLLMChatCompletionContent(from: fencedJSONResponse) == "直接发预发环境就行。", "unwraps markdown-fenced JSON result")
  let unclosedThinkResponse = Data(#"{"choices":[{"message":{"content":"<think>still thinking without end..."}}]}"#.utf8)
  dynamicExpect(parseLLMChatCompletionContent(from: unclosedThinkResponse) == nil, "rejects truncated unclosed <think>")
  let altStructuredResponse = Data(#"{"choices":[{"message":{"content":"<think>ok</think>{\"text\": \"直接发预发环境就行。\"}"}}]}"#.utf8)
  dynamicExpect(parseLLMChatCompletionContent(from: altStructuredResponse) == "直接发预发环境就行。", "unwraps structured text JSON after think block")

  // Ollama native request builder & Voice-to-Edit intent
  dynamicExpect(resolvedOllamaNativeChatURL(from: "http://127.0.0.1:11434/v1")?.absoluteString == "http://127.0.0.1:11434/api/chat", "resolves Ollama native /api/chat URL")
  let ollamaBody = try buildOllamaNativeChatRequestBody(
    transcript: "明天下午三点，不对，改成后天上午十点开会吧。",
    context: .empty,
    glossary: [],
    config: qwen3LocalConfig,
    keepAlive: "30m"
  )
  let ollamaJSON = try JSONSerialization.jsonObject(with: ollamaBody) as? [String: Any]
  dynamicExpect(ollamaJSON?["keep_alive"] as? String == "30m" && ollamaJSON?["think"] as? Bool == false && ollamaJSON?["stream"] as? Bool == false, "Ollama native body sets keep_alive, think=false, stream=false")
  dynamicExpect(isVoiceEditIntent(instruction: "帮我翻译成地道英文", selectedText: "今天下午三点开会"), "detects Voice-to-Edit intent when text is selected")
  dynamicExpect(!isVoiceEditIntent(instruction: "帮我翻译成地道英文", selectedText: nil), "no Voice-to-Edit when nothing is selected")

  // Guardrail tests: typoOnly mode
  dynamicExpect(
    validatedLLMCorrection(original: "检查一下维拉诺瓦的配置", candidate: "检查一下 VelaNova 的配置", strategy: .typoOnly) == "检查一下 VelaNova 的配置",
    "accepts targeted brand correction"
  )
  dynamicExpect(
    validatedLLMCorrection(original: "检查一下配置", candidate: "“检查一下配置”", strategy: .typoOnly) == "检查一下配置",
    "strips accidental wrapping quotes"
  )
  dynamicExpect(validatedLLMCorrection(original: "检查一下配置", candidate: "修正后：检查一下配置", strategy: .typoOnly) == nil, "rejects assistant prefix")
  dynamicExpect(validatedLLMCorrection(original: "检查一下配置", candidate: "```检查一下配置```", strategy: .typoOnly) == nil, "rejects markdown fence")
  dynamicExpect(
    validatedLLMCorrection(original: "帮我看一下这个接口的报错原因", candidate: "Help me check why this API returns an error.", strategy: .typoOnly) == nil,
    "rejects Chinese-to-English translation"
  )
  dynamicExpect(
    validatedLLMCorrection(original: "帮我看一下这个接口为什么一直返回五百错误然后把日志发群里", candidate: "好的，我来帮你查看接口日志并分析五百错误的原因，请稍等片刻。", strategy: .typoOnly) == nil,
    "rejects conversational reply / rewrite"
  )
  dynamicExpect(
    validatedLLMCorrection(original: "检查一下今天上线的完整发布清单和灰度比例", candidate: "检查清单", strategy: .typoOnly) == nil,
    "rejects severe truncation in typoOnly"
  )

  // Guardrail tests: oralPolish & terminalSingleLine modes (including heavy self-correction, quote preservation, "好的，", short Q&A guard)
  dynamicExpect(
    validatedLLMCorrection(
      original: "明天下午三点，不对，改成后天上午十点开会吧。",
      candidate: "后天上午十点开会吧。",
      strategy: .oralPolish
    ) == "后天上午十点开会吧。",
    "oralPolish accepts legitimate self-correction trimming"
  )
  dynamicExpect(
    validatedLLMCorrection(
      original: "我们明天下午三点在三楼大会议室讨论发布方案，算了，取消吧。",
      candidate: "取消吧。",
      strategy: .oralPolish
    ) == "取消吧。",
    "oralPolish allows heavy retraction down to 0.08 ratio when self-correction cue present"
  )
  dynamicExpect(
    validatedLLMCorrection(
      original: "git checkout main，不对，改成 git checkout dev",
      candidate: "git checkout dev",
      strategy: .terminalSingleLine
    ) == "git checkout dev",
    "terminalSingleLine allows single-line self-correction trimming"
  )
  dynamicExpect(
    validatedLLMCorrection(
      original: "嗯，\"A\" 和 \"B\" 的区别",
      candidate: "\"A\" 和 \"B\" 的区别",
      strategy: .oralPolish
    ) == "\"A\" 和 \"B\" 的区别",
    "wrapping-quote stripper does not corrupt paired inner quotes"
  )
  dynamicExpect(
    validatedLLMCorrection(
      original: "嗯，好的，我马上处理这个问题",
      candidate: "好的，我马上处理这个问题",
      strategy: .oralPolish
    ) == "好的，我马上处理这个问题",
    "allows '好的，' when speaker genuinely said '好的'"
  )
  dynamicExpect(
    validatedLLMCorrectionDetailed(
      original: "明天几点开会？",
      candidate: "明天上午十点在三楼开会。",
      strategy: .oralPolish
    ) == .rejected(reason: "question-answered"),
    "rejects short question being answered instead of cleaned"
  )
  dynamicExpect(
    validatedLLMCorrection(
      original: "今天有三件事，先修登录，再补单测，最后更新文档。",
      candidate: "今天有三件事：\n1. 修登录\n2. 补单测\n3. 更新文档",
      strategy: .oralPolish
    ) == "今天有三件事：\n1. 修登录\n2. 补单测\n3. 更新文档",
    "oralPolish accepts implicit list formatting"
  )
  dynamicExpect(
    validatedLLMCorrection(
      original: "Can we deploy to staging?",
      candidate: "我们可以部署到预发环境吗？",
      strategy: .oralPolish
    ) == nil,
    "oralPolish rejects English-to-Chinese translation"
  )
  dynamicExpect(
    validatedLLMCorrection(
      original: "为什么这个接口总是返回五零二超时呢？",
      candidate: "这个接口返回502超时通常是因为上游网关没有及时响应或者后端进程崩溃了，建议你先检查 Nginx 日志和后端内存占用情况。",
      strategy: .oralPolish
    ) == nil,
    "oralPolish rejects question answering / hallucinated expansion"
  )
  dynamicExpect(
    validatedLLMCorrection(
      original: "今天有三件事先修登录再补单测最后更新文档",
      candidate: "今天有三件事：\n1. 修登录\n2. 补单测",
      strategy: .terminalSingleLine
    ) == nil,
    "terminalSingleLine rejects newly added line breaks"
  )

  // Disabled & unreachable loopback fallback safety
  let offOutcome = await correctTranscriptWithLLM(
    transcript: "原样返回", context: .empty, glossary: [], config: .default, apiKey: ""
  )
  dynamicExpect(!offOutcome.applied && offOutcome.text == "原样返回" && offOutcome.note == "LLM off", "disabled LLM returns verbatim")

  let unreachableConfig = LLMCorrectionConfig(
    enabled: true, baseURL: "http://127.0.0.1:1/v1", model: "test", timeoutSeconds: 1.0, sendWindowContext: false, mode: .typoOnly
  )
  let fallbackOutcome = await correctTranscriptWithLLM(
    transcript: "断网回退测试", context: .empty, glossary: [], config: unreachableConfig, apiKey: ""
  )
  dynamicExpect(!fallbackOutcome.applied && fallbackOutcome.text == "断网回退测试", "unreachable endpoint silently falls back to local text")

  // 8. Isolated URLProtocol end-to-end HTTP tests for polish, fast-path, typoOnly, guardrails, cancellation, and connection test
  let mockSessionConfig = URLSessionConfiguration.ephemeral
  mockSessionConfig.protocolClasses = [LLMMockProtocol.self]

  let polishConfig = LLMCorrectionConfig(
    enabled: true, baseURL: "https://llm.example.test/polish/v1", model: "qwen2.5:3b", timeoutSeconds: 4.0, sendWindowContext: true, mode: .appAdaptive
  )
  let fastPathOutcome = await correctTranscriptWithLLM(
    transcript: "收到，我马上看一下。",
    context: .empty,
    glossary: [],
    config: polishConfig,
    apiKey: "",
    sessionConfiguration: mockSessionConfig
  )
  dynamicExpect(!fastPathOutcome.applied && fastPathOutcome.text == "收到，我马上看一下。" && fastPathOutcome.note.hasPrefix("LLM fast-path"), "clean short reply uses 0ms fast-path: \(fastPathOutcome)")

  let polished = await correctTranscriptWithLLM(
    transcript: "明天下午三点，不对，改成后天上午十点开会吧。",
    context: .empty,
    glossary: [],
    config: polishConfig,
    apiKey: "",
    sessionConfiguration: mockSessionConfig
  )
  dynamicExpect(polished.applied && polished.text == "后天上午十点开会吧。" && polished.note.hasPrefix("LLM refined"), "HTTP 200 structured JSON polish applies cleanly: \(polished)")

  let voiceEdited = await editSelectedTextWithLLM(
    selectedText: "今天下午三点开会",
    instruction: "改成后天上午十点",
    context: .empty,
    config: polishConfig,
    apiKey: "",
    sessionConfiguration: mockSessionConfig
  )
  dynamicExpect(voiceEdited.applied && voiceEdited.text == "后天上午十点开会吧。" && voiceEdited.note == "VoiceEdit applied", "Voice-to-Edit transforms selected text cleanly: \(voiceEdited)")

  let refineConfig = LLMCorrectionConfig(
    enabled: true, baseURL: "https://llm.example.test/refine/v1", model: "fast-model", timeoutSeconds: 2.5, sendWindowContext: true, mode: .typoOnly
  )
  let refined = await correctTranscriptWithLLM(
    transcript: "检查一下维拉诺瓦的配置",
    context: activeContext,
    glossary: ["VelaNova"],
    config: refineConfig,
    apiKey: "secret-test-key",
    sessionConfiguration: mockSessionConfig
  )
  dynamicExpect(refined.applied && refined.text == "检查一下 VelaNova 的配置" && refined.note.hasPrefix("LLM refined"), "HTTP 200 valid refinement applies cleanly: \(refined)")

  let unchangedConfig = LLMCorrectionConfig(
    enabled: true, baseURL: "https://llm.example.test/unchanged/v1", model: "fast-model", timeoutSeconds: 2.5, sendWindowContext: false, mode: .typoOnly
  )
  let unchanged = await correctTranscriptWithLLM(
    transcript: "已经完全正确的句子",
    context: .empty,
    glossary: [],
    config: unchangedConfig,
    apiKey: "",
    sessionConfiguration: mockSessionConfig
  )
  dynamicExpect(!unchanged.applied && unchanged.text == "已经完全正确的句子" && unchanged.note.hasPrefix("LLM unchanged"), "HTTP 200 verbatim keeps unchanged status")

  let hallucinateConfig = LLMCorrectionConfig(
    enabled: true, baseURL: "https://llm.example.test/hallucinate/v1", model: "fast-model", timeoutSeconds: 2.5, sendWindowContext: false, mode: .typoOnly
  )
  let guarded = await correctTranscriptWithLLM(
    transcript: "帮我看一下这个接口的报错原因",
    context: .empty,
    glossary: [],
    config: hallucinateConfig,
    apiKey: "",
    sessionConfiguration: mockSessionConfig
  )
  dynamicExpect(!guarded.applied && guarded.text == "帮我看一下这个接口的报错原因" && guarded.note.hasPrefix("LLM rejected:"), "hallucinated HTTP 200 response falls back safely with reason: \(guarded)")

  let errorConfig = LLMCorrectionConfig(
    enabled: true, baseURL: "https://llm.example.test/error500/v1", model: "fast-model", timeoutSeconds: 2.5, sendWindowContext: false, mode: .typoOnly
  )
  let errored = await correctTranscriptWithLLM(
    transcript: "服务报错也要安全回退",
    context: .empty,
    glossary: [],
    config: errorConfig,
    apiKey: "",
    sessionConfiguration: mockSessionConfig
  )
  dynamicExpect(!errored.applied && errored.text == "服务报错也要安全回退" && errored.note == "LLM HTTP 500", "HTTP 500 falls back safely")

  let cancelTask = Task {
    await correctTranscriptWithLLM(
      transcript: "取消测试文本",
      context: .empty,
      glossary: [],
      config: refineConfig,
      apiKey: "secret-test-key",
      sessionConfiguration: mockSessionConfig
    )
  }
  cancelTask.cancel()
  let cancelledOutcome = await cancelTask.value
  dynamicExpect(!cancelledOutcome.applied && cancelledOutcome.text == "取消测试文本", "cancelled LLM task returns original safely")

  // testLLMCorrectionEndpoint coverage: invalid URL, empty model, success (typoOnly & polish), HTTP 401, malformed JSON
  if case .success = await testLLMCorrectionEndpoint(
    config: LLMCorrectionConfig(enabled: true, baseURL: "http://remote.invalid/v1", model: "m", timeoutSeconds: 2, sendWindowContext: false),
    apiKey: "",
    sessionConfiguration: mockSessionConfig
  ) {
    dynamicExpect(false, "plaintext remote URL must fail connection test")
  }
  if case .success = await testLLMCorrectionEndpoint(
    config: LLMCorrectionConfig(enabled: true, baseURL: "https://llm.example.test/refine/v1", model: "  ", timeoutSeconds: 2, sendWindowContext: false),
    apiKey: "",
    sessionConfiguration: mockSessionConfig
  ) {
    dynamicExpect(false, "empty model must fail connection test")
  }
  switch await testLLMCorrectionEndpoint(config: refineConfig, apiKey: "secret-test-key", sessionConfiguration: mockSessionConfig) {
  case .success(let summary):
    dynamicExpect(summary.contains("连接成功") && summary.contains("VelaNova"), "connection test reports latency and output: \(summary)")
  case .failure(let error):
    dynamicExpect(false, "valid mock endpoint should pass connection test: \(error)")
  }
  switch await testLLMCorrectionEndpoint(config: polishConfig, apiKey: "", sessionConfiguration: mockSessionConfig) {
  case .success(let summary):
    dynamicExpect(summary.contains("连接成功") && summary.contains("后天上午十点开会吧。"), "polish connection test unwraps JSON result: \(summary)")
  case .failure(let error):
    dynamicExpect(false, "valid polish mock endpoint should pass connection test: \(error)")
  }
  let authFailConfig = LLMCorrectionConfig(
    enabled: true, baseURL: "https://llm.example.test/auth401/v1", model: "fast-model", timeoutSeconds: 2, sendWindowContext: false
  )
  switch await testLLMCorrectionEndpoint(config: authFailConfig, apiKey: "bad-key", sessionConfiguration: mockSessionConfig) {
  case .success:
    dynamicExpect(false, "HTTP 401 should fail connection test")
  case .failure(let error):
    dynamicExpect(error.localizedDescription.contains("HTTP 401"), "connection test surfaces HTTP 401")
  }
  let badJSONConfig = LLMCorrectionConfig(
    enabled: true, baseURL: "https://llm.example.test/badjson/v1", model: "fast-model", timeoutSeconds: 2, sendWindowContext: false
  )
  switch await testLLMCorrectionEndpoint(config: badJSONConfig, apiKey: "", sessionConfiguration: mockSessionConfig) {
  case .success:
    dynamicExpect(false, "malformed JSON should fail connection test")
  case .failure(let error):
    dynamicExpect(error.localizedDescription.contains("choices"), "connection test explains missing choices")
  }

  // Round 2 regressions: strict Voice-to-Edit intent, unified Ollama num_ctx, tight LLM glossary gating,
  // malformed JSON rejection, non-correction question cues, and context identifier extraction.
  dynamicExpect(
    !isVoiceEditIntent(instruction: "明天下午三点，不对，改成后天上午十点开会吧", selectedText: "任意选中文本"),
    "Voice-to-Edit must NEVER hijack self-correction dictation when text happens to be selected"
  )
  dynamicExpect(
    !isVoiceEditIntent(instruction: "这段代码为什么要加注释？", selectedText: "func foo() {}"),
    "Voice-to-Edit must reject questions about selected text"
  )
  dynamicExpect(
    !isVoiceEditIntent(instruction: "把这个 bug 修一下", selectedText: "func foo() {}"),
    "Voice-to-Edit must not hijack generic coding prompts mentioning 这个"
  )
  dynamicExpect(
    !isVoiceEditIntent(instruction: "我今天翻译了一篇文档", selectedText: "hello world"),
    "Voice-to-Edit must reject past-tense narration containing 翻译"
  )
  dynamicExpect(
    isVoiceEditIntent(instruction: "帮我把这段话翻译成英文", selectedText: "今天修复了接口超时"),
    "Voice-to-Edit accepts explicit selection reference command"
  )
  dynamicExpect(
    isVoiceEditIntent(instruction: "润色一下", selectedText: "今天修复了接口超时"),
    "Voice-to-Edit accepts short anchored Chinese imperative"
  )
  dynamicExpect(
    isVoiceEditIntent(instruction: "Translate this to English", selectedText: "今天修复了接口超时"),
    "Voice-to-Edit accepts anchored English imperative"
  )
  dynamicExpect(
    isVoiceEditIntent(instruction: "Can you summarize this?", selectedText: "Long paragraph here"),
    "Voice-to-Edit accepts polite English request question"
  )

  // Unified Ollama num_ctx across chat & voice-edit payloads
  let ollamaChatBody = try buildOllamaNativeChatRequestBody(
    transcript: "测试上下文大小", context: .empty, glossary: [], config: polishConfig
  )
  let ollamaChatJSON = try JSONSerialization.jsonObject(with: ollamaChatBody) as? [String: Any]
  let ollamaChatNumCtx = (ollamaChatJSON?["options"] as? [String: Any])?["num_ctx"] as? Int
  let ollamaEditBody = try buildLLMVoiceEditRequestBody(
    selectedText: "测试", instruction: "润色一下", context: .empty, config: polishConfig, useOllamaNative: true
  )
  let ollamaEditJSON = try JSONSerialization.jsonObject(with: ollamaEditBody) as? [String: Any]
  let ollamaEditNumCtx = (ollamaEditJSON?["options"] as? [String: Any])?["num_ctx"] as? Int
  dynamicExpect(
    ollamaChatNumCtx == ollamaUnifiedNumCtx && ollamaEditNumCtx == ollamaUnifiedNumCtx,
    "Ollama chat & voice-edit share unified num_ctx=\(ollamaUnifiedNumCtx)"
  )

  // Strict glossary gating: "election" must NOT pull "Electron", and unrelated screen/recent terms must NOT disable fast-path.
  let electionGlossary = selectLLMGlossaryDetailed(
    transcript: "The election result is great",
    context: .empty,
    recentTerms: [],
    branchHotwords: [],
    personalEntries: [],
    workspaceEntries: [],
    techLexiconEntries: defaultTechLexicon
  )
  dynamicExpect(!electionGlossary.terms.contains("Electron"), "ordinary word election must not pull Electron: \(electionGlossary)")

  let shortReplyGlossary = selectLLMGlossaryDetailed(
    transcript: "收到，我马上看一下",
    context: CapturedContextSnapshot(appName: "Cursor", bundleIdentifier: nil, windowTitle: "VelaNova.swift", surroundingText: nil),
    recentTerms: ["TypeScript"],
    branchHotwords: ["QwenRuntime"],
    personalEntries: [WorkspaceVocabularyEntry(canonical: "AcmeApp")],
    workspaceEntries: [],
    techLexiconEntries: defaultTechLexicon
  )
  dynamicExpect(!shortReplyGlossary.hasTranscriptMatch, "unrelated screen/recent terms must not claim transcript match")
  let fastPathWithUnrelatedGlossary = await correctTranscriptWithLLM(
    transcript: "收到，我马上看一下",
    context: .empty,
    glossary: shortReplyGlossary.terms,
    config: polishConfig,
    apiKey: "",
    hasTranscriptGlossaryMatch: shortReplyGlossary.hasTranscriptMatch,
    sessionConfiguration: mockSessionConfig
  )
  dynamicExpect(
    !fastPathWithUnrelatedGlossary.applied && fastPathWithUnrelatedGlossary.note.hasPrefix("LLM fast-path"),
    "short reply keeps 0ms fast-path when glossary has no transcript match: \(fastPathWithUnrelatedGlossary)"
  )

  // Truncated JSON object must return nil instead of pasting raw JSON fragments.
  let truncatedJSONPayload = Data(#"{"message":{"content":"{\"result\": \"截断的输出"}}"#.utf8)
  dynamicExpect(parseLLMChatCompletionContent(from: truncatedJSONPayload) == nil, "truncated JSON object must be rejected")

  // Ordinary questions with 是不是 / 还是 / 不用 must NOT trigger self-correction cue and MUST keep Anti-QA guard active.
  dynamicExpect(!containsSelfCorrectionCue(in: "这个接口是不是超时了？"), "是不是 question is not self-correction")
  dynamicExpect(!containsSelfCorrectionCue(in: "我们用 Redis 还是 MySQL 呢？"), "还是 question is not self-correction")
  dynamicExpect(!containsSelfCorrectionCue(in: "这个不用改吗？"), "不用吗 question is not self-correction")
  dynamicExpect(!containsSelfCorrectionCue(in: "并不是这个问题。"), "并不是 is not self-correction")
  dynamicExpect(containsSelfCorrectionCue(in: "不是周二，是周三开会。"), "genuine 不是 correction still detected")
  dynamicExpect(
    validatedLLMCorrectionDetailed(
      original: "这个接口是不是超时了？",
      candidate: "是的，这个接口超时通常是因为上游网关没有响应。",
      strategy: .oralPolish
    ) == .rejected(reason: "question-answered"),
    "Anti-QA guard protects 是不是 questions from being answered"
  )
  dynamicExpect(
    validatedLLMCorrectionDetailed(
      original: "这个接口有问题",
      candidate: "sure, here is the fix",
      strategy: .oralPolish
    ) == .rejected(reason: "forbidden-prefix"),
    "case-insensitive forbidden prefix rejection"
  )
  dynamicExpect(
    validatedLLMCorrectionDetailed(
      original: "嗯，当然，我觉得可以上线了",
      candidate: "当然，我觉得可以上线了",
      strategy: .oralPolish
    ) == .accepted("当然，我觉得可以上线了"),
    "preserves 当然， when user actually said 当然"
  )

  // Context extraction: appName included, 2-part domains rejected, code config filenames preserved, TitleCase brands extracted.
  let round2Snapshot = CapturedContextSnapshot(
    appName: "Ghostty",
    bundleIdentifier: nil,
    windowTitle: "tsconfig.json — Supabase — google.com",
    surroundingText: "Check Cargo.toml in Cursor"
  )
  let extractedRound2 = extractContextIdentifiers(from: round2Snapshot.combinedContextText)
  dynamicExpect(extractedRound2.contains("Ghostty"), "appName identifier extracted: \(extractedRound2)")
  dynamicExpect(extractedRound2.contains("tsconfig.json"), "config filename preserved: \(extractedRound2)")
  dynamicExpect(extractedRound2.contains("Cargo.toml"), "Cargo.toml preserved: \(extractedRound2)")
  dynamicExpect(extractedRound2.contains("Supabase"), "non-dictionary TitleCase brand extracted: \(extractedRound2)")
  dynamicExpect(!extractedRound2.contains("google.com"), "generic 2-part domain rejected: \(extractedRound2)")

  // Round 3 regressions: tail-truncation guard, English inflection guard, exact-cased glossary fast-path,
  // gated recent/branch glossary injection, and declarative Chinese Voice-to-Edit rejection.
  let truncatedEN = validatedLLMCorrectionDetailed(
    original: "Download from Google Play and check the election result in code preview.",
    candidate: "Download from Google Play and check the election results",
    strategy: .oralPolish
  )
  if case .accepted = truncatedEN {
    dynamicExpect(false, "cue-less English tail truncation must be rejected: \(truncatedEN)")
  }
  let truncatedZH = validatedLLMCorrectionDetailed(
    original: "我们今天需要把登录接口修好然后补充一下完整的单元测试和文档。",
    candidate: "我们今天需要把登录接口修好。",
    strategy: .oralPolish
  )
  if case .accepted = truncatedZH {
    dynamicExpect(false, "cue-less Chinese tail truncation must be rejected: \(truncatedZH)")
  }
  dynamicExpect(
    validatedLLMCorrectionDetailed(
      original: "Wait, um, let's check the server latency in production please.",
      candidate: "Let's check the server latency in production.",
      strategy: .oralPolish
    ) == .accepted("Let's check the server latency in production."),
    "legitimate English filler removal preserves acceptance"
  )
  dynamicExpect(
    validatedLLMCorrectionDetailed(
      original: "Um. Let's deploy to staging. Actually, no. Deploy directly to production.",
      candidate: "Deploy directly to production.",
      strategy: .oralPolish
    ) == .accepted("Deploy directly to production."),
    "punctuated English self-correction ('Actually, no.') is recognized"
  )

  // English inflection guard (plurals / past / gerunds absent from /usr/share/dict/words)
  for inflected in ["elections", "codes", "nodes", "downloads", "documents", "updates", "reviews", "branches", "commits", "stopped", "running"] {
    dynamicExpect(englishDictionaryGuard.isValidEnglishWord(inflected), "English inflection '\(inflected)' recognized")
  }
  let inflectedGlossary = selectLLMGlossaryDetailed(
    transcript: "Check the elections and codes for all nodes",
    context: .empty,
    recentTerms: [],
    branchHotwords: [],
    personalEntries: [],
    workspaceEntries: [],
    techLexiconEntries: defaultTechLexicon
  )
  dynamicExpect(
    !inflectedGlossary.terms.contains("Electron") && !inflectedGlossary.terms.contains("Codex") && !inflectedGlossary.terms.contains("Node.js"),
    "inflected English words must not pull unrelated tech brands: \(inflectedGlossary)"
  )
  let extractedInflected = extractContextIdentifiers(from: "Downloads — Documents — Updates — Reviews — Supabase")
  dynamicExpect(extractedInflected.contains("Supabase"), "keeps non-dictionary brand Supabase")
  dynamicExpect(
    !extractedInflected.contains("Downloads") && !extractedInflected.contains("Documents") && !extractedInflected.contains("Updates") && !extractedInflected.contains("Reviews"),
    "filters TitleCase English plural UI labels: \(extractedInflected)"
  )

  // Exact-cased canonical preserves 0ms fast-path, while wrong-cased canonical triggers LLM;
  // unrelated recentTerms and branchHotwords are not dumped into Glossary.
  let exactRedis = selectLLMGlossaryDetailed(
    transcript: "看一下 Redis 状态",
    context: CapturedContextSnapshot(appName: "Cursor", bundleIdentifier: nil, windowTitle: nil, surroundingText: nil),
    recentTerms: ["TypeScript"],
    branchHotwords: ["feat/secret-branch"],
    personalEntries: [],
    workspaceEntries: [],
    techLexiconEntries: defaultTechLexicon
  )
  dynamicExpect(exactRedis.terms.contains("Redis") && !exactRedis.hasTranscriptMatch, "exact-cased Redis keeps fast-path eligible: \(exactRedis)")
  dynamicExpect(!exactRedis.terms.contains("TypeScript") && !exactRedis.terms.contains("feat/secret-branch"), "unrelated recent/branch terms excluded: \(exactRedis)")

  let wrongCaseRedis = selectLLMGlossaryDetailed(
    transcript: "看一下 redis 状态",
    context: .empty,
    recentTerms: [],
    branchHotwords: [],
    personalEntries: [],
    workspaceEntries: [],
    techLexiconEntries: defaultTechLexicon
  )
  dynamicExpect(wrongCaseRedis.terms.contains("Redis") && wrongCaseRedis.hasTranscriptMatch, "wrong-cased redis flags hasTranscriptMatch: \(wrongCaseRedis)")

  // Declarative Chinese comments about selected text must NOT trigger Voice-to-Edit.
  for declarative in [
    "这段代码已经很简洁了",
    "这段文字写得很专业",
    "这句话听起来不太正式",
    "这行代码不用优化了",
    "上面那段内容我已经整理好了",
  ] {
    dynamicExpect(!isVoiceEditIntent(instruction: declarative, selectedText: "selected content"), "declarative sentence must not trigger Voice-to-Edit: \(declarative)")
  }
  dynamicExpect(isVoiceEditIntent(instruction: "润色这段话", selectedText: "selected content"), "leading verb + selection triggers Voice-to-Edit")
  dynamicExpect(isVoiceEditIntent(instruction: "把这段文字润色一下，正式一点", selectedText: "selected content"), "把+selection+verb triggers Voice-to-Edit")

  // Smart cue-triggered 0ms fast-path & stative "还是" regression tests
  dynamicExpect(!containsSelfCorrectionCue(in: "当前语音输入法的速度，我感觉还是有点慢"), "stative 还是有点 is not self-correction")
  dynamicExpect(!containsSelfCorrectionCue(in: "目前这个接口还是报错"), "stative 还是报错 is not self-correction")
  dynamicExpect(containsSelfCorrectionCue(in: "周二开会，还是改到周三吧"), "decision pivot ，还是改 triggers self-correction")
  dynamicExpect(shouldBypassLLMPolish(transcript: "当前语音输入法的速度，我感觉还是有点慢", strategy: .oralPolish), "clean punctuated 18-char sentence uses 0ms fast-path")
  dynamicExpect(shouldBypassLLMPolish(transcript: "为什么这个接口上线后总是返回 502 超时呢？", strategy: .oralPolish), "clean punctuated question uses 0ms fast-path")
  dynamicExpect(shouldBypassLLMPolish(transcript: "Download from Google Play and check the election result in code preview.", strategy: .oralPolish), "clean English sentence uses 0ms fast-path")
  dynamicExpect(!shouldBypassLLMPolish(transcript: "我们我们先把登录问题修掉，然后再看后面的需求", strategy: .oralPolish), "Chinese stutter repetition triggers LLM polish")
  dynamicExpect(!shouldBypassLLMPolish(transcript: "今天下午主要做三件事：先把接口修好，再补上单元测试，最后把文档更新一下", strategy: .oralPolish), "implicit list cue triggers LLM polish")
  dynamicExpect(!shouldBypassLLMPolish(transcript: "明天下午三点，不对，改成后天上午十点开会吧", strategy: .oralPolish), "self-correction still runs LLM")

  // P1 Engine Safety Regressions:
  // A. Secret redaction in DynamicContext & LLMPostProcessor requests
  // Construct synthetic secret fixtures dynamically so git push-protection scanners never flag test literals.
  let secretOpenAI = ["sk", "proj", "AbCdEf1234567890XyZ987654"].joined(separator: "-")
  let secretStripe = ["sk", "live", "51AbCdEfGhIjKlMnOpQrStUv"].joined(separator: "_")
  let secretGitHub = ["ghp", "1234567890abcdef1234567890abcdef1234"].joined(separator: "_")
  let secretAWS = ["AKIA", "IOSFODNN7EXAMPLE"].joined()
  let secretGoogle = ["AIza", "SyDaGmWKa4JsXZ-HjGw7ISLn_3namBGqeQe"].joined()
  let secretSlack = ["xoxb", "123456789012", "123456789012", "aBcDeFgHiJkLmNoPqRsTuVwX"].joined(separator: "-")
  let secretJWT = ["eyJhbGciOiJIUzI1NiJ9", "eyJzdWIiOiIxMjM0NTY3ODkwIn0", "SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"].joined(separator: ".")
  let secretBearer = "opaqueTokenValue_987654321"
  let secretPassword = "MySecretPass!99"
  let secretQuotedPass = "quoted secret pass 42"
  let rawSecretLine = """
    OrderGateway task-runner-service-controller OPENAI=\(secretOpenAI) STRIPE=\(secretStripe) \
    GH=\(secretGitHub) AWS=\(secretAWS) GCP=\(secretGoogle) SLACK=\(secretSlack) \
    JWT=\(secretJWT) Authorization: Bearer \(secretBearer) \
    https://api.example.com/auth?user=alice&password=\(secretPassword)&next=home \
    db_password="\(secretQuotedPass)"
    """
  let redacted = redactedSensitiveContext(rawSecretLine)
  for leaked in [secretOpenAI, secretStripe, secretGitHub, secretAWS, secretGoogle, secretSlack, secretJWT, secretBearer, secretPassword, secretQuotedPass] {
    dynamicExpect(!redacted.contains(leaked), "redactedSensitiveContext must strip secret '\(leaked)': \(redacted)")
  }
  dynamicExpect(redacted.contains("OrderGateway"), "redactedSensitiveContext preserves normal identifiers")
  dynamicExpect(redacted.contains("task-runner-service-controller"), "redactedSensitiveContext must not falsely redact ordinary 'sk-' substring in 'task-'")
  dynamicExpect(redacted.contains("user=alice") && redacted.contains("next=home"), "redactedSensitiveContext preserves non-secret query params")
  dynamicExpect(redactedSensitiveContext(redacted) == redacted, "redactedSensitiveContext is idempotent")

  let secretIdentifiers = extractContextIdentifiers(from: rawSecretLine, maxCount: 20)
  dynamicExpect(secretIdentifiers.contains("OrderGateway"), "identifier extraction keeps OrderGateway alongside secrets")
  for leaked in [secretOpenAI, secretStripe, secretGitHub, secretAWS, secretGoogle, secretSlack, secretJWT, secretBearer, secretPassword, "REDACTED"] {
    dynamicExpect(!secretIdentifiers.contains(where: { $0.contains(leaked) }), "extracted identifiers must never include secret/REDACTED '\(leaked)': \(secretIdentifiers)")
  }

  let secretContext = CapturedContextSnapshot(
    appName: "Cursor",
    windowTitle: "OrderGateway — \(secretOpenAI) — \(secretAWS)",
    surroundingText: String(repeating: "a", count: 80) + " Bearer \(secretBearer) password=\(secretPassword) \(secretGitHub) \(secretJWT) \(secretGoogle) \(secretSlack) FluxEngineX"
  )
  let secretHotwords = selectDynamicRecognitionHotwords(
    context: secretContext,
    recentTerms: [],
    branchHotwords: [],
    personalEntries: [],
    workspaceEntries: [],
    techLexiconEntries: defaultTechLexicon,
    maxCount: 20
  )
  let secretGlossary = selectLLMGlossary(
    transcript: "检查 OrderGateway 和 FluxEngineX 配置",
    context: secretContext,
    recentTerms: [],
    branchHotwords: [],
    personalEntries: [],
    workspaceEntries: [],
    techLexiconEntries: defaultTechLexicon
  )
  for collection in [secretHotwords, secretGlossary] {
    for leaked in [secretOpenAI, secretGitHub, secretAWS, secretGoogle, secretSlack, secretJWT, secretBearer, secretPassword, "REDACTED"] {
      dynamicExpect(!collection.contains(where: { $0.contains(leaked) }), "hotwords/glossary must never leak '\(leaked)': \(collection)")
    }
  }

  let openAIRequestString = String(
    decoding: try buildLLMCorrectionRequestBody(
      transcript: "检查一下接口为什么超时然后发到群里",
      context: secretContext,
      glossary: secretGlossary,
      config: polishConfig
    ),
    as: UTF8.self
  )
  let ollamaRequestString = String(
    decoding: try buildOllamaNativeChatRequestBody(
      transcript: "检查一下接口为什么超时然后发到群里",
      context: secretContext,
      glossary: secretGlossary,
      config: polishConfig
    ),
    as: UTF8.self
  )
  for bodyStr in [openAIRequestString, ollamaRequestString] {
    for leaked in [secretOpenAI, secretGitHub, secretAWS, secretGoogle, secretSlack, secretJWT, secretBearer, secretPassword] {
      dynamicExpect(!bodyStr.contains(leaked), "LLM request body must never leak secret '\(leaked)'")
    }
    dynamicExpect(bodyStr.contains("OrderGateway") && bodyStr.contains("FluxEngineX"), "LLM request preserves redacted non-secret context")
  }

  // B. Voice-to-Edit <think> stripping, stray markdown fence stripping, and tightened intent detection
  let thinkFenceConfig = LLMCorrectionConfig(
    enabled: true, baseURL: "https://llm.example.test/voice-edit-think-fence/v1", model: "qwen3:1.7b", timeoutSeconds: 4.0, sendWindowContext: true, mode: .appAdaptive
  )
  let thinkFenceEdited = await editSelectedTextWithLLM(
    selectedText: "func greet() { print(\"Hello\") }",
    instruction: "把这段代码精简一下",
    context: .empty,
    config: thinkFenceConfig,
    apiKey: "",
    sessionConfiguration: mockSessionConfig
  )
  dynamicExpect(
    thinkFenceEdited.applied && thinkFenceEdited.text == "func greet() { print(\"Hi\") }",
    "Voice-to-Edit strips <think> and stray outer markdown fence when selection was not fenced: \(thinkFenceEdited)"
  )

  let fencedSelectionEdited = await editSelectedTextWithLLM(
    selectedText: "```swift\nfunc greet() { print(\"Hello\") }\n```",
    instruction: "把这段代码精简一下",
    context: .empty,
    config: thinkFenceConfig,
    apiKey: "",
    sessionConfiguration: mockSessionConfig
  )
  dynamicExpect(
    fencedSelectionEdited.applied && fencedSelectionEdited.text.hasPrefix("```swift") && fencedSelectionEdited.text.hasSuffix("```"),
    "Voice-to-Edit preserves markdown fence when selected text was already fenced: \(fencedSelectionEdited)"
  )

  let jsonThinkFenceConfig = LLMCorrectionConfig(
    enabled: true, baseURL: "https://llm.example.test/voice-edit-json-think-fence/v1", model: "qwen3:1.7b", timeoutSeconds: 4.0, sendWindowContext: true, mode: .appAdaptive
  )
  let jsonThinkFenceEdited = await editSelectedTextWithLLM(
    selectedText: "旧摘要内容",
    instruction: "润色一下",
    context: CapturedContextSnapshot(appName: "Terminal", windowTitle: "zsh", surroundingText: nil),
    config: jsonThinkFenceConfig,
    apiKey: "",
    sessionConfiguration: mockSessionConfig
  )
  dynamicExpect(
    jsonThinkFenceEdited.applied && jsonThinkFenceEdited.text == "Updated summary text.",
    "Voice-to-Edit strips JSON-nested <think> and stray fence even under single-line Terminal constraint: \(jsonThinkFenceEdited)"
  )

  let unclosedVoiceEditConfig = LLMCorrectionConfig(
    enabled: true, baseURL: "https://llm.example.test/voice-edit-unclosed-think/v1", model: "qwen3:1.7b", timeoutSeconds: 4.0, sendWindowContext: true, mode: .appAdaptive
  )
  let unclosedVoiceEdit = await editSelectedTextWithLLM(
    selectedText: "原始内容",
    instruction: "润色一下",
    context: .empty,
    config: unclosedVoiceEditConfig,
    apiKey: "",
    sessionConfiguration: mockSessionConfig
  )
  dynamicExpect(!unclosedVoiceEdit.applied, "Voice-to-Edit rejects unclosed <think> block: \(unclosedVoiceEdit)")

  // Intent tightening: ordinary utterances with unrelated explicit objects must NOT overwrite selected text
  for unrelatedUtterance in [
    "翻译一下明天的会议日程",
    "总结一下今天的工作",
    "帮我总结一下本周的项目进展",
    "润色一下明天的周报",
    "整理一下今天的待办事项",
    "改写一下登录模块的说明",
    "精简一下昨天的会议纪要",
    "Summarize today's meeting notes",
    "Translate tomorrow's agenda into English",
    "Rewrite the quarterly roadmap",
    "Polish my email to the client",
  ] {
    dynamicExpect(
      !isVoiceEditIntent(instruction: unrelatedUtterance, selectedText: "important selected code"),
      "Unrelated explicit noun object must not trigger Voice-to-Edit: \(unrelatedUtterance)"
    )
  }
  for validCommand in [
    "翻译一下",
    "总结一下",
    "帮我总结一下",
    "润色一下，正式一点",
    "翻译一下这段话",
    "总结一下上面那段内容",
    "翻译一下上面的内容",
    "把选中的总结一下",
    "Translate to English",
    "Polish this paragraph",
    "Please summarize",
  ] {
    dynamicExpect(
      isVoiceEditIntent(instruction: validCommand, selectedText: "important selected code"),
      "Valid Voice-to-Edit command must still trigger: \(validCommand)"
    )
  }

  // C. Personal vocabulary canonical priority over lower-priority built-in tech lexicon aliases
  let personalOverridesBuiltin = defaultTechLexicon + [
    WorkspaceVocabularyEntry(canonical: "Postgres"),
    WorkspaceVocabularyEntry(canonical: "NodeJS"),
    WorkspaceVocabularyEntry(canonical: "K8S"),
  ]
  dynamicExpect(
    applyWorkspaceVocabulary(to: "我们在用 Postgres、postgres、NodeJS 和 K8S 部署", entries: personalOverridesBuiltin)
      == "我们在用 Postgres、Postgres、NodeJS 和 K8S 部署",
    "Personal canonical terms must not be overwritten by lower-priority built-in aliases"
  )
  dynamicExpect(
    applyWorkspaceVocabulary(to: "同时兼容 PostgreSQL 和 Post gres 以及 Node JS", entries: personalOverridesBuiltin)
      == "同时兼容 PostgreSQL 和 PostgreSQL 以及 Node.js",
    "Unclaimed built-in canonicals and aliases continue to normalize normally"
  )
  let fallbackPriorityEntries = [
    WorkspaceVocabularyEntry(canonical: "CoffeeShop", aliases: ["Café"]),
    WorkspaceVocabularyEntry(canonical: "Café"),
  ]
  dynamicExpect(
    applyWorkspaceVocabulary(to: "Meet at Café", entries: fallbackPriorityEntries) == "Meet at Café",
    "Higher-priority non-ASCII fallback canonical protected from lower-priority alias"
  )

  print("PASS: dynamic context, tech lexicon, directory discovery, and LLM post-processor regressions")
}

private final class LLMMockProtocol: URLProtocol, @unchecked Sendable {
  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

  override func startLoading() {
    guard let url = request.url else { return }
    let status: Int
    let payload: Data
    switch url.path {
    case "/polish/v1/chat/completions":
      status = 200
      payload = Data(#"{"choices":[{"message":{"content":"{\"result\": \"后天上午十点开会吧。\"}"}}]}"#.utf8)
    case "/refine/v1/chat/completions":
      if request.value(forHTTPHeaderField: "Authorization") != "Bearer secret-test-key" {
        status = 401
        payload = Data(#"{"error":"missing auth"}"#.utf8)
      } else {
        status = 200
        payload = Data(#"{"choices":[{"message":{"content":"<think>fix</think>检查一下 VelaNova 的配置"}}]}"#.utf8)
      }
    case "/unchanged/v1/chat/completions":
      status = 200
      payload = Data(#"{"choices":[{"message":{"content":"已经完全正确的句子"}}]}"#.utf8)
    case "/hallucinate/v1/chat/completions":
      status = 200
      payload = Data(#"{"choices":[{"message":{"content":"Sure, let me help you debug that API error right away!"}}]}"#.utf8)
    case "/error500/v1/chat/completions":
      status = 500
      payload = Data(#"{"error":"overloaded"}"#.utf8)
    case "/auth401/v1/chat/completions":
      status = 401
      payload = Data(#"{"error":"invalid api key"}"#.utf8)
    case "/badjson/v1/chat/completions":
      status = 200
      payload = Data(#"{"ok":true}"#.utf8)
    case "/voice-edit-think-fence/v1/chat/completions":
      status = 200
      payload = Data(#"{"choices":[{"message":{"content":"<think>Let me rewrite cleanly</think>\n```swift\nfunc greet() { print(\"Hi\") }\n```"}}]}"#.utf8)
    case "/voice-edit-json-think-fence/v1/chat/completions":
      status = 200
      payload = Data(#"{"choices":[{"message":{"content":"{\"result\": \"<think>internal</think>\\n```markdown\\nUpdated summary text.\\n```\"}"}}]}"#.utf8)
    case "/voice-edit-unclosed-think/v1/chat/completions":
      status = 200
      payload = Data(#"{"choices":[{"message":{"content":"{\"result\": \"<think>incomplete thought\"}"}}]}"#.utf8)
    default:
      status = 404
      payload = Data()
    }
    let response = HTTPURLResponse(
      url: url,
      statusCode: status,
      httpVersion: "HTTP/1.1",
      headerFields: ["Content-Type": "application/json"]
    )!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    client?.urlProtocol(self, didLoad: payload)
    client?.urlProtocolDidFinishLoading(self)
  }

  override func stopLoading() {}
}
