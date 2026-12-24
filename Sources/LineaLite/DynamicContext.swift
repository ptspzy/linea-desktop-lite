import Foundation

struct CapturedContextSnapshot: Equatable, Sendable {
  let appName: String?
  let bundleIdentifier: String?
  let windowTitle: String?
  let surroundingText: String?
  let selectedText: String?
  let documentPath: String?

  init(
    appName: String?,
    bundleIdentifier: String? = nil,
    windowTitle: String?,
    surroundingText: String?,
    selectedText: String? = nil,
    documentPath: String? = nil
  ) {
    self.appName = appName
    self.bundleIdentifier = bundleIdentifier
    self.windowTitle = windowTitle
    self.surroundingText = surroundingText
    self.selectedText = selectedText
    self.documentPath = documentPath
  }

  static let empty = CapturedContextSnapshot(appName: nil, windowTitle: nil, surroundingText: nil)

  var combinedContextText: String {
    var parts: [String] = []
    if let app = appName?.trimmingCharacters(in: .whitespacesAndNewlines), !app.isEmpty {
      parts.append(app)
    }
    if let title = windowTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
      parts.append(redactedSensitiveContext(title))
    }
    if let doc = documentPath?.trimmingCharacters(in: .whitespacesAndNewlines), !doc.isEmpty {
      let url = URL(fileURLWithPath: doc)
      let fileName = url.lastPathComponent
      let parent = url.deletingLastPathComponent().lastPathComponent
      let compact = [parent, fileName].filter { !$0.isEmpty && $0 != "/" }.joined(separator: "/")
      if !compact.isEmpty { parts.append(redactedSensitiveContext(compact)) }
    }
    if let surrounding = surroundingText?.trimmingCharacters(in: .whitespacesAndNewlines), !surrounding.isEmpty {
      parts.append(redactedSensitiveContext(surrounding))
    }
    return parts.joined(separator: "\n")
  }
}

/// Curated general engineering, cloud, mobile, and AI vocabulary enabled optionally for post-ASR
/// normalization and dynamic context recall without bloating static ASR prompts.
let defaultTechLexicon: [WorkspaceVocabularyEntry] = [
  // Languages & Runtimes
  WorkspaceVocabularyEntry(canonical: "TypeScript", aliases: ["Type script"]),
  WorkspaceVocabularyEntry(canonical: "JavaScript", aliases: ["Java script"]),
  WorkspaceVocabularyEntry(canonical: "SwiftUI", aliases: ["Swift UI"]),
  WorkspaceVocabularyEntry(canonical: "Swift"),
  WorkspaceVocabularyEntry(canonical: "Python"),
  WorkspaceVocabularyEntry(canonical: "Rust"),
  WorkspaceVocabularyEntry(canonical: "Golang", aliases: ["Go lang"]),
  WorkspaceVocabularyEntry(canonical: "Kotlin"),
  WorkspaceVocabularyEntry(canonical: "Node.js", aliases: ["Node JS", "NodeJS"]),
  WorkspaceVocabularyEntry(canonical: "Deno"),
  WorkspaceVocabularyEntry(canonical: "WebAssembly", aliases: ["Web assembly", "Wasm"]),
  // Frontend & Mobile Frameworks
  WorkspaceVocabularyEntry(canonical: "React"),
  WorkspaceVocabularyEntry(canonical: "Next.js", aliases: ["Next JS", "NextJS"]),
  WorkspaceVocabularyEntry(canonical: "Vue"),
  WorkspaceVocabularyEntry(canonical: "Nuxt"),
  WorkspaceVocabularyEntry(canonical: "Svelte"),
  WorkspaceVocabularyEntry(canonical: "Flutter"),
  WorkspaceVocabularyEntry(canonical: "Tailwind", aliases: ["Tail wind"]),
  WorkspaceVocabularyEntry(canonical: "Vite"),
  WorkspaceVocabularyEntry(canonical: "Webpack", aliases: ["Web pack"]),
  WorkspaceVocabularyEntry(canonical: "ESLint", aliases: ["ES lint", "E S Lint"]),
  WorkspaceVocabularyEntry(canonical: "Prettier"),
  WorkspaceVocabularyEntry(canonical: "Vitest", aliases: ["Vi test"]),
  WorkspaceVocabularyEntry(canonical: "Playwright", aliases: ["Play wright"]),
  WorkspaceVocabularyEntry(canonical: "Storybook", aliases: ["Story book"]),
  WorkspaceVocabularyEntry(canonical: "Zustand", aliases: ["Zu stand"]),
  WorkspaceVocabularyEntry(canonical: "Redux"),
  WorkspaceVocabularyEntry(canonical: "TanStack", aliases: ["Tan stack"]),
  WorkspaceVocabularyEntry(canonical: "Riverpod", aliases: ["River pod"]),
  WorkspaceVocabularyEntry(canonical: "Electron"),
  WorkspaceVocabularyEntry(canonical: "Tauri"),
  WorkspaceVocabularyEntry(canonical: "Xcode", aliases: ["X code"]),
  WorkspaceVocabularyEntry(canonical: "TestFlight", aliases: ["Test flight"]),
  // Backend, APIs & Data
  WorkspaceVocabularyEntry(canonical: "FastAPI", aliases: ["Fast API"]),
  WorkspaceVocabularyEntry(canonical: "Spring Boot", aliases: ["SpringBoot"]),
  WorkspaceVocabularyEntry(canonical: "Django"),
  WorkspaceVocabularyEntry(canonical: "GraphQL", aliases: ["Graph QL", "Graph Q L"]),
  WorkspaceVocabularyEntry(canonical: "WebSocket", aliases: ["Web socket"]),
  WorkspaceVocabularyEntry(canonical: "WebRTC", aliases: ["Web RTC"]),
  WorkspaceVocabularyEntry(canonical: "gRPC", aliases: ["G R P C", "g RPC"]),
  WorkspaceVocabularyEntry(canonical: "Protobuf", aliases: ["Proto buf"]),
  WorkspaceVocabularyEntry(canonical: "RESTful", aliases: ["REST ful"]),
  WorkspaceVocabularyEntry(canonical: "Webhook", aliases: ["Web hook"]),
  WorkspaceVocabularyEntry(canonical: "Prisma"),
  WorkspaceVocabularyEntry(canonical: "Drizzle"),
  WorkspaceVocabularyEntry(canonical: "PostgreSQL", aliases: ["Postgres", "Post gres", "Postgres SQL"]),
  WorkspaceVocabularyEntry(canonical: "MySQL", aliases: ["My SQL"]),
  WorkspaceVocabularyEntry(canonical: "SQLite", aliases: ["SQL lite"]),
  WorkspaceVocabularyEntry(canonical: "Redis"),
  WorkspaceVocabularyEntry(canonical: "MongoDB", aliases: ["Mongo DB"]),
  WorkspaceVocabularyEntry(canonical: "ClickHouse", aliases: ["Click house"]),
  WorkspaceVocabularyEntry(canonical: "Elasticsearch", aliases: ["Elastic search"]),
  WorkspaceVocabularyEntry(canonical: "Kafka"),
  WorkspaceVocabularyEntry(canonical: "RabbitMQ", aliases: ["Rabbit MQ"]),
  WorkspaceVocabularyEntry(canonical: "RocketMQ", aliases: ["Rocket MQ"]),
  // Infrastructure, Cloud & Observability
  WorkspaceVocabularyEntry(canonical: "Docker"),
  WorkspaceVocabularyEntry(canonical: "Kubernetes", aliases: ["K 8 s", "K8S"]),
  WorkspaceVocabularyEntry(canonical: "Terraform", aliases: ["Terra form"]),
  WorkspaceVocabularyEntry(canonical: "Nginx"),
  WorkspaceVocabularyEntry(canonical: "Cloudflare", aliases: ["Cloud flare"]),
  WorkspaceVocabularyEntry(canonical: "Vercel"),
  WorkspaceVocabularyEntry(canonical: "Supabase", aliases: ["Supa base", "Super base"]),
  WorkspaceVocabularyEntry(canonical: "Firebase", aliases: ["Fire base"]),
  WorkspaceVocabularyEntry(canonical: "AWS", aliases: ["A W S"]),
  WorkspaceVocabularyEntry(canonical: "GCP", aliases: ["G C P"]),
  WorkspaceVocabularyEntry(canonical: "GitHub", aliases: ["Git hub"]),
  WorkspaceVocabularyEntry(canonical: "GitLab", aliases: ["Git lab"]),
  WorkspaceVocabularyEntry(canonical: "GitHub Actions", aliases: ["Github actions"]),
  WorkspaceVocabularyEntry(canonical: "ArgoCD", aliases: ["Argo CD"]),
  WorkspaceVocabularyEntry(canonical: "Jenkins"),
  WorkspaceVocabularyEntry(canonical: "Grafana", aliases: ["Gra fana", "Graphana"]),
  WorkspaceVocabularyEntry(canonical: "Prometheus"),
  WorkspaceVocabularyEntry(canonical: "Sentry"),
  WorkspaceVocabularyEntry(canonical: "Datadog", aliases: ["Data dog"]),
  WorkspaceVocabularyEntry(canonical: "OpenTelemetry", aliases: ["Open telemetry"]),
  WorkspaceVocabularyEntry(canonical: "Homebrew", aliases: ["Home brew"]),
  WorkspaceVocabularyEntry(canonical: "pnpm", aliases: ["P N P M"]),
  WorkspaceVocabularyEntry(canonical: "macOS", aliases: ["Mac OS", "mac OS"]),
  WorkspaceVocabularyEntry(canonical: "Linux"),
  // AI, LLMs & Developer Tools
  WorkspaceVocabularyEntry(canonical: "Claude Code", aliases: ["Cloud Code", "Claud Code", "Claude code"]),
  WorkspaceVocabularyEntry(canonical: "Claude"),
  WorkspaceVocabularyEntry(canonical: "Codex", aliases: ["Code X", "CodeX"]),
  WorkspaceVocabularyEntry(canonical: "OpenAI", aliases: ["Open AI"]),
  WorkspaceVocabularyEntry(canonical: "Anthropic"),
  WorkspaceVocabularyEntry(canonical: "ChatGPT", aliases: ["Chat GPT"]),
  WorkspaceVocabularyEntry(canonical: "Gemini"),
  WorkspaceVocabularyEntry(canonical: "DeepSeek", aliases: ["Deep seek"]),
  WorkspaceVocabularyEntry(canonical: "Qwen"),
  WorkspaceVocabularyEntry(canonical: "Ollama"),
  WorkspaceVocabularyEntry(canonical: "vLLM", aliases: ["v LLM", "V L L M"]),
  WorkspaceVocabularyEntry(canonical: "GGUF", aliases: ["G G U F"]),
  WorkspaceVocabularyEntry(canonical: "LoRA", aliases: ["L o R A"]),
  WorkspaceVocabularyEntry(canonical: "RAG", aliases: ["R A G"]),
  WorkspaceVocabularyEntry(canonical: "MCP", aliases: ["M C P"]),
  WorkspaceVocabularyEntry(canonical: "Antigravity", aliases: ["Anti gravity"]),
  WorkspaceVocabularyEntry(canonical: "Windsurf", aliases: ["Wind surf"]),
  WorkspaceVocabularyEntry(canonical: "Cursor"),
  WorkspaceVocabularyEntry(canonical: "Ghostty"),
  WorkspaceVocabularyEntry(canonical: "Zed"),
  WorkspaceVocabularyEntry(canonical: "Linear"),
  WorkspaceVocabularyEntry(canonical: "Raycast", aliases: ["Ray cast"]),
  WorkspaceVocabularyEntry(canonical: "Obsidian"),
  WorkspaceVocabularyEntry(canonical: "Kimi"),
  WorkspaceVocabularyEntry(canonical: "Figma"),
  WorkspaceVocabularyEntry(canonical: "Notion"),
  WorkspaceVocabularyEntry(canonical: "Postman", aliases: ["Post man"]),
  WorkspaceVocabularyEntry(canonical: "Apifox", aliases: ["API fox"]),
  WorkspaceVocabularyEntry(canonical: "Feishu"),
  // Auth, Payments, Growth & Architecture
  WorkspaceVocabularyEntry(canonical: "OAuth", aliases: ["O Auth"]),
  WorkspaceVocabularyEntry(canonical: "JWT", aliases: ["J W T"]),
  WorkspaceVocabularyEntry(canonical: "SSO", aliases: ["S S O"]),
  WorkspaceVocabularyEntry(canonical: "HTTPS"),
  WorkspaceVocabularyEntry(canonical: "CORS", aliases: ["C O R S"]),
  WorkspaceVocabularyEntry(canonical: "CSRF", aliases: ["C S R F"]),
  WorkspaceVocabularyEntry(canonical: "StoreKit", aliases: ["Store kit", "Store Kit"]),
  WorkspaceVocabularyEntry(canonical: "Paywall", aliases: ["Pay wall"]),
  WorkspaceVocabularyEntry(canonical: "Stripe"),
  WorkspaceVocabularyEntry(canonical: "PayPal", aliases: ["Pay pal"]),
  WorkspaceVocabularyEntry(canonical: "Apple Pay", aliases: ["ApplePay"]),
  WorkspaceVocabularyEntry(canonical: "Google Pay", aliases: ["GooglePay"]),
  WorkspaceVocabularyEntry(canonical: "AppsFlyer", aliases: ["Apps flyer", "AppFlyer", "App flyer"]),
  WorkspaceVocabularyEntry(canonical: "Amplitude"),
  WorkspaceVocabularyEntry(canonical: "Mixpanel", aliases: ["Mix panel"]),
  WorkspaceVocabularyEntry(canonical: "PostHog", aliases: ["Post hog"]),
  WorkspaceVocabularyEntry(canonical: "Meta Pixel", aliases: ["Meta pixel"]),
  WorkspaceVocabularyEntry(canonical: "Monorepo", aliases: ["Mono repo"]),
  WorkspaceVocabularyEntry(canonical: "Worktree", aliases: ["Work tree"]),
  WorkspaceVocabularyEntry(canonical: "CI/CD", aliases: ["CI CD", "C I C D"]),
  WorkspaceVocabularyEntry(canonical: "DevOps", aliases: ["Dev ops"]),
  WorkspaceVocabularyEntry(canonical: "BFF", aliases: ["B F F"]),
  WorkspaceVocabularyEntry(canonical: "SaaS", aliases: ["S a a S"]),
  WorkspaceVocabularyEntry(canonical: "SSR", aliases: ["S S R"]),
  WorkspaceVocabularyEntry(canonical: "PWA", aliases: ["P W A"]),
  WorkspaceVocabularyEntry(canonical: "SDK", aliases: ["S D K"]),
  WorkspaceVocabularyEntry(canonical: "CLI", aliases: ["C L I"]),
  WorkspaceVocabularyEntry(canonical: "API", aliases: ["A P I"]),
  WorkspaceVocabularyEntry(canonical: "SQL", aliases: ["S Q L"]),
  WorkspaceVocabularyEntry(canonical: "ORM", aliases: ["O R M"]),
  WorkspaceVocabularyEntry(canonical: "JSON"),
  WorkspaceVocabularyEntry(canonical: "YAML"),
  WorkspaceVocabularyEntry(canonical: "TOML"),
  WorkspaceVocabularyEntry(canonical: "CDN", aliases: ["C D N"]),
  WorkspaceVocabularyEntry(canonical: "DNS", aliases: ["D N S"]),
  WorkspaceVocabularyEntry(canonical: "VPC", aliases: ["V P C"]),
  WorkspaceVocabularyEntry(canonical: "WAF", aliases: ["W A F"]),
  WorkspaceVocabularyEntry(canonical: "QPS", aliases: ["Q P S"]),
  WorkspaceVocabularyEntry(canonical: "TPS", aliases: ["T P S"]),
  WorkspaceVocabularyEntry(canonical: "OOM", aliases: ["O O M"]),
  WorkspaceVocabularyEntry(canonical: "SKU", aliases: ["S K U"]),
  WorkspaceVocabularyEntry(canonical: "SLA", aliases: ["S L A"]),
  WorkspaceVocabularyEntry(canonical: "UTM", aliases: ["U T M"]),
  WorkspaceVocabularyEntry(canonical: "SEO", aliases: ["S E O"]),
  WorkspaceVocabularyEntry(canonical: "P95"),
  WorkspaceVocabularyEntry(canonical: "P99"),
  WorkspaceVocabularyEntry(canonical: "Pytest", aliases: ["Py test"]),
  WorkspaceVocabularyEntry(canonical: "Code Review"),
  WorkspaceVocabularyEntry(canonical: "Pull Request"),
  WorkspaceVocabularyEntry(canonical: "Feature Flag"),
]

/// Tracks recently spoken or corrected vocabulary canonicals so active conversation topics
/// stay pinned at the top of the dynamic ASR context prompt.
final class RecentVocabularyTracker {
  private struct Entry {
    let canonical: String
    var lastSeen: Date
  }

  private let ttl: TimeInterval
  private let limit: Int
  private var items: [String: Entry] = [:]

  init(ttl: TimeInterval = 15 * 60, limit: Int = 32) {
    self.ttl = ttl
    self.limit = limit
  }

  func recordBoost(_ canonical: String, now: Date = Date()) {
    let trimmed = fastTrimWhitespacesAndNewlines(canonical)
    guard (2...128).contains(trimmed.count) else { return }
    items[trimmed.lowercased()] = Entry(canonical: trimmed, lastSeen: now)
    prune(now: now)
  }

  func recordMatches(in transcript: String, entries: [WorkspaceVocabularyEntry], now: Date = Date()) {
    guard !transcript.isEmpty, !entries.isEmpty else { return }
    let lowerTranscript = transcript.lowercased()
    let haystackUTF8 = Array(lowerTranscript.utf8)
    let haystackHasCombining = hasCombiningMarks(lowerTranscript)
    let filter = BigramFilter(bytes: haystackUTF8)
    let pool = dynamicPoolCache.pool(for: entries)

    for entry in pool where entry.isValidRecentTerm {
      let matched: Bool
      if haystackHasCombining || entry.trimmedNeedsFallback {
        matched = containsStandaloneTermFallback(entry.trimmedLower, in: lowerTranscript)
      } else if !filter.mayContain(bit1: entry.trimmedBit1, bit2: entry.trimmedBit2) {
        matched = false
      } else {
        matched = utf8ContainsStandalone(entry.trimmedLowerUTF8, in: haystackUTF8)
      }
      if matched {
        items[entry.trimmedLower] = Entry(canonical: entry.trimmedCanonical, lastSeen: now)
      }
    }
    prune(now: now)
  }

  func activeTerms(now: Date = Date()) -> [String] {
    prune(now: now)
    return items.values
      .sorted { $0.lastSeen > $1.lastSeen }
      .map(\.canonical)
  }

  private func prune(now: Date) {
    guard !items.isEmpty else { return }
    var expiredKeys: [String] = []
    for (key, entry) in items where now.timeIntervalSince(entry.lastSeen) > ttl {
      expiredKeys.append(key)
    }
    for key in expiredKeys {
      items.removeValue(forKey: key)
    }
    if items.count > limit {
      let sorted = items.sorted { $0.value.lastSeen > $1.value.lastSeen }
      for pair in sorted.dropFirst(limit) {
        items.removeValue(forKey: pair.key)
      }
    }
  }

  private func containsStandaloneTermFallback(_ term: String, in lowerText: String) -> Bool {
    var searchStart = lowerText.startIndex
    while searchStart < lowerText.endIndex,
          let range = lowerText.range(of: term, range: searchStart..<lowerText.endIndex) {
      let leftClear = range.lowerBound == lowerText.startIndex
        || !isASCIIIdentifierChar(lowerText[lowerText.index(before: range.lowerBound)])
      let rightClear = range.upperBound == lowerText.endIndex
        || !isASCIIIdentifierChar(lowerText[range.upperBound])
      if leftClear && rightClear { return true }
      searchStart = lowerText.index(after: range.lowerBound)
    }
    return false
  }
}

private let contextStopWords: Set<String> = [
  "the", "and", "for", "with", "from", "that", "this", "have", "will", "your", "http", "https",
  "www", "com", "org", "net", "html", "true", "false", "null", "none", "undefined", "todo",
  "note", "file", "edit", "view", "help", "window", "chrome", "safari", "finder", "terminal",
  "iterm", "iterm2", "notes", "mail", "messages", "slack", "zoom", "preview", "settings",
  "localhost", "index", "main", "readme", "untitled", "document", "page", "tab", "new",
  "utf", "utf-8", "png", "jpg", "jpeg", "gif", "svg", "pdf", "txt", "log", "tmp", "usr", "var",
  "node_modules", "dist", "build", "target", "vendor", "public", "assets", "static", "archive",
  "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
  "january", "february", "march", "april", "june", "july", "august", "september", "october", "november", "december",
  "hello", "thanks", "please", "sorry", "today", "tomorrow", "yesterday", "morning", "evening",
  "project", "workspace", "folder", "window", "screen", "system", "update", "search", "inbox",
  "redacted",
]

private let contextCodeExtensions: Set<String> = [
  "ts", "tsx", "js", "jsx", "swift", "py", "go", "rs", "dart", "md", "json", "yaml", "yml",
  "toml", "css", "scss", "vue", "kt", "java", "c", "cpp", "cc", "h", "hpp", "sh", "sql",
  "rb", "php", "proto", "html", "xml", "plist",
]

private let contextIgnoredAssetExtensions: Set<String> = [
  "pdf", "txt", "log", "png", "jpg", "jpeg", "gif", "svg", "webp", "heic", "zip", "tar", "gz",
  "dmg", "pkg", "csv", "xlsx", "docx", "pptx", "mp3", "mp4", "mov", "wav",
]

private let contextDomainTLDs: Set<String> = [
  "com", "org", "net", "io", "dev", "ai", "cn", "co", "app", "edu", "gov", "me", "tv",
]

private let genericIdentifierStemStopWords: Set<String> = [
  "core", "data", "test", "tests", "user", "users", "main", "view", "views", "code", "base",
  "open", "file", "files", "line", "page", "home", "root", "util", "utils", "common", "shared",
  "client", "server", "service", "services", "helper", "helpers", "config", "model", "models",
  "store", "state", "index", "item", "items", "list", "text", "info", "type", "types", "manager",
]

private struct SensitiveContextRule: Sendable {
  let expression: NSRegularExpression
  let template: String

  init(_ pattern: String, template: String = "[REDACTED]") {
    self.expression = try! NSRegularExpression(pattern: pattern)
    self.template = template
  }
}

private let sensitiveContextRedactionRules: [SensitiveContextRule] = [
  // JWT tokens (3 dot-separated base64url segments starting with eyJ)
  SensitiveContextRule(#"(?<![A-Za-z0-9_-])eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"#),
  // OpenAI / Anthropic / Stripe secret keys
  SensitiveContextRule(#"(?<![A-Za-z0-9-])sk-[A-Za-z0-9_-]{16,}"#),
  SensitiveContextRule(#"(?<![A-Za-z0-9_])(?:sk|rk)_(?:live|test)_[A-Za-z0-9]{16,}"#),
  // GitHub classic & fine-grained tokens
  SensitiveContextRule(#"(?<![A-Za-z0-9_])gh[pousr]_[A-Za-z0-9_]{16,}"#),
  SensitiveContextRule(#"(?<![A-Za-z0-9_])github_pat_[A-Za-z0-9_]{20,}"#),
  // AWS access key IDs
  SensitiveContextRule(#"(?<![A-Za-z0-9])(?:AKIA|ASIA)[0-9A-Z]{16}(?![A-Za-z0-9])"#),
  // Google API keys
  SensitiveContextRule(#"(?<![A-Za-z0-9])AIza[0-9A-Za-z_-]{20,}"#),
  // Slack tokens
  SensitiveContextRule(#"(?<![A-Za-z0-9])xox[baprs]-[0-9A-Za-z-]{10,}"#),
  // Authorization Bearer tokens
  SensitiveContextRule(#"(?i)\bBearer\s+(?!\[REDACTED\])[A-Za-z0-9._~+/=-]{6,}"#, template: "Bearer [REDACTED]"),
  // Quoted & unquoted credential assignments (password=..., api_key=..., access_token=..., etc.)
  SensitiveContextRule(
    #"(?i)(\b[A-Za-z0-9_.-]*(?:password|passwd|client_secret|api[_-]?key|access[_-]?token|auth[_-]?token|secret[_-]?key|private[_-]?key)["']?\s*[:=]\s*)(?:"(?!\[REDACTED\]")[^"\r\n]{1,256}"|'(?!\[REDACTED\]')[^'\r\n]{1,256}')"#,
    template: #"$1"[REDACTED]""#
  ),
  SensitiveContextRule(
    #"(?i)(\b[A-Za-z0-9_.-]*(?:password|passwd|client_secret|api[_-]?key|access[_-]?token|auth[_-]?token|secret[_-]?key|private[_-]?key)\s*[:=]\s*)(?!\[REDACTED\])([^\s&;,"'`)\]}]+)"#,
    template: "$1[REDACTED]"
  ),
]

/// Strips obvious API keys, access tokens, JWTs, Bearer headers, and password assignments from
/// screen/window context before extracting hotwords or attaching context to LLM requests.
func redactedSensitiveContext(_ text: String) -> String {
  guard !text.isEmpty else { return text }
  return autoreleasepool {
    var current = text
    for rule in sensitiveContextRedactionRules {
      let range = NSRange(current.startIndex..<current.endIndex, in: current)
      current = rule.expression.stringByReplacingMatches(
        in: current,
        range: range,
        withTemplate: rule.template
      )
    }
    return current
  }
}

/// Extracts distinctive technical identifiers, CamelCase product names, hyphen/underscore slugs,
/// and acronyms directly visible in the active window title or focused input box.
func extractContextIdentifiers(from text: String, maxCount: Int = 12) -> [String] {
  guard !text.isEmpty, maxCount > 0 else { return [] }
  let text = redactedSensitiveContext(text)
  var seen = Set<String>()
  var results: [String] = []
  results.reserveCapacity(min(maxCount, 12))
  var index = text.startIndex
  while index < text.endIndex && results.count < maxCount {
    if isContextTokenChar(text[index]) {
      let start = index
      while index < text.endIndex && isContextTokenChar(text[index]) {
        index = text.index(after: index)
      }
      var slice = text[start..<index]
      while let first = slice.first, first == "." || first == "-" || first == "_" {
        slice = slice.dropFirst()
      }
      while let last = slice.last, last == "." || last == "-" || last == "_" {
        slice = slice.dropLast()
      }
      if let dot = slice.lastIndex(of: ".") {
        let ext = slice[slice.index(after: dot)...].lowercased()
        if contextIgnoredAssetExtensions.contains(ext) {
          continue
        }
        let preserveDottedFramework = ext == "js" && slice.first?.isUppercase == true
        if !preserveDottedFramework && contextDomainTLDs.contains(ext) {
          continue
        }
        if !preserveDottedFramework && contextCodeExtensions.contains(ext) {
          let stem = slice[..<dot]
          // Keep full filename.ext for single-word code/config files (e.g. tsconfig.json, Cargo.toml)
          // while stripping extension for already-distinctive identifiers (e.g. user_id.ts -> user_id).
          if stem.utf8.count >= 2 && isDistinctiveIdentifier(String(stem)) {
            slice = stem
          }
        }
      }
      let count = slice.utf8.count
      guard (2...48).contains(count) else { continue }
      let raw = String(slice)
      let lower = raw.lowercased()
      guard !contextStopWords.contains(lower),
            isDistinctiveIdentifier(raw),
            seen.insert(lower).inserted else { continue }
      results.append(raw)
    } else {
      index = text.index(after: index)
    }
  }
  return results
}

private struct BigramFilter {
  private var words: [UInt64]

  init(bytes: [UInt8]) {
    var words = Array(repeating: UInt64(0), count: 32)
    let count = bytes.count
    if count >= 2 {
      for i in 0..<(count - 1) {
        let bit = Self.bigramBit(bytes[i], bytes[i + 1])
        words[bit >> 6] |= (UInt64(1) << (bit & 63))
      }
    }
    self.words = words
  }

  @inline(__always)
  static func bigramBit(_ b0: UInt8, _ b1: UInt8) -> Int {
    (((Int(b0) &* 31) ^ Int(b1)) & 2047)
  }

  @inline(__always)
  static func bits(for bytes: [UInt8]) -> (Int, Int) {
    let count = bytes.count
    guard count >= 2 else { return (-1, -1) }
    let b1 = bigramBit(bytes[0], bytes[1])
    let b2 = count >= 3 ? bigramBit(bytes[count - 2], bytes[count - 1]) : -1
    return (b1, b2)
  }

  @inline(__always)
  func mayContain(bit1: Int, bit2: Int) -> Bool {
    if bit1 >= 0 && (words[bit1 >> 6] & (UInt64(1) << (bit1 & 63))) == 0 {
      return false
    }
    if bit2 >= 0 && (words[bit2 >> 6] & (UInt64(1) << (bit2 & 63))) == 0 {
      return false
    }
    return true
  }
}

private struct PrecomputedDynamicAlias: Sendable {
  let lower: String
  let utf8: [UInt8]
  let bit1: Int
  let bit2: Int
  let needsFallback: Bool
}

private struct PrecomputedDynamicEntry: Sendable {
  let canonical: String
  let lowerCanonical: String
  let lowerCanonicalUTF8: [UInt8]
  let canonicalBit1: Int
  let canonicalBit2: Int
  let canonicalNeedsFallback: Bool
  let trimmedCanonical: String
  let trimmedLower: String
  let trimmedLowerUTF8: [UInt8]
  let trimmedBit1: Int
  let trimmedBit2: Int
  let trimmedNeedsFallback: Bool
  let isValidRecentTerm: Bool
  let aliases: [PrecomputedDynamicAlias]
  let stems: [String]

  init(_ entry: WorkspaceVocabularyEntry) {
    let canonical = entry.canonical
    let lowerCanonical = canonical.lowercased()
    let lowerCanonicalUTF8 = Array(lowerCanonical.utf8)
    let (cBit1, cBit2) = BigramFilter.bits(for: lowerCanonicalUTF8)
    let cFallback = hasCombiningMarks(lowerCanonical)

    let trimmed = fastTrimWhitespacesAndNewlines(canonical)
    let trimmedSame = (trimmed == canonical)
    let trimmedLower = trimmedSame ? lowerCanonical : trimmed.lowercased()
    let trimmedLowerUTF8 = trimmedSame ? lowerCanonicalUTF8 : Array(trimmedLower.utf8)
    let (tBit1, tBit2) = trimmedSame ? (cBit1, cBit2) : BigramFilter.bits(for: trimmedLowerUTF8)
    let tFallback = trimmedSame ? cFallback : hasCombiningMarks(trimmedLower)

    self.canonical = canonical
    self.lowerCanonical = lowerCanonical
    self.lowerCanonicalUTF8 = lowerCanonicalUTF8
    self.canonicalBit1 = cBit1
    self.canonicalBit2 = cBit2
    self.canonicalNeedsFallback = cFallback
    self.trimmedCanonical = trimmed
    self.trimmedLower = trimmedLower
    self.trimmedLowerUTF8 = trimmedLowerUTF8
    self.trimmedBit1 = tBit1
    self.trimmedBit2 = tBit2
    self.trimmedNeedsFallback = tFallback
    self.isValidRecentTerm = (2...128).contains(trimmed.count)
    self.aliases = entry.aliases.map { alias in
      let lower = alias.lowercased()
      let utf8 = Array(lower.utf8)
      let (b1, b2) = BigramFilter.bits(for: utf8)
      return PrecomputedDynamicAlias(
        lower: lower,
        utf8: utf8,
        bit1: b1,
        bit2: b2,
        needsFallback: hasCombiningMarks(lower)
      )
    }
    self.stems = identifierStems(lowerCanonical)
  }
}

private final class DynamicPoolCache: @unchecked Sendable {
  private let lock = NSLock()
  private let maxEntries = 16
  private var cache: [(entries: [WorkspaceVocabularyEntry], pool: [PrecomputedDynamicEntry])] = []

  func pool(for entries: [WorkspaceVocabularyEntry]) -> [PrecomputedDynamicEntry] {
    guard !entries.isEmpty else { return [] }
    lock.lock()
    for i in cache.indices {
      if cache[i].entries.count == entries.count && cache[i].entries == entries {
        let hit = cache[i].pool
        if i != 0 {
          let item = cache.remove(at: i)
          cache.insert(item, at: 0)
        }
        lock.unlock()
        return hit
      }
    }
    lock.unlock()

    let built = entries.map(PrecomputedDynamicEntry.init)

    lock.lock()
    if let existingIdx = cache.firstIndex(where: { $0.entries.count == entries.count && $0.entries == entries }) {
      let existing = cache[existingIdx].pool
      if existingIdx != 0 {
        let item = cache.remove(at: existingIdx)
        cache.insert(item, at: 0)
      }
      lock.unlock()
      return existing
    }
    cache.insert((entries, built), at: 0)
    if cache.count > maxEntries {
      cache.removeLast(cache.count - maxEntries)
    }
    lock.unlock()
    return built
  }
}

private let dynamicPoolCache = DynamicPoolCache()

/// Dynamically selects the highest-signal ASR context terms (within Qwen3-ASR's optimal ~28-term
/// attention budget) from potentially hundreds or thousands of personal, workspace, and built-in terms.
/// - `unconditionalPersonalLimit`: Optional cap on blind Tier-4 personal terms (useful in non-dev chat apps
///   so unrelated niche project names never bias ASR logits away from common words like `macOS`).
/// - `includeWorkspaceInTier4`: Whether to backfill remaining slots with scraped workspace terms & branch prefixes.
func selectDynamicRecognitionHotwords(
  context: CapturedContextSnapshot,
  recentTerms: [String],
  branchHotwords: [String],
  personalEntries: [WorkspaceVocabularyEntry],
  workspaceEntries: [WorkspaceVocabularyEntry],
  techLexiconEntries: [WorkspaceVocabularyEntry],
  maxCount: Int = qwenPromptHotwordLimit,
  unconditionalPersonalLimit: Int? = nil,
  includeWorkspaceInTier4: Bool = true
) -> [String] {
  guard maxCount > 0 else { return [] }
  var selected: [String] = []
  selected.reserveCapacity(maxCount)
  var seen = Set<String>()
  seen.reserveCapacity(maxCount * 2)

  func appendUnique(_ term: String, cap: Int? = nil) {
    guard selected.count < maxCount else { return }
    let trimmed = fastTrimWhitespacesAndNewlines(term)
    guard (2...64).contains(trimmed.count) else { return }
    if let cap, selected.count >= cap { return }
    let key = trimmed.lowercased()
    guard seen.insert(key).inserted else { return }
    selected.append(trimmed)
  }

  let contextText = context.combinedContextText
  let lowerContext = contextText.lowercased()

  // Tier 1: Vocabulary entries directly referenced (standalone word boundaries!) or stem-related to active screen.
  if !lowerContext.isEmpty {
    let contextIdentifiers = extractContextIdentifiers(from: contextText, maxCount: 12)
    let contextStems = Set(contextIdentifiers.flatMap { identifierStems($0.lowercased()) })
    let haystackUTF8 = Array(lowerContext.utf8)
    let haystackHasCombining = hasCombiningMarks(lowerContext)
    let filter = BigramFilter(bytes: haystackUTF8)

    let pools = [
      dynamicPoolCache.pool(for: personalEntries),
      dynamicPoolCache.pool(for: workspaceEntries),
      dynamicPoolCache.pool(for: techLexiconEntries),
    ]

    var scoredHits: [(canonical: String, score: Int, order: Int)] = []
    var order = 0
    for pool in pools {
      for entry in pool {
        var score = 0
        let canonicalMatched: Bool
        if haystackHasCombining || entry.canonicalNeedsFallback {
          canonicalMatched = containsStandaloneContextTerm(entry.lowerCanonical, in: lowerContext)
        } else if !filter.mayContain(bit1: entry.canonicalBit1, bit2: entry.canonicalBit2) {
          canonicalMatched = false
        } else {
          canonicalMatched = utf8ContainsStandalone(entry.lowerCanonicalUTF8, in: haystackUTF8)
        }

        if canonicalMatched {
          score = 10
        } else if !entry.aliases.isEmpty {
          for alias in entry.aliases {
            let aliasMatched: Bool
            if haystackHasCombining || alias.needsFallback {
              aliasMatched = containsStandaloneContextTerm(alias.lower, in: lowerContext)
            } else if !filter.mayContain(bit1: alias.bit1, bit2: alias.bit2) {
              aliasMatched = false
            } else {
              aliasMatched = utf8ContainsStandalone(alias.utf8, in: haystackUTF8)
            }
            if aliasMatched {
              score = 8
              break
            }
          }
        }
        if score == 0 && !contextStems.isEmpty && !entry.stems.isEmpty {
          for stem in entry.stems where contextStems.contains(stem) {
            score = 5
            break
          }
        }
        if score > 0 {
          scoredHits.append((entry.canonical, score, order))
        }
        order += 1
      }
    }
    scoredHits.sort {
      if $0.score != $1.score { return $0.score > $1.score }
      return $0.order < $1.order
    }
    let contextHitBudget = min(maxCount, 10)
    for hit in scoredHits where selected.count < contextHitBudget {
      appendUnique(hit.canonical)
    }
    // Also inject unseen distinctive identifiers visible right on screen (up to 4 extra slots).
    let unseenCap = min(maxCount, selected.count + 4)
    for identifier in contextIdentifiers where selected.count < unseenCap {
      appendUnique(identifier)
    }
  }

  // Tier 2: Active Git branches (up to 2 slots, only when in dev/workspace context).
  if includeWorkspaceInTier4 {
    for branch in branchHotwords.prefix(2) {
      appendUnique(branch)
    }
  }

  // Tier 3: Recently spoken / recently corrected hot terms (up to 8 additional slots).
  let recentCap = min(maxCount, selected.count + 8)
  for recent in recentTerms where selected.count < recentCap {
    appendUnique(recent)
  }

  // Tier 4: User's top-priority personal terms (optionally capped in non-dev apps to prevent cross-domain bias).
  let tier4PersonalCap = unconditionalPersonalLimit.map { min(maxCount, selected.count + max(0, $0)) } ?? maxCount
  for entry in personalEntries where selected.count < tier4PersonalCap {
    appendUnique(entry.canonical)
  }
  if includeWorkspaceInTier4 {
    for entry in workspaceEntries where selected.count < maxCount {
      appendUnique(entry.canonical)
    }
    for branch in branchHotwords.dropFirst(2) where selected.count < maxCount {
      appendUnique(branch)
    }
    for branch in defaultBranchHotwords where selected.count < maxCount {
      appendUnique(branch)
    }
  }
  return selected
}

struct LLMGlossarySelection: Equatable, Sendable {
  let terms: [String]
  /// True ONLY when at least one glossary entry matched or closely approximated a token in the
  /// actual draft transcript (so unrelated screen/recent/branch terms never defeat 0ms fast-path!).
  let hasTranscriptMatch: Bool
}

/// Builds a tight, high-precision glossary specifically for the LLM post-processor.
/// Unlike ASR hotwords, the LLM already has the draft `transcript`, so we NEVER blindly dump
/// unrelated Tier-4 personal/workspace terms that cause small 1.7B–3B models to hallucinate proper nouns.
func selectLLMGlossary(
  transcript: String,
  context: CapturedContextSnapshot,
  recentTerms: [String],
  branchHotwords: [String],
  personalEntries: [WorkspaceVocabularyEntry],
  workspaceEntries: [WorkspaceVocabularyEntry],
  techLexiconEntries: [WorkspaceVocabularyEntry],
  maxCount: Int = 14
) -> [String] {
  selectLLMGlossaryDetailed(
    transcript: transcript,
    context: context,
    recentTerms: recentTerms,
    branchHotwords: branchHotwords,
    personalEntries: personalEntries,
    workspaceEntries: workspaceEntries,
    techLexiconEntries: techLexiconEntries,
    maxCount: maxCount
  ).terms
}

func selectLLMGlossaryDetailed(
  transcript: String,
  context: CapturedContextSnapshot,
  recentTerms: [String],
  branchHotwords: [String],
  personalEntries: [WorkspaceVocabularyEntry],
  workspaceEntries: [WorkspaceVocabularyEntry],
  techLexiconEntries: [WorkspaceVocabularyEntry],
  maxCount: Int = 14
) -> LLMGlossarySelection {
  guard maxCount > 0 else { return LLMGlossarySelection(terms: [], hasTranscriptMatch: false) }
  var selected: [String] = []
  selected.reserveCapacity(maxCount)
  var seen = Set<String>()
  var hasTranscriptMatch = false

  @discardableResult
  func appendUnique(_ term: String, cap: Int? = nil) -> Bool {
    guard selected.count < maxCount else { return false }
    let trimmed = fastTrimWhitespacesAndNewlines(term)
    guard (2...64).contains(trimmed.count) else { return false }
    if let cap, selected.count >= cap { return false }
    guard seen.insert(trimmed.lowercased()).inserted else { return false }
    selected.append(trimmed)
    return true
  }

  let isDevContext = isCodeEditorApp(appName: context.appName, bundleIdentifier: context.bundleIdentifier)
    || !paragraphFormattingAllowed(appName: context.appName, bundleIdentifier: context.bundleIdentifier)

  // 1. Screen/window matched terms (highest signal, up to 6).
  let contextTerms = selectDynamicRecognitionHotwords(
    context: context,
    recentTerms: [],
    branchHotwords: [],
    personalEntries: personalEntries,
    workspaceEntries: workspaceEntries,
    techLexiconEntries: techLexiconEntries,
    maxCount: min(6, maxCount),
    unconditionalPersonalLimit: 0,
    includeWorkspaceInTier4: false
  )
  for term in contextTerms {
    appendUnique(term)
  }

  // 2. Transcript-relevant vocabulary candidates (exact/alias/non-dictionary fuzzy/contiguous CJK hint, up to 8).
  // `hasTranscriptMatch` is set ONLY when the transcript contains an alias, wrong-cased canonical,
  // fuzzy Latin typo, or CJK phonetic overlap — so already-exact canonical terms (e.g. "Redis" or "macOS")
  // keep the 0 ms fast-path active on short clean utterances while still appearing in `terms` if LLM runs.
  let lowerTranscript = transcript.lowercased()
  let transcriptTokens = extractLatinWords(from: lowerTranscript)
  let transcriptHasHan = transcript.unicodeScalars.contains { $0.properties.isIdeographic }
  let allEntries = personalEntries + workspaceEntries + techLexiconEntries
  let candidateCap = min(maxCount, selected.count + 8)
  for entry in allEntries where selected.count < candidateCap {
    let canonical = entry.canonical
    let lowerCanonical = canonical.lowercased()
    if containsStandaloneContextTerm(lowerCanonical, in: lowerTranscript) {
      if !containsStandaloneContextTerm(canonical, in: transcript) {
        hasTranscriptMatch = true
      }
      appendUnique(canonical)
      continue
    }
    if entry.aliases.contains(where: { containsStandaloneContextTerm($0.lowercased(), in: lowerTranscript) }) {
      hasTranscriptMatch = true
      appendUnique(canonical)
      continue
    }
    if !transcriptTokens.isEmpty {
      let compactCanonical = lowerCanonical.filter { $0.isLetter || $0.isNumber }
      if compactCanonical.count >= 5,
         transcriptTokens.contains(where: { tok in
           isCloseLatinGlossaryCandidate(token: tok, canonicalCompact: compactCanonical)
         }) {
        if !containsStandaloneContextTerm(canonical, in: transcript) {
          hasTranscriptMatch = true
        }
        appendUnique(canonical)
        continue
      }
    }
    // Require a contiguous >=2-char CJK substring from an explicit Chinese phonetic hint (never scattered chars).
    if transcriptHasHan && !entry.phonetics.isEmpty {
      if hasContiguousCJKPhoneticOverlap(phonetics: entry.phonetics, in: transcript) {
        hasTranscriptMatch = true
        appendUnique(canonical)
        continue
      }
    }
  }

  func isTermRelevantToTranscript(_ term: String) -> Bool {
    let trimmed = fastTrimWhitespacesAndNewlines(term)
    guard (2...64).contains(trimmed.count) else { return false }
    let lowerTerm = trimmed.lowercased()
    if containsStandaloneContextTerm(lowerTerm, in: lowerTranscript) {
      return true
    }
    let compact = lowerTerm.filter { $0.isLetter || $0.isNumber }
    if compact.count >= 5,
       transcriptTokens.contains(where: { isCloseLatinGlossaryCandidate(token: $0, canonicalCompact: compact) }) {
      return true
    }
    if transcriptHasHan && hasContiguousCJKPhoneticOverlap(phonetics: [trimmed], in: transcript) {
      return true
    }
    return false
  }

  // 3. Active Git branch ONLY when inside IDE/Terminal AND relevant to transcript (up to 2).
  if isDevContext {
    let branchCap = min(maxCount, selected.count + 2)
    for branch in branchHotwords where selected.count < branchCap {
      let segments = branch.split(whereSeparator: { $0 == "/" || $0 == "-" || $0 == "_" }).map(String.init)
      let relevant = isTermRelevantToTranscript(branch)
        || segments.contains(where: { $0.count >= 4 && isTermRelevantToTranscript($0) })
      if relevant {
        if !containsStandaloneContextTerm(branch, in: transcript) {
          hasTranscriptMatch = true
        }
        appendUnique(branch)
      }
    }
  }

  // 4. Recently spoken conversation terms ONLY when relevant to transcript (up to 3)
  // so unrelated recent proper nouns never pressure small local LLMs into spurious substitutions.
  let recentCap = min(maxCount, selected.count + 3)
  for recent in recentTerms where selected.count < recentCap {
    if isTermRelevantToTranscript(recent) {
      if !containsStandaloneContextTerm(recent, in: transcript) {
        hasTranscriptMatch = true
      }
      appendUnique(recent)
    }
  }

  return LLMGlossarySelection(terms: selected, hasTranscriptMatch: hasTranscriptMatch)
}

private func hasContiguousCJKPhoneticOverlap(phonetics: [String], in transcript: String) -> Bool {
  for hint in phonetics {
    let hanChars = Array(hint.filter { $0.unicodeScalars.contains { $0.properties.isIdeographic } })
    guard hanChars.count >= 2 else { continue }
    for i in 0..<(hanChars.count - 1) {
      let bigram = String(hanChars[i...(i + 1)])
      if transcript.contains(bigram) {
        return true
      }
    }
  }
  return false
}

private func extractLatinWords(from lowerText: String) -> [String] {
  var tokens: [String] = []
  var current = ""
  for ch in lowerText {
    if (ch >= "a" && ch <= "z") || (ch >= "0" && ch <= "9") {
      current.append(ch)
    } else if !current.isEmpty {
      if current.count >= 4 { tokens.append(current) }
      current.removeAll(keepingCapacity: true)
    }
  }
  if current.count >= 4 { tokens.append(current) }
  return tokens
}

private func isCloseLatinGlossaryCandidate(token: String, canonicalCompact: String) -> Bool {
  guard canonicalCompact.count >= 5, token.count >= 4,
        abs(token.count - canonicalCompact.count) <= 2 else { return false }
  if token == canonicalCompact { return true }
  // Never match valid everyday English words ("election" != "Electron", "code" != "Codex") or inflections.
  let a = Array(token.utf8)
  let b = Array(canonicalCompact.utf8)
  if englishDictionaryGuard.isValidEnglishWord(a) || isEnglishInflectionPair(a, b) {
    return false
  }
  guard token.first == canonicalCompact.first else { return false }
  let maxDist = min(2, max(1, max(a.count, b.count) / 4))
  var prev = Array(0...b.count)
  var curr = Array(repeating: 0, count: b.count + 1)
  for i in 0..<a.count {
    curr[0] = i + 1
    var rowMin = i + 1
    for j in 0..<b.count {
      let cost = min(curr[j] + 1, prev[j + 1] + 1, prev[j] + (a[i] == b[j] ? 0 : 1))
      curr[j + 1] = cost
      if cost < rowMin { rowMin = cost }
    }
    if rowMin > maxDist { return false }
    swap(&prev, &curr)
  }
  return prev[b.count] <= maxDist
}

private func containsStandaloneContextTerm(_ lowerTerm: String, in lowerText: String) -> Bool {
  guard !lowerTerm.isEmpty else { return false }
  var searchStart = lowerText.startIndex
  while searchStart < lowerText.endIndex,
        let range = lowerText.range(of: lowerTerm, range: searchStart..<lowerText.endIndex) {
    let leftClear = range.lowerBound == lowerText.startIndex
      || !isASCIIIdentifierChar(lowerText[lowerText.index(before: range.lowerBound)])
    let rightClear = range.upperBound == lowerText.endIndex
      || !isASCIIIdentifierChar(lowerText[range.upperBound])
    if leftClear && rightClear { return true }
    searchStart = lowerText.index(after: range.lowerBound)
  }
  return false
}

@inline(__always)
private func fastTrimWhitespacesAndNewlines(_ value: String) -> String {
  let utf8 = value.utf8
  if let first = utf8.first, let last = utf8.last,
     first > 0x20, first < 0x7F, last > 0x20, last < 0x7F {
    return value
  }
  return value.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func hasCombiningMarks(_ value: String) -> Bool {
  var hasNonASCII = false
  for b in value.utf8 where b >= 0x80 {
    hasNonASCII = true
    break
  }
  guard hasNonASCII else { return false }
  for scalar in value.unicodeScalars {
    if scalar.value >= 0x80 && scalar.properties.canonicalCombiningClass != .notReordered {
      return true
    }
  }
  return false
}

@inline(__always)
private func isASCIIIdentifierByte(_ b: UInt8) -> Bool {
  (b >= 65 && b <= 90)
    || (b >= 97 && b <= 122)
    || (b >= 48 && b <= 57)
    || b == 95 // '_'
}

private func utf8ContainsStandalone(_ needle: [UInt8], in haystack: [UInt8]) -> Bool {
  let m = needle.count
  let n = haystack.count
  guard m > 0, m <= n else { return false }
  let first = needle[0]
  let last = needle[m - 1]
  let limit = n - m
  var i = 0
  while i <= limit {
    if haystack[i] == first && haystack[i + m - 1] == last {
      var matched = true
      var j = 1
      while j < m - 1 {
        if haystack[i + j] != needle[j] {
          matched = false
          break
        }
        j += 1
      }
      if matched {
        let leftClear = (i == 0) || !isASCIIIdentifierByte(haystack[i - 1])
        let rightClear = (i + m == n) || !isASCIIIdentifierByte(haystack[i + m])
        if leftClear && rightClear { return true }
      }
    }
    i += 1
  }
  return false
}

private func isASCIIIdentifierChar(_ ch: Character) -> Bool {
  guard ch.unicodeScalars.count == 1, let s = ch.unicodeScalars.first else { return false }
  return (s.value >= 65 && s.value <= 90)
    || (s.value >= 97 && s.value <= 122)
    || (s.value >= 48 && s.value <= 57)
    || s.value == 95 // '_'
}

private func isContextTokenChar(_ ch: Character) -> Bool {
  guard ch.unicodeScalars.count == 1, let s = ch.unicodeScalars.first else { return false }
  return (s.value >= 65 && s.value <= 90)
    || (s.value >= 97 && s.value <= 122)
    || (s.value >= 48 && s.value <= 57)
    || s.value == 45 // '-'
    || s.value == 95 // '_'
    || s.value == 46 // '.'
}

private func isDistinctiveIdentifier(_ token: String) -> Bool {
  var letterCount = 0
  var hasUpper = false
  var hasLower = false
  var hasDigit = false
  var hasSeparator = false
  var internalUpper = false
  var index = 0
  for b in token.utf8 {
    if b >= 65 && b <= 90 {
      letterCount += 1
      hasUpper = true
      if index > 0 { internalUpper = true }
    } else if b >= 97 && b <= 122 {
      letterCount += 1
      hasLower = true
    } else if b >= 48 && b <= 57 {
      hasDigit = true
    } else if b == 45 || b == 95 || b == 46 {
      hasSeparator = true
    }
    index += 1
  }
  guard letterCount >= 2 else { return false }
  // CamelCase / PascalCase with internal uppercase (e.g. OrderEngine, StoreKit, NovaDeck)
  if internalUpper && hasLower { return true }
  // All-caps acronym (e.g. SDK, CLI, API, SKU, OAuth)
  if hasUpper && !hasLower && (2...6).contains(index) { return true }
  // Slug or versioned identifier (e.g. billing-api, payment-kit, Next.js, user_id)
  if hasSeparator && index >= 4 { return true }
  // Mixed letter + digit code (e.g. S2S, P95, Qwen3)
  if hasDigit && letterCount >= 2 && index <= 16 { return true }
  // Single-word TitleCase brand/product names not in common English dictionary (e.g. Ghostty, Ollama, Feishu, Kimi, Supabase).
  if let firstByte = token.utf8.first, firstByte >= 65 && firstByte <= 90,
     hasLower && !hasDigit && !hasSeparator && (3...24).contains(index),
     !englishDictionaryGuard.isValidEnglishWord(token.lowercased()) {
    return true
  }
  return false
}

private func identifierStems(_ lower: String) -> [String] {
  var stems: [String] = []
  if lower.count >= 4, !genericIdentifierStemStopWords.contains(lower) {
    stems.append(lower)
  }
  let parts = lower.split { $0 == "-" || $0 == "_" || $0 == "." || $0 == " " }
  for part in parts where part.count >= 4 {
    let s = String(part)
    if !genericIdentifierStemStopWords.contains(s) {
      stems.append(s)
    }
  }
  return stems
}
