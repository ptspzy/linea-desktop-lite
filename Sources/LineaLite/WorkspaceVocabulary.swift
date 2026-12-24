import Foundation

struct WorkspaceVocabularyEntry: Codable, Hashable, Sendable {
  let canonical: String
  let aliases: [String]
  let phonetics: [String]

  private enum CodingKeys: String, CodingKey {
    case canonical
    case aliases
    case phonetics
  }

  init(canonical: String, aliases: [String] = [], phonetics: [String] = []) {
    self.canonical = canonical
    self.aliases = aliases
    self.phonetics = phonetics
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    canonical = try container.decode(String.self, forKey: .canonical)
    aliases = try container.decodeIfPresent([String].self, forKey: .aliases) ?? []
    phonetics = try container.decodeIfPresent([String].self, forKey: .phonetics) ?? []
  }

  func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(canonical, forKey: .canonical)
    try container.encode(aliases, forKey: .aliases)
    if !phonetics.isEmpty {
      try container.encode(phonetics, forKey: .phonetics)
    }
  }
}

let defaultDeveloperVocabulary = [
  WorkspaceVocabularyEntry(
    canonical: "Qwen3-ASR",
    aliases: ["坤三 A S R", "坤三ASR", "鲲三 A S R", "鲲三ASR", "千问三 A S R", "千问三 ASR", "千问三ASR"]
  ),
  WorkspaceVocabularyEntry(canonical: "0.6B", aliases: ["零点六 B", "零点六B"]),
  WorkspaceVocabularyEntry(canonical: "4-bit", aliases: ["四 bit", "四bit", "4 bit"]),
  WorkspaceVocabularyEntry(canonical: "MLX", aliases: ["M L X"]),
]

// Branch prefixes stay in everyday recognition hints; benchmark/model aliases stay post-ASR only
// unless explicitly requested so small models do not hallucinate model names into unrelated speech.
let defaultBranchHotwords = ["dev", "develop", "release", "hotfix", "feature", "bugfix"]

// Recognition hints must not lowercase common English words during text replacement.
let defaultRecognitionHotwords = defaultDeveloperVocabulary.map(\.canonical) + defaultBranchHotwords

private struct WorkspaceVocabularyFile: Codable {
  let terms: [WorkspaceVocabularyEntry]
}

let defaultPersonalVocabularyURL = FileManager.default
  .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
  .appendingPathComponent("Linea Lite/personal-vocabulary.json")

private let personalVocabularyWriteLock = NSLock()

enum PersonalVocabularyError: LocalizedError {
  case invalidCorrection
  case corruptedStore(String)

  var errorDescription: String? {
    switch self {
    case .invalidCorrection:
      "Enter a mistaken term and a different correction, each 2-128 characters without sentence punctuation or line breaks."
    case .corruptedStore(let backupName):
      "个人词库文件格式异常，已停止覆盖写入并备份到 \(backupName)，请检查后重试。"
    }
  }
}

private func backupCorruptedPersonalVocabularyLocked(at url: URL) -> String {
  let backupName = "\(url.deletingPathExtension().lastPathComponent)-corrupt-\(UUID().uuidString.prefix(8)).json"
  let backupURL = url.deletingLastPathComponent().appendingPathComponent(backupName)
  if FileManager.default.fileExists(atPath: url.path) {
    try? FileManager.default.copyItem(at: url, to: backupURL)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: backupURL.path)
  }
  return backupName
}

private func writePersonalVocabularyEntriesLocked(
  _ merged: [WorkspaceVocabularyEntry],
  to url: URL
) throws -> [WorkspaceVocabularyEntry] {
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
  let data = try encoder.encode(WorkspaceVocabularyFile(terms: merged))
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true
  )
  try data.write(to: url, options: .atomic)
  try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  return merged
}

func loadPersonalVocabulary(
  from url: URL = defaultPersonalVocabularyURL
) throws -> [WorkspaceVocabularyEntry] {
  guard url.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
  let data: Data
  do {
    data = try Data(contentsOf: url)
  } catch CocoaError.fileReadNoSuchFile {
    return []
  }
  let entries = try JSONDecoder().decode(WorkspaceVocabularyFile.self, from: data).terms
  guard entries.allSatisfy({ entry in
    validPersonalVocabularyTerm(entry.canonical)
      && entry.aliases.allSatisfy(validPersonalVocabularyTerm)
      && entry.phonetics.allSatisfy(validPersonalVocabularyTerm)
  }) else { throw CocoaError(.fileReadCorruptFile) }
  return mergedVocabularyEntries(entries)
}

@discardableResult
func savePersonalVocabularyEntries(
  _ entries: [WorkspaceVocabularyEntry],
  to url: URL = defaultPersonalVocabularyURL
) throws -> [WorkspaceVocabularyEntry] {
  guard url.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
  let merged = mergedVocabularyEntries(entries)
  guard merged.allSatisfy({ entry in
    validPersonalVocabularyTerm(entry.canonical)
      && entry.aliases.allSatisfy(validPersonalVocabularyTerm)
      && entry.phonetics.allSatisfy(validPersonalVocabularyTerm)
  }) else { throw PersonalVocabularyError.invalidCorrection }

  personalVocabularyWriteLock.lock()
  defer { personalVocabularyWriteLock.unlock() }
  return try writePersonalVocabularyEntriesLocked(merged, to: url)
}

@discardableResult
func upsertPersonalVocabularyEntry(
  canonical: String,
  aliases: [String] = [],
  phonetics: [String] = [],
  replacingPreviousCanonical: String? = nil,
  to url: URL = defaultPersonalVocabularyURL
) throws -> [WorkspaceVocabularyEntry] {
  guard url.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
  let trimmedCanonical = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
  guard validPersonalVocabularyTerm(trimmedCanonical) else {
    throw PersonalVocabularyError.invalidCorrection
  }
  let cleanedAliases = aliases
    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    .filter { !$0.isEmpty && $0.caseInsensitiveCompare(trimmedCanonical) != .orderedSame }
  let cleanedPhonetics = phonetics
    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    .filter { !$0.isEmpty }
  guard cleanedAliases.allSatisfy(validPersonalVocabularyTerm),
        cleanedPhonetics.allSatisfy(validPersonalVocabularyTerm) else {
    throw PersonalVocabularyError.invalidCorrection
  }

  personalVocabularyWriteLock.lock()
  defer { personalVocabularyWriteLock.unlock() }
  let existing: [WorkspaceVocabularyEntry]
  do {
    existing = try loadPersonalVocabulary(from: url)
  } catch {
    let backupName = backupCorruptedPersonalVocabularyLocked(at: url)
    throw PersonalVocabularyError.corruptedStore(backupName)
  }
  let previousKey = replacingPreviousCanonical?.trimmingCharacters(in: .whitespacesAndNewlines)
  var remaining = existing.filter { entry in
    if let previousKey, !previousKey.isEmpty,
       entry.canonical.caseInsensitiveCompare(previousKey) == .orderedSame {
      return false
    }
    return entry.canonical.caseInsensitiveCompare(trimmedCanonical) != .orderedSame
  }
  let entry = WorkspaceVocabularyEntry(
    canonical: trimmedCanonical,
    aliases: cleanedAliases,
    phonetics: cleanedPhonetics
  )
  remaining.insert(entry, at: 0)
  return try writePersonalVocabularyEntriesLocked(mergedVocabularyEntries(remaining), to: url)
}

@discardableResult
func deletePersonalVocabularyEntry(
  canonical: String,
  from url: URL = defaultPersonalVocabularyURL
) throws -> [WorkspaceVocabularyEntry] {
  guard url.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
  let target = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
  personalVocabularyWriteLock.lock()
  defer { personalVocabularyWriteLock.unlock() }
  let existing: [WorkspaceVocabularyEntry]
  do {
    existing = try loadPersonalVocabulary(from: url)
  } catch {
    let backupName = backupCorruptedPersonalVocabularyLocked(at: url)
    throw PersonalVocabularyError.corruptedStore(backupName)
  }
  let remaining = existing.filter { $0.canonical.caseInsensitiveCompare(target) != .orderedSame }
  return try writePersonalVocabularyEntriesLocked(mergedVocabularyEntries(remaining), to: url)
}

@discardableResult
func savePersonalVocabularyCorrection(
  alias: String,
  canonical: String,
  to url: URL = defaultPersonalVocabularyURL
) throws -> [WorkspaceVocabularyEntry] {
  let alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
  let canonical = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
  guard url.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
  try validateVocabularyCorrection(alias: alias, canonical: canonical)

  personalVocabularyWriteLock.lock()
  defer { personalVocabularyWriteLock.unlock() }
  // Only explicit mistake pairs are learned; never infer aliases from an edited sentence.
  let entries = correctedVocabularyEntries(
    existing: try loadPersonalVocabulary(from: url), alias: alias, canonical: canonical
  )
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
  let data = try encoder.encode(WorkspaceVocabularyFile(terms: entries))
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true
  )
  try data.write(to: url, options: .atomic)
  try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  return entries
}

@discardableResult
func saveWorkspaceVocabularyCorrection(
  alias: String,
  canonical: String,
  in workspaceURL: URL
) throws -> [WorkspaceVocabularyEntry] {
  let alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
  let canonical = canonical.trimmingCharacters(in: .whitespacesAndNewlines)
  guard workspaceURL.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
  try validateVocabularyCorrection(alias: alias, canonical: canonical)
  var isDirectory: ObjCBool = false
  guard FileManager.default.fileExists(atPath: workspaceURL.path, isDirectory: &isDirectory),
        isDirectory.boolValue else { throw CocoaError(.fileNoSuchFile) }

  let url = workspaceURL.appendingPathComponent(".linea-vocabulary.json")
  let existing: [WorkspaceVocabularyEntry]
  if FileManager.default.fileExists(atPath: url.path) {
    existing = try JSONDecoder().decode(
      WorkspaceVocabularyFile.self, from: Data(contentsOf: url)
    ).terms
  } else {
    existing = []
  }
  let entries = correctedVocabularyEntries(existing: existing, alias: alias, canonical: canonical)
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
  try encoder.encode(WorkspaceVocabularyFile(terms: entries)).write(to: url, options: .atomic)
  return try loadWorkspaceVocabulary(from: workspaceURL)
}

private func validateVocabularyCorrection(alias: String, canonical: String) throws {
  guard validPersonalVocabularyTerm(alias), validPersonalVocabularyTerm(canonical),
        alias != canonical else { throw PersonalVocabularyError.invalidCorrection }
}

private func correctedVocabularyEntries(
  existing: [WorkspaceVocabularyEntry], alias: String, canonical: String
) -> [WorkspaceVocabularyEntry] {
  var matchedExisting: WorkspaceVocabularyEntry?
  var remaining: [WorkspaceVocabularyEntry] = []
  for entry in existing {
    let cleanedAliases = entry.aliases.filter { $0.caseInsensitiveCompare(alias) != .orderedSame }
    if entry.canonical.caseInsensitiveCompare(canonical) == .orderedSame {
      matchedExisting = WorkspaceVocabularyEntry(
        canonical: canonical,
        aliases: cleanedAliases + [alias],
        phonetics: entry.phonetics
      )
    } else {
      remaining.append(WorkspaceVocabularyEntry(
        canonical: entry.canonical,
        aliases: cleanedAliases,
        phonetics: entry.phonetics
      ))
    }
  }
  // Promote newly corrected/added entries to the front so they enter the top ASR context budget.
  let promoted = matchedExisting ?? WorkspaceVocabularyEntry(canonical: canonical, aliases: [alias])
  return mergedVocabularyEntries([promoted] + remaining)
}

/// Scans a workspace root or parent projects folder for distinctive project, repository, and
/// dependency names so users can expand their personal vocabulary without manual JSON editing.
func discoverVocabularyCandidates(in rootURL: URL, limit: Int = 120) -> [String] {
  let fileManager = FileManager.default
  var isDirectory: ObjCBool = false
  guard rootURL.isFileURL,
        fileManager.fileExists(atPath: rootURL.path, isDirectory: &isDirectory),
        isDirectory.boolValue else { return [] }

  var candidates: [String] = []
  var seen = Set<String>()
  func addCandidate(_ raw: String) {
    guard candidates.count < limit else { return }
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard validPersonalVocabularyTerm(trimmed),
          trimmed.count <= 48,
          !trimmed.hasPrefix("."),
          seen.insert(trimmed.lowercased()).inserted else { return }
    candidates.append(trimmed)
  }

  func collectFromProjectDir(_ dirURL: URL) {
    let name = dirURL.lastPathComponent
    if !["node_modules", "build", "dist", "target", "vendor", ".git", "tmp", "docs", "scripts", "tests", "src"].contains(name.lowercased()) {
      addCandidate(name)
    }
    if let vocabData = try? Data(contentsOf: dirURL.appendingPathComponent(".linea-vocabulary.json")),
       let vocabFile = try? JSONDecoder().decode(WorkspaceVocabularyFile.self, from: vocabData) {
      for term in vocabFile.terms { addCandidate(term.canonical) }
    }
    if let pkgData = try? Data(contentsOf: dirURL.appendingPathComponent("package.json")),
       let pkg = try? JSONSerialization.jsonObject(with: pkgData) as? [String: Any],
       let pkgName = pkg["name"] as? String {
      addCandidate(pkgName)
    }
    if let compData = try? Data(contentsOf: dirURL.appendingPathComponent("composer.json")),
       let comp = try? JSONSerialization.jsonObject(with: compData) as? [String: Any],
       let compName = comp["name"] as? String {
      addCandidate(compName)
    }
    if let swiftData = try? String(contentsOf: dirURL.appendingPathComponent("Package.swift"), encoding: .utf8),
       let range = swiftData.range(of: #"name:\s*"([^"]+)""#, options: .regularExpression) {
      let slice = swiftData[range]
      if let firstQuote = slice.firstIndex(of: "\""), let lastQuote = slice.lastIndex(of: "\""), firstQuote < lastQuote {
        addCandidate(String(slice[slice.index(after: firstQuote)..<lastQuote]))
      }
    }
  }

  collectFromProjectDir(rootURL)
  if let children = try? fileManager.contentsOfDirectory(
    at: rootURL,
    includingPropertiesForKeys: [.isDirectoryKey],
    options: [.skipsHiddenFiles]
  ) {
    let sortedChildren = children.sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    for child in sortedChildren where candidates.count < limit {
      guard (try? child.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
      collectFromProjectDir(child)
      // Also check one level deeper for monorepo layout (e.g. repos/, apps/, services/, packages/).
      let folderLower = child.lastPathComponent.lowercased()
      if ["repos", "apps", "services", "packages", "projects"].contains(folderLower),
         let nested = try? fileManager.contentsOfDirectory(
           at: child, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
         ) {
        for sub in nested.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) where candidates.count < limit {
          guard (try? sub.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
          collectFromProjectDir(sub)
        }
      }
    }
  }
  return candidates
}

@discardableResult
func importDiscoveredPersonalVocabulary(
  from rootURL: URL,
  to url: URL = defaultPersonalVocabularyURL
) throws -> (entries: [WorkspaceVocabularyEntry], addedCount: Int) {
  guard url.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
  let discovered = discoverVocabularyCandidates(in: rootURL)
  personalVocabularyWriteLock.lock()
  defer { personalVocabularyWriteLock.unlock() }
  let existing = try loadPersonalVocabulary(from: url)
  let existingKeys = Set(existing.map { $0.canonical.lowercased() })
  let newEntries = discovered
    .filter { !existingKeys.contains($0.lowercased()) }
    .map { WorkspaceVocabularyEntry(canonical: $0) }
  guard !newEntries.isEmpty else { return (existing, 0) }
  let merged = mergedVocabularyEntries(existing + newEntries)
  let encoder = JSONEncoder()
  encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
  let data = try encoder.encode(WorkspaceVocabularyFile(terms: merged))
  try FileManager.default.createDirectory(
    at: url.deletingLastPathComponent(), withIntermediateDirectories: true
  )
  try data.write(to: url, options: .atomic)
  try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
  return (merged, newEntries.count)
}

private let invalidPersonalTermPunctuation = CharacterSet(charactersIn: "。！？!?；;")

private func validPersonalVocabularyTerm(_ value: String) -> Bool {
  (2...128).contains(value.count)
    && value == trimVocabularyTerm(value)
    && !containsControlCharacters(value)
    && value.rangeOfCharacter(from: invalidPersonalTermPunctuation) == nil
}

struct WorkspaceVocabularySplit: Equatable, Sendable {
  let manifestEntries: [WorkspaceVocabularyEntry]
  let scrapedEntries: [WorkspaceVocabularyEntry]

  var combined: [WorkspaceVocabularyEntry] {
    mergedVocabularyEntries(scrapedEntries + manifestEntries)
  }
}

func loadWorkspaceVocabularySplit(from workspaceURL: URL) throws -> WorkspaceVocabularySplit {
  var isDirectory: ObjCBool = false
  guard FileManager.default.fileExists(atPath: workspaceURL.path, isDirectory: &isDirectory),
        isDirectory.boolValue else {
    throw CocoaError(.fileNoSuchFile)
  }
  var scraped = [WorkspaceVocabularyEntry(canonical: workspaceURL.lastPathComponent)]
  for (manifest, dependencyKeys) in [
    ("package.json", ["dependencies", "devDependencies"]),
    ("composer.json", ["require", "require-dev"]),
  ] {
    guard let data = try? Data(contentsOf: workspaceURL.appendingPathComponent(manifest)),
          let package = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { continue }
    if let name = package["name"] as? String {
      scraped.append(WorkspaceVocabularyEntry(canonical: name))
    }
    for key in dependencyKeys {
      if let dependencies = package[key] as? [String: Any] {
        scraped += dependencies.keys
          .filter { manifest != "composer.json" || $0.contains("/") }
          .map { WorkspaceVocabularyEntry(canonical: $0) }
      }
    }
  }

  var manifestEntries: [WorkspaceVocabularyEntry] = []
  let vocabularyURL = workspaceURL.appendingPathComponent(".linea-vocabulary.json")
  if FileManager.default.fileExists(atPath: vocabularyURL.path) {
    manifestEntries = try JSONDecoder().decode(
      WorkspaceVocabularyFile.self,
      from: Data(contentsOf: vocabularyURL)
    ).terms
  }

  return WorkspaceVocabularySplit(
    manifestEntries: mergedVocabularyEntries(manifestEntries),
    scrapedEntries: mergedVocabularyEntries(scraped)
  )
}

func loadWorkspaceVocabulary(from workspaceURL: URL) throws -> [WorkspaceVocabularyEntry] {
  try loadWorkspaceVocabularySplit(from: workspaceURL).combined
}

// Read refs through Git so packed refs and linked worktrees work without scanning source files.
func workspaceBranchHotwords(from workspaceURL: URL) -> [String] {
  guard workspaceURL.isFileURL else { return [] }
  let base = ["--no-optional-locks", "-C", workspaceURL.path]
  let git = URL(fileURLWithPath: "/usr/bin/git")
  let current = (try? processOutput(executableURL: git,
    arguments: base + ["symbolic-ref", "--quiet", "--short", "HEAD"], timeout: 2)) ?? ""
  let recent = (try? processOutput(executableURL: git,
    arguments: base + ["for-each-ref", "--count=24", "--sort=-committerdate",
      "--format=%(refname:strip=2)", "refs/heads/"], timeout: 2)) ?? ""
  var seen = Set<String>()
  return (current + "\n" + recent).split(whereSeparator: \.isNewline).map(String.init).filter {
    (2...128).contains($0.count) && seen.insert($0).inserted
  }
}

private func trimVocabularyTerm(_ raw: String) -> String {
  let utf8 = raw.utf8
  if let first = utf8.first, let last = utf8.last,
     first > 0x20, first < 0x7F, last > 0x20, last < 0x7F {
    return raw
  }
  return raw.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func containsControlCharacters(_ value: String) -> Bool {
  var needsFoundationCheck = false
  for byte in value.utf8 {
    if byte < 0x20 || byte >= 0x7F {
      needsFoundationCheck = true
      break
    }
  }
  guard needsFoundationCheck else { return false }
  return value.rangeOfCharacter(from: .controlCharacters) != nil
}

private func cleanVocabularyTermList(_ items: [String]) -> [String] {
  var seen = Set<String>()
  var result: [String] = []
  result.reserveCapacity(items.count)
  for raw in items {
    let item = trimVocabularyTerm(raw)
    guard !item.isEmpty, item.count <= 128,
          !containsControlCharacters(item),
          seen.insert(item).inserted else { continue }
    result.append(item)
  }
  return result
}

private func normalizeSingleVocabularyEntry(
  _ entry: WorkspaceVocabularyEntry
) -> WorkspaceVocabularyEntry? {
  let canonical = trimVocabularyTerm(entry.canonical)
  guard (2...128).contains(canonical.count),
        !containsControlCharacters(canonical) else { return nil }
  return WorkspaceVocabularyEntry(
    canonical: canonical,
    aliases: entry.aliases.isEmpty ? [] : cleanVocabularyTermList(entry.aliases),
    phonetics: entry.phonetics.isEmpty ? [] : cleanVocabularyTermList(entry.phonetics)
  )
}

private func mergedVocabularyEntries(
  _ entries: [WorkspaceVocabularyEntry]
) -> [WorkspaceVocabularyEntry] {
  // Preserve first-seen priority order so user-curated terms stay at the front of ASR prompts.
  var orderedKeys: [String] = []
  var merged: [String: WorkspaceVocabularyEntry] = [:]
  for entry in entries {
    let canonical = trimVocabularyTerm(entry.canonical)
    guard (2...128).contains(canonical.count),
          !containsControlCharacters(canonical) else { continue }
    let key = canonical.lowercased()
    let existing = merged[key]
    if existing == nil { orderedKeys.append(key) }
    merged[key] = WorkspaceVocabularyEntry(
      canonical: existing?.canonical ?? canonical,
      aliases: cleanVocabularyTermList((existing?.aliases ?? []) + entry.aliases),
      phonetics: cleanVocabularyTermList((existing?.phonetics ?? []) + entry.phonetics)
    )
  }
  return orderedKeys.compactMap { merged[$0] }
}

private let invalidExactTrieKey: UInt32 = .max

@inline(__always)
private func exactTrieFoldedScalar(for character: Character) -> UInt32 {
  let scalars = character.unicodeScalars
  var iterator = scalars.makeIterator()
  guard let first = iterator.next(), iterator.next() == nil else {
    return invalidExactTrieKey
  }
  let v = first.value
  if v < 128 {
    return (v >= 65 && v <= 90) ? (v + 32) : v
  }
  if first.properties.isIdeographic {
    return v
  }
  return invalidExactTrieKey
}

private struct ExactTrieHit: Sendable {
  let canonical: String
  let priority: Int
  let lastIsIdeograph: Bool
}

private struct ExactTrieEdge: Sendable {
  let key: UInt32
  let child: Int32
}

private struct ExactTrieNode: Sendable {
  let edgeStart: Int32
  let edgeCount: Int32
  let hitIndex: Int32
}

private struct FallbackExactTerm: Sendable {
  let term: String
  let canonical: String
  let priority: Int
  let firstIsIdeograph: Bool
  let lastIsIdeograph: Bool
}

private final class CompiledVocabularyIndex: Sendable {
  let isEmpty: Bool
  let rootASCII: [Int32]
  let rootOther: [UInt32: Int32]
  let nodes: [ExactTrieNode]
  let edges: [ExactTrieEdge]
  let hits: [ExactTrieHit]
  let fallbackExactTerms: [FallbackExactTerm]
  let cjkTargets: [CJKPhoneticTarget]
  let cjkTargetsByCompatibleInitial: [[Int]]
  let latinTargetsByFirstByte: [[LatinPhoneticTarget]]
  let hasCJKTargets: Bool
  let hasLatinTargets: Bool

  init(entries: [WorkspaceVocabularyEntry]) {
    // Later sources (for example personal corrections) override earlier aliases on a tie.
    var normalizedEntries: [WorkspaceVocabularyEntry] = []
    normalizedEntries.reserveCapacity(entries.count)
    for entry in entries.reversed() {
      if let normalized = normalizeSingleVocabularyEntry(entry) {
        normalizedEntries.append(normalized)
      }
    }
    if normalizedEntries.isEmpty {
      self.isEmpty = true
      self.rootASCII = Array(repeating: -1, count: 128)
      self.rootOther = [:]
      self.nodes = []
      self.edges = []
      self.hits = []
      self.fallbackExactTerms = []
      self.cjkTargets = []
      self.cjkTargetsByCompatibleInitial = []
      self.latinTargetsByFirstByte = []
      self.hasCJKTargets = false
      self.hasLatinTargets = false
      return
    }
    self.isEmpty = false

    struct BuilderNode {
      var children: [UInt32: Int] = [:]
      var hitIndex: Int32 = -1
    }
    var builderNodes = [BuilderNode()]
    var hits: [ExactTrieHit] = []
    var fallbackTerms: [FallbackExactTerm] = []
    var keyBuffer: [UInt32] = []
    var priority = 0

    func addExactTerm(_ term: String, canonical: String) {
      let currentPriority = priority
      priority += 1
      guard let firstChar = term.first, let lastChar = term.last else { return }
      let lastIsIdeograph = isVocabularyIdeograph(lastChar)
      keyBuffer.removeAll(keepingCapacity: true)
      var canUseTrie = true
      for ch in term {
        let key = exactTrieFoldedScalar(for: ch)
        if key == invalidExactTrieKey {
          canUseTrie = false
          break
        }
        keyBuffer.append(key)
      }
      if !canUseTrie || keyBuffer.isEmpty {
        fallbackTerms.append(FallbackExactTerm(
          term: term,
          canonical: canonical,
          priority: currentPriority,
          firstIsIdeograph: isVocabularyIdeograph(firstChar),
          lastIsIdeograph: lastIsIdeograph
        ))
        return
      }
      var nodeIndex = 0
      for key in keyBuffer {
        if let existing = builderNodes[nodeIndex].children[key] {
          nodeIndex = existing
        } else {
          let nextIndex = builderNodes.count
          builderNodes[nodeIndex].children[key] = nextIndex
          builderNodes.append(BuilderNode())
          nodeIndex = nextIndex
        }
      }
      // Inserted in strictly increasing priority order, so the first hit always wins ties.
      if builderNodes[nodeIndex].hitIndex < 0 {
        let hitIdx = Int32(hits.count)
        hits.append(ExactTrieHit(
          canonical: canonical,
          priority: currentPriority,
          lastIsIdeograph: lastIsIdeograph
        ))
        builderNodes[nodeIndex].hitIndex = hitIdx
      }
    }

    // Process entries strictly in priority order (highest priority first) so higher-priority
    // canonical names and aliases are protected from lower-priority alias overrides.
    for entry in normalizedEntries {
      addExactTerm(entry.canonical, canonical: entry.canonical)
      for alias in entry.aliases {
        addExactTerm(alias, canonical: entry.canonical)
      }
    }

    var rootASCII = Array(repeating: Int32(-1), count: 128)
    var rootOther: [UInt32: Int32] = [:]
    for (key, child) in builderNodes[0].children {
      if key < 128 {
        rootASCII[Int(key)] = Int32(child)
      } else {
        rootOther[key] = Int32(child)
      }
    }

    var frozenNodes: [ExactTrieNode] = []
    frozenNodes.reserveCapacity(builderNodes.count)
    var frozenEdges: [ExactTrieEdge] = []
    frozenEdges.reserveCapacity(max(0, builderNodes.count - 1))
    for (nodeIdx, node) in builderNodes.enumerated() {
      if nodeIdx == 0 || node.children.isEmpty {
        frozenNodes.append(ExactTrieNode(edgeStart: 0, edgeCount: 0, hitIndex: node.hitIndex))
      } else {
        let start = Int32(frozenEdges.count)
        let sortedChildren = node.children.sorted { $0.key < $1.key }
        for (k, child) in sortedChildren {
          frozenEdges.append(ExactTrieEdge(key: k, child: Int32(child)))
        }
        frozenNodes.append(ExactTrieNode(
          edgeStart: start,
          edgeCount: Int32(sortedChildren.count),
          hitIndex: node.hitIndex
        ))
      }
    }

    self.rootASCII = rootASCII
    self.rootOther = rootOther
    self.nodes = frozenNodes
    self.edges = frozenEdges
    self.hits = hits
    self.fallbackExactTerms = fallbackTerms

    let builtCJKTargets = buildCJKPhoneticTargets(from: normalizedEntries)
    self.cjkTargets = builtCJKTargets
    self.hasCJKTargets = !builtCJKTargets.isEmpty
    if builtCJKTargets.isEmpty {
      self.cjkTargetsByCompatibleInitial = []
    } else {
      var buckets = Array(repeating: [Int](), count: pinyinInitialCount)
      for (targetIdx, target) in builtCJKTargets.enumerated() {
        let targetInit = Int(target.syllables[0].initialID)
        for runInit in 0..<pinyinInitialCount {
          if pinyinInitialSimTable[runInit * pinyinInitialCount + targetInit] > 0 {
            buckets[runInit].append(targetIdx)
          }
        }
      }
      self.cjkTargetsByCompatibleInitial = buckets
    }

    let builtLatinTargets = buildLatinPhoneticTargets(from: normalizedEntries)
    self.hasLatinTargets = !builtLatinTargets.isEmpty
    if builtLatinTargets.isEmpty {
      self.latinTargetsByFirstByte = []
    } else {
      var buckets = Array(repeating: [LatinPhoneticTarget](), count: 128)
      for target in builtLatinTargets {
        if let first = target.skeletonBytes.first, first < 128 {
          buckets[Int(first)].append(target)
        }
      }
      self.latinTargetsByFirstByte = buckets
    }
  }

  @inline(__always)
  func lookupChild(of nodeIndex: Int, key: UInt32) -> Int {
    let node = nodes[nodeIndex]
    let count = Int(node.edgeCount)
    guard count > 0 else { return -1 }
    let start = Int(node.edgeStart)
    if count <= 8 {
      let end = start + count
      var idx = start
      while idx < end {
        let edge = edges[idx]
        if edge.key == key { return Int(edge.child) }
        if edge.key > key { return -1 }
        idx += 1
      }
      return -1
    }
    var low = start
    var high = start + count - 1
    while low <= high {
      let mid = low + ((high - low) >> 1)
      let edgeKey = edges[mid].key
      if edgeKey == key {
        return Int(edges[mid].child)
      } else if edgeKey < key {
        low = mid + 1
      } else {
        high = mid - 1
      }
    }
    return -1
  }
}

private final class VocabularyIndexCache: @unchecked Sendable {
  private let lock = NSLock()
  private let maxEntries = 8
  private var cache: [(entries: [WorkspaceVocabularyEntry], index: CompiledVocabularyIndex)] = []

  func index(for entries: [WorkspaceVocabularyEntry]) -> CompiledVocabularyIndex {
    lock.lock()
    for i in cache.indices {
      if cache[i].entries.count == entries.count && cache[i].entries == entries {
        let hit = cache[i].index
        if i != 0 {
          let item = cache.remove(at: i)
          cache.insert(item, at: 0)
        }
        lock.unlock()
        return hit
      }
    }
    lock.unlock()

    let built = CompiledVocabularyIndex(entries: entries)

    lock.lock()
    if let existingIdx = cache.firstIndex(where: { $0.entries.count == entries.count && $0.entries == entries }) {
      let existing = cache[existingIdx].index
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

private let vocabularyIndexCache = VocabularyIndexCache()

private struct AnalyzedVocabularyInput {
  let chars: [Character]
  let indices: [String.Index]
  let foldedScalars: [UInt32]
  let isWordChar: [Bool]
  let isIdeograph: [Bool]
  let hasAnyIdeograph: Bool
  let hasAnyLatinTokenChar: Bool

  init(_ value: String) {
    let approxCount = value.utf8.count
    var chars: [Character] = []
    var indices: [String.Index] = []
    var foldedScalars: [UInt32] = []
    var isWordChar: [Bool] = []
    var isIdeograph: [Bool] = []
    chars.reserveCapacity(approxCount)
    indices.reserveCapacity(approxCount + 1)
    foldedScalars.reserveCapacity(approxCount)
    isWordChar.reserveCapacity(approxCount)
    isIdeograph.reserveCapacity(approxCount)

    var hasAnyIdeograph = false
    var hasAnyLatinTokenChar = false
    var idx = value.startIndex
    while idx < value.endIndex {
      let ch = value[idx]
      chars.append(ch)
      indices.append(idx)

      let scalars = ch.unicodeScalars
      var it = scalars.makeIterator()
      if let s = it.next(), it.next() == nil {
        let v = s.value
        if v < 128 {
          let isUpper = v >= 65 && v <= 90
          let isLower = v >= 97 && v <= 122
          let isDigit = v >= 48 && v <= 57
          foldedScalars.append(isUpper ? (v + 32) : v)
          isIdeograph.append(false)
          isWordChar.append(isUpper || isLower || isDigit || v == 95)
          if isUpper || isLower || isDigit || v == 45 {
            hasAnyLatinTokenChar = true
          }
        } else if s.properties.isIdeographic {
          foldedScalars.append(v)
          isIdeograph.append(true)
          isWordChar.append(false)
          hasAnyIdeograph = true
        } else {
          foldedScalars.append(invalidExactTrieKey)
          isIdeograph.append(false)
          isWordChar.append(ch.isLetter || ch.isNumber)
        }
      } else {
        let ideograph = isVocabularyIdeograph(ch)
        foldedScalars.append(invalidExactTrieKey)
        isIdeograph.append(ideograph)
        isWordChar.append(!ideograph && (ch.isLetter || ch.isNumber))
        if ideograph { hasAnyIdeograph = true }
      }
      idx = value.index(after: idx)
    }
    indices.append(value.endIndex)

    self.chars = chars
    self.indices = indices
    self.foldedScalars = foldedScalars
    self.isWordChar = isWordChar
    self.isIdeograph = isIdeograph
    self.hasAnyIdeograph = hasAnyIdeograph
    self.hasAnyLatinTokenChar = hasAnyLatinTokenChar
  }
}

func applyWorkspaceVocabulary(
  to value: String,
  entries: [WorkspaceVocabularyEntry]
) -> String {
  guard !value.isEmpty, !entries.isEmpty else { return value }
  let index = vocabularyIndexCache.index(for: entries)
  guard !index.isEmpty else { return value }

  let analyzed = AnalyzedVocabularyInput(value)
  let exactMatches = findExactVocabularyMatches(in: value, analyzed: analyzed, index: index)
  let fuzzyMatches = findFuzzyVocabularyMatches(
    in: value, analyzed: analyzed, excluding: exactMatches, index: index
  )

  guard !exactMatches.isEmpty || !fuzzyMatches.isEmpty else { return value }
  let allMatches: [VocabularyMatch]
  if fuzzyMatches.isEmpty {
    allMatches = exactMatches
  } else if exactMatches.isEmpty {
    allMatches = fuzzyMatches.sorted { $0.range.lowerBound < $1.range.lowerBound }
  } else {
    allMatches = (exactMatches + fuzzyMatches).sorted { $0.range.lowerBound < $1.range.lowerBound }
  }

  // Match the original input once so replacement text cannot trigger another rule.
  var output = ""
  output.reserveCapacity(value.utf8.count)
  var cursor = value.startIndex
  for match in allMatches where match.range.lowerBound >= cursor {
    output += value[cursor..<match.range.lowerBound]
    output += match.canonical
    cursor = match.range.upperBound
  }
  output += value[cursor...]
  return output
}

private struct VocabularyMatch {
  let charStart: Int
  let charEnd: Int
  let range: Range<String.Index>
  let canonical: String
  let priority: Int
}

private func findExactVocabularyMatches(
  in value: String,
  analyzed: AnalyzedVocabularyInput,
  index: CompiledVocabularyIndex
) -> [VocabularyMatch] {
  let n = analyzed.chars.count
  let hasFallback = !index.fallbackExactTerms.isEmpty
  var matches: [VocabularyMatch] = []

  var i = 0
  while i < n {
    if i > 0 && analyzed.isWordChar[i - 1] && !analyzed.isIdeograph[i] {
      i += 1
      continue
    }
    let firstKey = analyzed.foldedScalars[i]
    if firstKey == invalidExactTrieKey {
      i += 1
      continue
    }
    let firstChild: Int32 = firstKey < 128
      ? index.rootASCII[Int(firstKey)]
      : (index.rootOther[firstKey] ?? -1)
    guard firstChild >= 0 else {
      i += 1
      continue
    }

    var nodeIdx = Int(firstChild)
    var j = i + 1
    var bestEnd = -1
    var bestHit: ExactTrieHit?
    while true {
      let hitIdx = index.nodes[nodeIdx].hitIndex
      if hitIdx >= 0 {
        let hit = index.hits[Int(hitIdx)]
        if j == n || !analyzed.isWordChar[j] || hit.lastIsIdeograph {
          bestEnd = j
          bestHit = hit
        }
      }
      guard j < n else { break }
      let nextKey = analyzed.foldedScalars[j]
      guard nextKey != invalidExactTrieKey else { break }
      let nextNode = index.lookupChild(of: nodeIdx, key: nextKey)
      guard nextNode >= 0 else { break }
      nodeIdx = nextNode
      j += 1
    }

    if let bestHit {
      matches.append(VocabularyMatch(
        charStart: i,
        charEnd: bestEnd,
        range: analyzed.indices[i]..<analyzed.indices[bestEnd],
        canonical: bestHit.canonical,
        priority: bestHit.priority
      ))
      i = hasFallback ? (i + 1) : bestEnd
    } else {
      i += 1
    }
  }

  guard hasFallback else { return matches }

  for fallback in index.fallbackExactTerms {
    var searchStart = value.startIndex
    while searchStart < value.endIndex,
          let range = value.range(
            of: fallback.term, options: [.caseInsensitive], range: searchStart..<value.endIndex
          ) {
      let leftIsClear = range.lowerBound == value.startIndex
        || !isVocabularyWordCharacter(value[value.index(before: range.lowerBound)])
        || fallback.firstIsIdeograph
      let rightIsClear = range.upperBound == value.endIndex
        || !isVocabularyWordCharacter(value[range.upperBound])
        || fallback.lastIsIdeograph
      if leftIsClear, rightIsClear {
        let startOffset = binarySearchIndex(analyzed.indices, target: range.lowerBound)
        let endOffset = binarySearchIndex(analyzed.indices, target: range.upperBound)
        matches.append(VocabularyMatch(
          charStart: startOffset,
          charEnd: endOffset,
          range: range,
          canonical: fallback.canonical,
          priority: fallback.priority
        ))
      }
      searchStart = value.index(after: range.lowerBound)
    }
  }
  return selectNonOverlappingMatches(matches)
}

private func binarySearchIndex(_ indices: [String.Index], target: String.Index) -> Int {
  var low = 0
  var high = indices.count - 1
  while low <= high {
    let mid = low + ((high - low) >> 1)
    let value = indices[mid]
    if value == target {
      return mid
    } else if value < target {
      low = mid + 1
    } else {
      high = mid - 1
    }
  }
  return min(low, indices.count - 1)
}

private func selectNonOverlappingMatches(_ matches: [VocabularyMatch]) -> [VocabularyMatch] {
  let sorted = matches.sorted {
    if $0.range.lowerBound != $1.range.lowerBound { return $0.range.lowerBound < $1.range.lowerBound }
    if $0.range.upperBound != $1.range.upperBound { return $0.range.upperBound > $1.range.upperBound }
    return $0.priority < $1.priority
  }
  var selected: [VocabularyMatch] = []
  var cursor: String.Index?
  for match in sorted {
    if let cursor, match.range.lowerBound < cursor { continue }
    selected.append(match)
    cursor = match.range.upperBound
  }
  return selected
}

private func findFuzzyVocabularyMatches(
  in value: String,
  analyzed: AnalyzedVocabularyInput,
  excluding exactMatches: [VocabularyMatch],
  index: CompiledVocabularyIndex
) -> [VocabularyMatch] {
  let runCJK = index.hasCJKTargets && analyzed.hasAnyIdeograph
  let runLatin = index.hasLatinTargets && analyzed.hasAnyLatinTokenChar
  guard runCJK || runLatin else { return [] }

  let n = analyzed.chars.count
  var gaps: [Range<Int>] = []
  var cursor = 0
  for match in exactMatches {
    if cursor < match.charStart { gaps.append(cursor..<match.charStart) }
    cursor = match.charEnd
  }
  if cursor < n { gaps.append(cursor..<n) }
  guard !gaps.isEmpty else { return [] }

  var results: [VocabularyMatch] = []
  var levPrev: [Int] = []
  var levCurr: [Int] = []
  for gap in gaps {
    let gapLen = gap.upperBound - gap.lowerBound
    if runCJK && gapLen >= 3 {
      results += findCJKPhoneticMatches(analyzed: analyzed, gap: gap, index: index)
    }
    if runLatin && gapLen >= 7 {
      results += findLatinPhoneticMatches(
        analyzed: analyzed, gap: gap, index: index, levPrev: &levPrev, levCurr: &levCurr
      )
    }
  }
  return results
}

// MARK: - Layer A: CJK Pinyin Phonetic Fuzzy Matcher

private let pinyinInitialList: [String] = [
  "", "b", "p", "m", "f", "d", "t", "n", "l", "g", "k", "h",
  "j", "q", "x", "zh", "ch", "sh", "r", "z", "c", "s", "w", "y",
]
private let pinyinInitialCount = pinyinInitialList.count
private let pinyinInitialIDByString: [String: UInt8] = Dictionary(
  uniqueKeysWithValues: pinyinInitialList.enumerated().map { ($0.element, UInt8($0.offset)) }
)

private let pinyinKnownFinalList: [String] = [
  "a", "ai", "an", "ang", "ao", "e", "ei", "en", "eng", "er",
  "i", "ia", "ian", "iang", "iao", "ie", "in", "ing", "iong", "iu",
  "o", "ong", "ou", "u", "ua", "uai", "uan", "uang", "ue", "ui", "un", "uo",
  "v", "van", "ve", "vn",
]
private let pinyinKnownFinalCount = pinyinKnownFinalList.count
private let pinyinUnknownFinalID: UInt8 = 255
private let pinyinKnownFinalIDByString: [String: UInt8] = Dictionary(
  uniqueKeysWithValues: pinyinKnownFinalList.enumerated().map { ($0.element, UInt8($0.offset)) }
)

private let pinyinInitialSimTable: [Double] = {
  var table = Array(repeating: 0.0, count: pinyinInitialCount * pinyinInitialCount)
  for i in 0..<pinyinInitialCount {
    table[i * pinyinInitialCount + i] = 1.0
  }
  let pairs: [(String, String, Double)] = [
    ("z", "zh", 0.88), ("c", "ch", 0.88), ("s", "sh", 0.88),
    ("", "w", 0.82), ("", "y", 0.82),
    ("l", "n", 0.80),
    ("b", "p", 0.78), ("d", "t", 0.78), ("g", "k", 0.78),
    ("l", "r", 0.74), ("sh", "x", 0.74), ("j", "zh", 0.74), ("ch", "q", 0.74), ("s", "x", 0.74),
    ("f", "h", 0.70), ("f", "w", 0.70),
  ]
  for (a, b, score) in pairs {
    let ia = Int(pinyinInitialIDByString[a]!)
    let ib = Int(pinyinInitialIDByString[b]!)
    table[ia * pinyinInitialCount + ib] = score
    table[ib * pinyinInitialCount + ia] = score
  }
  return table
}()

private let pinyinFinalSimTable: [Double] = {
  var table = Array(repeating: 0.0, count: pinyinKnownFinalCount * pinyinKnownFinalCount)
  for i in 0..<pinyinKnownFinalCount {
    table[i * pinyinKnownFinalCount + i] = 1.0
  }
  let pairs: [(String, String, Double)] = [
    ("an", "ang", 0.88), ("en", "eng", 0.88), ("in", "ing", 0.88), ("ian", "iang", 0.88), ("uan", "uang", 0.88),
    ("ue", "ve", 0.95), ("ong", "iong", 0.82), ("ong", "eng", 0.78), ("ong", "un", 0.70),
    ("o", "uo", 0.85), ("ou", "u", 0.85), ("ei", "i", 0.85),
    ("ai", "ei", 0.80), ("ao", "ou", 0.80), ("o", "ou", 0.80), ("ou", "uo", 0.80), ("e", "o", 0.80), ("e", "uo", 0.80),
    ("iao", "ao", 0.75), ("iu", "ou", 0.78), ("iu", "u", 0.72), ("uai", "ai", 0.75), ("van", "uan", 0.75),
    ("i", "v", 0.65), ("ie", "ve", 0.65), ("ie", "ue", 0.65), ("in", "vn", 0.65),
    ("a", "uo", 0.62), ("a", "o", 0.62), ("a", "ai", 0.62), ("e", "ei", 0.62), ("e", "er", 0.62), ("ei", "ui", 0.62), ("i", "ui", 0.62),
    ("an", "en", 0.60), ("ang", "eng", 0.60), ("en", "un", 0.60), ("an", "uan", 0.60), ("a", "ia", 0.60), ("a", "ua", 0.60), ("ao", "o", 0.60), ("ao", "uo", 0.60),
  ]
  for (a, b, score) in pairs {
    let ia = Int(pinyinKnownFinalIDByString[a]!)
    let ib = Int(pinyinKnownFinalIDByString[b]!)
    table[ia * pinyinKnownFinalCount + ib] = score
    table[ib * pinyinKnownFinalCount + ia] = score
  }
  return table
}()

private struct PinyinSyllable: Hashable, Sendable {
  let initialID: UInt8
  let finalID: UInt8
  let final: String

  init(_ syllable: String) {
    let lower = syllable.lowercased()
    let normalized = Self.splitInitialAndFinal(lower)
    self.initialID = pinyinInitialIDByString[normalized.initial] ?? 0
    if let fid = pinyinKnownFinalIDByString[normalized.final] {
      self.finalID = fid
      self.final = ""
    } else {
      self.finalID = pinyinUnknownFinalID
      self.final = normalized.final
    }
  }

  private static func splitInitialAndFinal(_ s: String) -> (initial: String, final: String) {
    if s.hasPrefix("y") {
      let rest = String(s.dropFirst())
      switch rest {
      case "i": return ("", "i")
      case "in": return ("", "in")
      case "ing": return ("", "ing")
      case "o": return ("", "o")
      case "u": return ("", "v")
      case "ue": return ("", "ve")
      case "uan": return ("", "van")
      case "un": return ("", "vn")
      case "ou": return ("", "iu")
      default: return ("", rest.isEmpty ? "i" : "i" + rest)
      }
    }
    if s == "wu" { return ("", "u") }
    for prefix in ["zh", "ch", "sh"] where s.hasPrefix(prefix) {
      return (prefix, String(s.dropFirst(2)))
    }
    if let first = s.first, "bpmfdtnlgkhjqxrzcsw".contains(first) {
      let initial = String(first)
      var final = String(s.dropFirst())
      if (initial == "j" || initial == "q" || initial == "x"), final.hasPrefix("u") {
        final = "v" + String(final.dropFirst())
      }
      return (initial, final)
    }
    return ("", s)
  }
}

private struct CJKPhoneticTarget: Sendable {
  let syllables: [PinyinSyllable]
  let canonical: String
  let priority: Int
  let minSyllableFloor: Double
  let minAverageScore: Double
  let minTotalScoreBound: Double
}

private final class HanPinyinCache: @unchecked Sendable {
  private let lock = NSLock()
  private var cache: [Character: PinyinSyllable?] = [:]

  private static func computeSyllable(for character: Character) -> PinyinSyllable? {
    autoreleasepool {
      let mutable = NSMutableString(string: String(character))
      CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
      // Preserve ü/ǖ/ǘ/ǚ/ǜ -> v via exact Unicode scalars before stripping diacritics.
      var preserved = ""
      for scalar in (mutable as String).unicodeScalars {
        switch scalar.value {
        case 0x00FC, 0x01D6, 0x01D8, 0x01DA, 0x01DC: // ü, ǖ, ǘ, ǚ, ǜ
          preserved.append("v")
        default:
          preserved.unicodeScalars.append(scalar)
        }
      }
      let stripped = NSMutableString(string: preserved)
      CFStringTransform(stripped, nil, kCFStringTransformStripDiacritics, false)
      let latin = (stripped as String)
        .lowercased()
        .filter { $0 >= "a" && $0 <= "z" }
      return latin.isEmpty ? nil : PinyinSyllable(latin)
    }
  }

  func syllable(for character: Character) -> PinyinSyllable? {
    lock.lock()
    if let hit = cache[character] {
      lock.unlock()
      return hit
    }
    lock.unlock()

    let computed = Self.computeSyllable(for: character)

    lock.lock()
    if cache.count < 4_096 { cache[character] = computed }
    lock.unlock()
    return computed
  }

  func lookupBatch(
    chars: [Character],
    isIdeograph: [Bool],
    gap: Range<Int>,
    into result: inout [PinyinSyllable?]
  ) {
    let count = gap.upperBound - gap.lowerBound
    result.removeAll(keepingCapacity: true)
    result.reserveCapacity(count)

    var missingIndices: [Int] = []
    var missingChars: [Character] = []

    lock.lock()
    for offset in 0..<count {
      let pos = gap.lowerBound + offset
      guard isIdeograph[pos] else {
        result.append(nil)
        continue
      }
      let ch = chars[pos]
      if let hit = cache[ch] {
        result.append(hit)
      } else {
        result.append(nil)
        missingIndices.append(offset)
        missingChars.append(ch)
      }
    }
    lock.unlock()

    guard !missingChars.isEmpty else { return }

    var computedByChar: [Character: PinyinSyllable?] = [:]
    computedByChar.reserveCapacity(missingChars.count)
    for (i, ch) in missingChars.enumerated() {
      let syllable: PinyinSyllable?
      if let already = computedByChar[ch] {
        syllable = already
      } else {
        let fresh = Self.computeSyllable(for: ch)
        computedByChar[ch] = fresh
        syllable = fresh
      }
      result[missingIndices[i]] = syllable
    }

    lock.lock()
    for (ch, syllable) in computedByChar {
      if cache.count < 4_096 {
        cache[ch] = syllable
      } else {
        break
      }
    }
    lock.unlock()
  }
}

private let hanPinyinCache = HanPinyinCache()

// Exact closed inventory of valid standard Mandarin pinyin syllables (plus ü/v forms)
// so unspaced pinyin segmentation never produces illegal slices like "we", "be", "tia", "ger", or "y".
private let standardMandarinPinyinSyllables: Set<String> = Set(
  (
    "a ai an ang ao e ei en eng er o ou "
    + "ba bai ban bang bao bei ben beng bi bian biao bie bin bing bo bu "
    + "pa pai pan pang pao pei pen peng pi pian piao pie pin ping po pou pu "
    + "ma mai man mang mao me mei men meng mi mian miao mie min ming miu mo mou mu "
    + "fa fan fang fei fen feng fo fou fu "
    + "da dai dan dang dao de dei den deng di dian diao die ding diu dong dou du duan dui dun duo "
    + "ta tai tan tang tao te teng ti tian tiao tie ting tong tou tu tuan tui tun tuo "
    + "na nai nan nang nao ne nei nen neng ni nian niang niao nie nin ning niu nong nou nu nuan nun nuo nv nve nue "
    + "la lai lan lang lao le lei leng li lia lian liang liao lie lin ling liu lo long lou lu luan lun luo lv lve lue "
    + "ga gai gan gang gao ge gei gen geng gong gou gu gua guai guan guang gui gun guo "
    + "ka kai kan kang kao ke kei ken keng kong kou ku kua kuai kuan kuang kui kun kuo "
    + "ha hai han hang hao he hei hen heng hong hou hu hua huai huan huang hui hun huo "
    + "ji jia jian jiang jiao jie jin jing jiong jiu ju juan jun jue "
    + "qi qia qian qiang qiao qie qin qing qiong qiu qu quan qun que "
    + "xi xia xian xiang xiao xie xin xing xiong xiu xu xuan xun xue "
    + "zha zhai zhan zhang zhao zhe zhei zhen zheng zhi zhong zhou zhu zhua zhuai zhuan zhuang zhui zhun zhuo "
    + "cha chai chan chang chao che chen cheng chi chong chou chu chua chuai chuan chuang chui chun chuo "
    + "sha shai shan shang shao she shei shen sheng shi shou shu shua shuai shuan shuang shui shun shuo "
    + "ran rang rao re ren reng ri rong rou ru rua ruan rui run ruo "
    + "za zai zan zang zao ze zei zen zeng zi zong zou zu zuan zui zun zuo "
    + "ca cai can cang cao ce cen ceng ci cong cou cu cuan cui cun cuo "
    + "sa sai san sang sao se sen seng si song sou su suan sui sun suo "
    + "ya yan yang yao ye yi yin ying yo yong you yu yuan yue yun "
    + "wa wai wan wang wei wen weng wo wu"
  ).split(separator: " ").map(String.init)
)

private func isValidSinglePinyinSyllable(_ s: String) -> Bool {
  standardMandarinPinyinSyllables.contains(s)
}

/// Exact minimum-syllable DP segmenter for unspaced Mandarin pinyin (e.g. "weilanuowa", "tiananmen", "yinger").
private func splitUnspacedPinyin(_ raw: String) -> [PinyinSyllable] {
  if isValidSinglePinyinSyllable(raw) {
    return [PinyinSyllable(raw)]
  }
  let chars = Array(raw)
  let n = chars.count
  guard n >= 2, n <= 64 else { return [PinyinSyllable(raw)] }

  // dp[i] = (minSyllables, prevIndex) reaching index i; prefer fewer syllables, breaking ties by longer final syllable
  // (which naturally splits "tian|an|men" rather than illegal "tia|nan|men" and "ying|er" rather than "yin|ger").
  var dpCount = Array(repeating: Int.max, count: n + 1)
  var dpPrev = Array(repeating: -1, count: n + 1)
  dpCount[0] = 0
  for i in 1...n {
    let maxBack = min(6, i)
    for len in 1...maxBack {
      let start = i - len
      guard dpCount[start] < Int.max else { continue }
      let piece = String(chars[start..<i])
      guard isValidSinglePinyinSyllable(piece) else { continue }
      let cand = dpCount[start] + 1
      if cand < dpCount[i] {
        dpCount[i] = cand
        dpPrev[i] = start
      }
    }
  }
  guard dpCount[n] < Int.max else { return [PinyinSyllable(raw)] }
  var pieces: [String] = []
  var cur = n
  while cur > 0 {
    let prev = dpPrev[cur]
    pieces.append(String(chars[prev..<cur]))
    cur = prev
  }
  return pieces.reversed().map(PinyinSyllable.init)
}

private func parsePhoneticSyllables(_ raw: String) -> [PinyinSyllable] {
  var syllables: [PinyinSyllable] = []
  var asciiBuffer = ""
  func flushASCII() {
    if !asciiBuffer.isEmpty {
      syllables.append(contentsOf: splitUnspacedPinyin(asciiBuffer))
      asciiBuffer.removeAll(keepingCapacity: true)
    }
  }
  for character in raw {
    if isVocabularyIdeograph(character) {
      flushASCII()
      if let converted = hanPinyinCache.syllable(for: character) {
        syllables.append(converted)
      }
    } else if let scalar = character.unicodeScalars.first,
              character.unicodeScalars.count == 1,
              (scalar.value >= 65 && scalar.value <= 90) || (scalar.value >= 97 && scalar.value <= 122) {
      asciiBuffer.append(character.lowercased())
    } else {
      flushASCII()
    }
  }
  flushASCII()
  return syllables
}

private let cjkProtectedCommonBigrams: Set<String> = [
  "未来", "可是", "但是", "因为", "所以", "如果", "已经", "可以", "没有", "不是", "还是", "就是",
  "觉得", "需要", "问题", "时候", "怎么", "什么", "自己", "这个", "那个", "他们", "我们", "现在",
  "之后", "之前", "可能", "应该", "必须", "比较", "非常", "其实", "然后", "虽然", "不过", "或者",
  "而且", "并且", "只要", "只有", "为了", "关于", "对于", "通过", "根据", "按照", "使用", "进行",
]

private func buildCJKPhoneticTargets(from entries: [WorkspaceVocabularyEntry]) -> [CJKPhoneticTarget] {
  var targets: [CJKPhoneticTarget] = []
  for (priority, entry) in entries.enumerated() where !entry.phonetics.isEmpty {
    for raw in entry.phonetics {
      let syllables = parsePhoneticSyllables(raw)
      let length = syllables.count
      guard length >= 3 else { continue }
      let minSyllableFloor = length == 3 ? 0.78 : 0.60
      let minAverageScore = length == 3 ? 0.93 : 0.84
      targets.append(CJKPhoneticTarget(
        syllables: syllables,
        canonical: entry.canonical,
        priority: priority,
        minSyllableFloor: minSyllableFloor,
        minAverageScore: minAverageScore,
        minTotalScoreBound: minAverageScore * Double(length) - 1e-9
      ))
    }
  }
  return targets
}

private func findCJKPhoneticMatches(
  analyzed: AnalyzedVocabularyInput,
  gap: Range<Int>,
  index: CompiledVocabularyIndex
) -> [VocabularyMatch] {
  var gapSyllables: [PinyinSyllable?] = []
  hanPinyinCache.lookupBatch(
    chars: analyzed.chars,
    isIdeograph: analyzed.isIdeograph,
    gap: gap,
    into: &gapSyllables
  )

  var runs: [[(charPos: Int, syllable: PinyinSyllable)]] = []
  var current: [(charPos: Int, syllable: PinyinSyllable)] = []
  for offset in 0..<gapSyllables.count {
    if let syllable = gapSyllables[offset] {
      current.append((gap.lowerBound + offset, syllable))
    } else if !current.isEmpty {
      if current.count >= 3 { runs.append(current) }
      current.removeAll(keepingCapacity: true)
    }
  }
  if current.count >= 3 { runs.append(current) }
  guard !runs.isEmpty else { return [] }

  let targets = index.cjkTargets
  let buckets = index.cjkTargetsByCompatibleInitial
  var accepted: [VocabularyMatch] = []
  for run in runs {
    let runCount = run.count
    var candidates: [(start: Int, end: Int, score: Double, canonical: String, priority: Int)] = []
    for start in 0...(runCount - 3) {
      let remaining = runCount - start
      let firstRunSyllable = run[start].syllable
      let candidateTargets = buckets[Int(firstRunSyllable.initialID)]
      for targetIdx in candidateTargets {
        let target = targets[targetIdx]
        let length = target.syllables.count
        guard remaining >= length else { continue }
        let minFloor = target.minSyllableFloor
        let firstSim = pinyinSyllableSimilarity(firstRunSyllable, target.syllables[0])
        guard firstSim >= minFloor else { continue }

        var total = firstSim
        var passed = true
        for offset in 1..<length {
          if total + Double(length - offset) < target.minTotalScoreBound {
            passed = false
            break
          }
          let similarity = pinyinSyllableSimilarity(run[start + offset].syllable, target.syllables[offset])
          if similarity < minFloor {
            passed = false
            break
          }
          total += similarity
        }
        guard passed else { continue }
        let average = total / Double(length)
        if average >= target.minAverageScore {
          // For short 3-char matches, never slice across high-frequency everyday Chinese words (e.g. "未来"/"可是").
          if length == 3 {
            let c0 = analyzed.chars[run[start].charPos]
            let c1 = analyzed.chars[run[start + 1].charPos]
            let c2 = analyzed.chars[run[start + 2].charPos]
            if cjkProtectedCommonBigrams.contains("\(c0)\(c1)")
              || cjkProtectedCommonBigrams.contains("\(c1)\(c2)") {
              continue
            }
          }
          candidates.append((start, start + length, average, target.canonical, target.priority))
        }
      }
    }
    guard !candidates.isEmpty else { continue }
    candidates.sort {
      if $0.score != $1.score { return $0.score > $1.score }
      let lhsLen = $0.end - $0.start
      let rhsLen = $1.end - $1.start
      if lhsLen != rhsLen { return lhsLen > rhsLen }
      if $0.start != $1.start { return $0.start < $1.start }
      return $0.priority < $1.priority
    }
    var occupied = Array(repeating: false, count: runCount)
    for candidate in candidates {
      guard !(candidate.start..<candidate.end).contains(where: { occupied[$0] }) else { continue }
      for pos in candidate.start..<candidate.end { occupied[pos] = true }
      let startChar = run[candidate.start].charPos
      let endChar = run[candidate.end - 1].charPos + 1
      let range = analyzed.indices[startChar]..<analyzed.indices[endChar]
      accepted.append(VocabularyMatch(
        charStart: startChar,
        charEnd: endChar,
        range: range,
        canonical: candidate.canonical,
        priority: candidate.priority
      ))
    }
  }
  return accepted
}

@inline(__always)
private func pinyinSyllableSimilarity(_ lhs: PinyinSyllable, _ rhs: PinyinSyllable) -> Double {
  if lhs.initialID == rhs.initialID && lhs.finalID == rhs.finalID {
    if lhs.finalID < pinyinKnownFinalCount || lhs.final == rhs.final {
      return 1.0
    }
    return 0.0
  }
  let initSim = pinyinInitialSimTable[Int(lhs.initialID) * pinyinInitialCount + Int(rhs.initialID)]
  guard initSim > 0 else { return 0 }
  let finSim: Double
  if lhs.finalID < pinyinKnownFinalCount && rhs.finalID < pinyinKnownFinalCount {
    finSim = pinyinFinalSimTable[Int(lhs.finalID) * pinyinKnownFinalCount + Int(rhs.finalID)]
  } else if lhs.finalID == rhs.finalID {
    finSim = lhs.final == rhs.final ? 1.0 : 0.0
  } else {
    finSim = 0.0
  }
  guard finSim > 0 else { return 0 }
  let raw = 0.40 * initSim + 0.60 * finSim
  let doubleMismatchPenalty = (initSim < 1.0 && finSim < 1.0) ? 0.18 : 0.0
  return max(0, raw - doubleMismatchPenalty)
}

// MARK: - Layer B: Latin Phonetic Fuzzy Matcher

final class EnglishDictionaryGuard: @unchecked Sendable {
  private static let embeddedCommonWords: Set<String> = [
    "a", "an", "the", "it", "is", "in", "on", "at", "to", "of", "by", "or", "as", "be", "we", "he", "me", "my", "no", "so", "up", "go", "do", "if",
    "app", "apps", "api", "google", "apple", "meta", "microsoft", "amazon", "twitter", "youtube", "github",
    "play", "pay", "data", "log", "doc", "docs", "store", "bit", "fast", "post", "hot", "how", "code", "preview", "review",
    "work", "free", "true", "false", "file", "files", "base", "fire", "case", "test", "tests", "light", "click", "mouse",
    "day", "way", "spring", "book", "chat", "get", "story", "box", "wind", "sure", "election", "premier", "pretty", "prettier",
    "payroll", "payload", "application", "setting", "settings", "service", "services", "message", "messages", "package", "packages",
    "channel", "channels", "stripe", "notion", "sentry", "electron", "flutter", "drizzle", "swift", "react", "postman", "amplitude",
    "email", "login", "signup", "online", "offline", "website", "webpage", "browser", "backend", "frontend", "plugin", "config",
    "deploy", "devops", "status", "release", "branch", "commit", "merge", "issue", "ticket", "sprint", "meeting", "folder",
    "window", "screen", "cursor", "button", "dialog", "toggle", "widget", "layout", "header", "footer", "sidebar", "toolbar",
    "search", "filter", "export", "import", "upload", "download", "backup", "restore", "refresh", "update", "upgrade", "install",
    "remove", "delete", "create", "select", "submit", "cancel", "confirm", "default", "custom", "global", "local", "remote",
    "public", "private", "secret", "token", "session", "cookie", "cache", "queue", "worker", "thread", "process", "memory",
    "storage", "network", "request", "response", "timeout", "latency", "metric", "metrics", "monitor", "logging", "testing",
    "staging", "sandbox", "cluster", "gateway", "webhook", "profile", "account", "billing", "payment", "pricing", "invoice",
    "checkout", "receipt", "product", "feature", "version", "history", "summary", "content", "context", "comment", "section",
    "article", "chapter", "subject", "project", "company", "partner", "support", "contact", "address", "country", "chinese",
    "english", "platform", "desktop", "android", "windows", "macos", "linux",
    "can", "see", "set", "map", "was", "raw", "demo", "next", "shift", "nation", "strike", "strip", "clause", "reacts",
  ]

  private let lock = NSLock()
  private var systemWords: Set<String>?

  func isValidEnglishWord(_ word: String) -> Bool {
    isValidEnglishWord(Array(word.lowercased().utf8))
  }

  func isValidEnglishWord(_ alnumBytes: [UInt8]) -> Bool {
    guard !alnumBytes.isEmpty, alnumBytes.allSatisfy({ $0 >= 97 && $0 <= 122 }) else { return false }
    let word = String(decoding: alnumBytes, as: UTF8.self)
    let dict = loadSystemWords()
    func containsLemma(_ candidate: String) -> Bool {
      Self.embeddedCommonWords.contains(candidate) || dict.contains(candidate)
    }
    if containsLemma(word) { return true }
    // /usr/share/dict/words is lemma-only and omits regular English inflections (e.g. elections,
    // codes, nodes, downloads, updates, reviews, branches, commits). Check regular stem suffixes.
    let count = word.count
    if count >= 4, word.hasSuffix("s"), !word.hasSuffix("ss") {
      if containsLemma(String(word.dropLast(1))) { return true }
    }
    if count >= 5, word.hasSuffix("es") {
      if containsLemma(String(word.dropLast(2))) { return true }
    }
    if count >= 5, word.hasSuffix("ies") {
      if containsLemma(String(word.dropLast(3)) + "y") { return true }
    }
    if count >= 5, word.hasSuffix("ed") {
      let stem2 = String(word.dropLast(2))
      let stem1 = String(word.dropLast(1))
      if containsLemma(stem2) || containsLemma(stem1) { return true }
      if stem2.count >= 3, let last = stem2.last, stem2.dropLast().last == last,
         containsLemma(String(stem2.dropLast())) {
        return true
      }
    }
    if count >= 6, word.hasSuffix("ing") {
      let stem3 = String(word.dropLast(3))
      if containsLemma(stem3) || containsLemma(stem3 + "e") { return true }
      if stem3.count >= 3, let last = stem3.last, stem3.dropLast().last == last,
         containsLemma(String(stem3.dropLast())) {
        return true
      }
    }
    return false
  }

  private func loadSystemWords() -> Set<String> {
    lock.lock()
    if let cached = systemWords {
      lock.unlock()
      return cached
    }
    lock.unlock()

    var loaded = Set<String>()
    if let content = try? String(contentsOfFile: "/usr/share/dict/words", encoding: .utf8) {
      loaded.reserveCapacity(120_000)
      content.enumerateLines { line, _ in
        let lower = line.lowercased()
        if lower.count >= 2 && lower.count <= 24 && lower.utf8.allSatisfy({ $0 >= 97 && $0 <= 122 }) {
          loaded.insert(lower)
        }
      }
    }

    lock.lock()
    if systemWords == nil { systemWords = loaded }
    let result = systemWords ?? loaded
    lock.unlock()
    return result
  }
}

let englishDictionaryGuard = EnglishDictionaryGuard()

private struct LatinPhoneticTarget: Sendable {
  let canonical: String
  let alnumBytes: [UInt8]
  let skeletonBytes: [UInt8]
  let priority: Int
}

private func buildLatinPhoneticTargets(from entries: [WorkspaceVocabularyEntry]) -> [LatinPhoneticTarget] {
  var targets: [LatinPhoneticTarget] = []
  for (priority, entry) in entries.enumerated() {
    let canonical = entry.canonical
    var allAllowedASCII = true
    var hasUppercase = false
    for b in canonical.utf8 {
      if b >= 128 || b == 47 || b == 46 || b == 64 || b == 95 || b == 58 { // / . @ _ :
        allAllowedASCII = false
        break
      }
      if b >= 65 && b <= 90 { hasUppercase = true }
    }
    // Skip pure lowercase scraped dependencies (e.g. "settings", "packages", "services") from fuzzy rewriting.
    guard allAllowedASCII, hasUppercase else { continue }
    let alnumBytes = asciiAlnumLowercasedBytes(canonical)
    guard alnumBytes.count >= 7, alnumBytes.contains(where: { $0 >= 97 && $0 <= 122 }) else { continue }
    let skeletonBytes = englishPhoneticSkeletonBytes(alnumBytes)
    guard skeletonBytes.count >= 6 else { continue }
    targets.append(LatinPhoneticTarget(
      canonical: canonical,
      alnumBytes: alnumBytes,
      skeletonBytes: skeletonBytes,
      priority: priority
    ))
  }
  return targets
}

private func findLatinPhoneticMatches(
  analyzed: AnalyzedVocabularyInput,
  gap: Range<Int>,
  index: CompiledVocabularyIndex,
  levPrev: inout [Int],
  levCurr: inout [Int]
) -> [VocabularyMatch] {
  let n = analyzed.chars.count
  var tokens: [(charStart: Int, charEnd: Int, alnumBytes: [UInt8], hasLetter: Bool)] = []
  var pos = gap.lowerBound
  while pos < gap.upperBound {
    if isLatinTokenChar(analyzed.chars[pos]) {
      let start = pos
      var tokenBytes: [UInt8] = []
      var hasLetter = false
      while pos < gap.upperBound, isLatinTokenChar(analyzed.chars[pos]) {
        let v = analyzed.foldedScalars[pos]
        if v >= 97 && v <= 122 {
          tokenBytes.append(UInt8(v))
          hasLetter = true
        } else if v >= 48 && v <= 57 {
          tokenBytes.append(UInt8(v))
        }
        pos += 1
      }
      // Keep paths, identifiers, URLs, and accented foreign words untouched.
      let leftOK = start == 0 || !isDisallowedLatinNeighbor(analyzed.chars[start - 1], isIdeograph: analyzed.isIdeograph[start - 1])
      let rightOK = pos == n || !isDisallowedLatinNeighbor(analyzed.chars[pos], isIdeograph: analyzed.isIdeograph[pos])
      if leftOK, rightOK {
        tokens.append((start, pos, tokenBytes, hasLetter))
      }
    } else {
      pos += 1
    }
  }
  guard !tokens.isEmpty else { return [] }

  let buckets = index.latinTargetsByFirstByte
  var candidates: [(tokenStart: Int, tokenEnd: Int, charStart: Int, charEnd: Int, score: Double, canonical: String, priority: Int)] = []

  func evaluateSpan(
    tokenStart: Int,
    tokenEnd: Int,
    charStart: Int,
    charEnd: Int,
    alnum: [UInt8],
    hasLetter: Bool,
    isTwoWordCommonSpan: () -> Bool
  ) {
    guard alnum.count >= 7, hasLetter else { return }
    let skel = englishPhoneticSkeletonBytes(alnum)
    guard let firstByte = skel.first, skel.count >= 6, firstByte < 128 else { return }
    let bucket = buckets[Int(firstByte)]
    guard !bucket.isEmpty else { return }
    var checkedDictionary: Bool?
    for target in bucket {
      guard abs(skel.count - target.skeletonBytes.count) <= 2,
            !isEnglishInflectionPair(alnum, target.alnumBytes) else { continue }
      let skelMax = max(skel.count, target.skeletonBytes.count)
      let skelDist = boundedLevenshteinBytes(skel, target.skeletonBytes, limit: 2, prev: &levPrev, curr: &levCurr)
      guard skelDist <= 2 else { continue }
      let skelSim = 1.0 - Double(skelDist) / Double(skelMax)
      guard skelSim >= 0.85 else { continue }
      let rawMax = max(alnum.count, target.alnumBytes.count)
      let rawDist = boundedLevenshteinBytes(alnum, target.alnumBytes, limit: 4, prev: &levPrev, curr: &levCurr)
      let rawSim = 1.0 - Double(rawDist) / Double(rawMax)
      guard rawSim >= 0.72 else { continue }
      // Never fuzzy-rewrite valid standalone English words ("election", "premier") or pairs of valid
      // English words ("Google Play", "data log", "store it", "fast app", "code preview").
      if checkedDictionary == nil {
        checkedDictionary = (tokenEnd - tokenStart == 1)
          ? englishDictionaryGuard.isValidEnglishWord(alnum)
          : isTwoWordCommonSpan()
      }
      if checkedDictionary == true { return }
      let combinedScore = skelSim * 0.65 + rawSim * 0.35
      candidates.append((tokenStart, tokenEnd, charStart, charEnd, combinedScore, target.canonical, target.priority))
    }
  }

  var combinedAlnum: [UInt8] = []
  for i in tokens.indices {
    let tok = tokens[i]
    evaluateSpan(
      tokenStart: i,
      tokenEnd: i + 1,
      charStart: tok.charStart,
      charEnd: tok.charEnd,
      alnum: tok.alnumBytes,
      hasLetter: tok.hasLetter,
      isTwoWordCommonSpan: { false }
    )
    if i + 1 < tokens.count {
      let nextTok = tokens[i + 1]
      if nextTok.charStart == tok.charEnd + 1 && analyzed.chars[tok.charEnd] == " " {
        combinedAlnum.removeAll(keepingCapacity: true)
        combinedAlnum.append(contentsOf: tok.alnumBytes)
        combinedAlnum.append(contentsOf: nextTok.alnumBytes)
        evaluateSpan(
          tokenStart: i,
          tokenEnd: i + 2,
          charStart: tok.charStart,
          charEnd: nextTok.charEnd,
          alnum: combinedAlnum,
          hasLetter: tok.hasLetter || nextTok.hasLetter,
          isTwoWordCommonSpan: {
            englishDictionaryGuard.isValidEnglishWord(tok.alnumBytes)
              && englishDictionaryGuard.isValidEnglishWord(nextTok.alnumBytes)
          }
        )
      }
    }
  }

  guard !candidates.isEmpty else { return [] }
  candidates.sort {
    if $0.score != $1.score { return $0.score > $1.score }
    let lhsTokens = $0.tokenEnd - $0.tokenStart
    let rhsTokens = $1.tokenEnd - $1.tokenStart
    if lhsTokens != rhsTokens { return lhsTokens > rhsTokens }
    if $0.tokenStart != $1.tokenStart { return $0.tokenStart < $1.tokenStart }
    return $0.priority < $1.priority
  }
  var occupied = Array(repeating: false, count: tokens.count)
  var accepted: [VocabularyMatch] = []
  for candidate in candidates {
    guard !(candidate.tokenStart..<candidate.tokenEnd).contains(where: { occupied[$0] }) else { continue }
    for pos in candidate.tokenStart..<candidate.tokenEnd { occupied[pos] = true }
    let range = analyzed.indices[candidate.charStart]..<analyzed.indices[candidate.charEnd]
    accepted.append(VocabularyMatch(
      charStart: candidate.charStart,
      charEnd: candidate.charEnd,
      range: range,
      canonical: candidate.canonical,
      priority: candidate.priority
    ))
  }
  return accepted
}

@inline(__always)
private func isLatinTokenChar(_ character: Character) -> Bool {
  var it = character.unicodeScalars.makeIterator()
  guard let scalar = it.next(), it.next() == nil else { return false }
  let v = scalar.value
  return (v >= 65 && v <= 90)
    || (v >= 97 && v <= 122)
    || (v >= 48 && v <= 57)
    || v == 45 // '-'
}

@inline(__always)
private func isDisallowedLatinNeighbor(_ character: Character, isIdeograph: Bool) -> Bool {
  if isIdeograph { return false }
  if character == "_" || character == "/" || character == "." || character == "@" || character == ":" {
    return true
  }
  return character.isLetter || character.isNumber
}

private func asciiAlnumLowercasedBytes(_ value: String) -> [UInt8] {
  var result: [UInt8] = []
  result.reserveCapacity(value.utf8.count)
  for b in value.utf8 {
    if b >= 65 && b <= 90 {
      result.append(b + 32)
    } else if (b >= 97 && b <= 122) || (b >= 48 && b <= 57) {
      result.append(b)
    }
  }
  return result
}

private func englishPhoneticSkeletonBytes(_ alnum: [UInt8]) -> [UInt8] {
  let count = alnum.count
  var collapsed: [UInt8] = []
  collapsed.reserveCapacity(count)
  @inline(__always)
  func emit(_ b: UInt8) {
    if collapsed.last != b { collapsed.append(b) }
  }
  var i = 0
  while i < count {
    let ch = alnum[i]
    let next: UInt8 = (i + 1 < count) ? alnum[i + 1] : 0
    if ch == 112, next == 104 { // "ph" -> 'f'
      emit(102); i += 2; continue
    }
    if ch == 99, next == 107 { // "ck" -> 'k'
      emit(107); i += 2; continue
    }
    if ch == 103, next == 104 { // "gh" -> drop
      i += 2; continue
    }
    if ch == 119, next == 114 { // "wr" -> 'r'
      emit(114); i += 2; continue
    }
    if ch == 107, next == 110, i == 0 { // leading "kn" -> 'n'
      emit(110); i += 2; continue
    }
    if ch == 99, (next == 101 || next == 105 || next == 121) { // c + e/i/y -> 's'
      emit(115); i += 1; continue
    }
    switch ch {
    case 99, 113: emit(107) // c, q -> k
    case 118: emit(119) // v -> w
    case 121: emit(105) // y -> i
    default: emit(ch)
    }
    i += 1
  }
  return collapsed
}

@inline(__always)
func isEnglishInflectionPair(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
  isEnglishInflectionBytes(candidate: lhs, base: rhs)
    || isEnglishInflectionBytes(candidate: rhs, base: lhs)
}

@inline(__always)
private func isEnglishInflectionBytes(candidate: [UInt8], base: [UInt8]) -> Bool {
  let baseCount = base.count
  let diff = candidate.count - baseCount
  guard diff >= 1 && diff <= 3 else { return false }
  for i in 0..<baseCount where candidate[i] != base[i] {
    return false
  }
  if diff == 1 {
    let b0 = candidate[baseCount]
    return b0 == 115 || b0 == 100 || b0 == 121 // "s", "d", "y"
  } else if diff == 2 {
    let b0 = candidate[baseCount], b1 = candidate[baseCount + 1]
    return (b0 == 101 && (b1 == 115 || b1 == 100 || b1 == 114)) // "es", "ed", "er"
      || (b0 == 108 && b1 == 121) // "ly"
  } else {
    let b0 = candidate[baseCount], b1 = candidate[baseCount + 1], b2 = candidate[baseCount + 2]
    return (b0 == 105 && b1 == 110 && b2 == 103) // "ing"
      || (b0 == 105 && b1 == 101 && b2 == 115) // "ies"
  }
}

private func boundedLevenshteinBytes(
  _ lhs: [UInt8],
  _ rhs: [UInt8],
  limit: Int,
  prev: inout [Int],
  curr: inout [Int]
) -> Int {
  let lhsCount = lhs.count
  let rhsCount = rhs.count
  if abs(lhsCount - rhsCount) > limit { return limit + 1 }
  let rowSize = rhsCount + 1
  if prev.count < rowSize {
    prev = Array(repeating: 0, count: rowSize)
    curr = Array(repeating: 0, count: rowSize)
  }
  for j in 0...rhsCount { prev[j] = j }
  for i in 0..<lhsCount {
    let left = lhs[i]
    curr[0] = i + 1
    var rowMin = i + 1
    for j in 0..<rhsCount {
      let cost = min(
        curr[j] + 1,
        prev[j + 1] + 1,
        prev[j] + (left == rhs[j] ? 0 : 1)
      )
      curr[j + 1] = cost
      if cost < rowMin { rowMin = cost }
    }
    if rowMin > limit { return limit + 1 }
    swap(&prev, &curr)
  }
  return prev[rhsCount]
}

private func isVocabularyWordCharacter(_ character: Character) -> Bool {
  // Han aliases also occur directly beside Chinese prose, without word separators.
  character == "_" || ((character.isLetter || character.isNumber)
    && !isVocabularyIdeograph(character))
}

private func isVocabularyIdeograph(_ character: Character) -> Bool {
  character.unicodeScalars.contains { $0.properties.isIdeographic }
}
