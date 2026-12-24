import CryptoKit
import Darwin
import Foundation

enum ModelDownloadMirror: String, CaseIterable, Codable, Equatable, Hashable, Sendable {
  case hfMirror = "hf-mirror"
  case huggingFace = "huggingface"
  case customTeam = "custom"

  var title: String {
    switch self {
    case .hfMirror: "国内加速镜像（HF-Mirror，推荐）"
    case .huggingFace: "HuggingFace 官方源"
    case .customTeam: "团队自建 / 内网镜像源"
    }
  }

  var shortTitle: String {
    switch self {
    case .hfMirror: "国内加速镜像"
    case .huggingFace: "HuggingFace"
    case .customTeam: "团队镜像源"
    }
  }
}

struct ModelDownloadSourceConfig: Codable, Equatable, Sendable {
  var mirror: ModelDownloadMirror
  var customBaseURL: String

  static let `default` = ModelDownloadSourceConfig(
    mirror: .hfMirror,
    customBaseURL: ""
  )
}

struct TeamDistributionConfig: Codable, Equatable, Sendable {
  var teamName: String?
  var defaultMirror: ModelDownloadMirror?
  var customMirrorBaseURL: String?
  var defaultModelProfile: String?
  var updateManifestURL: String?
  var defaultLLMBaseURL: String?
  var defaultLLMModel: String?

  static func loadDefault(
    appSupportRoot: URL = defaultQwenModelsRootURL.deletingLastPathComponent(),
    bundleResourceURL: URL? = Bundle.main.resourceURL
  ) -> TeamDistributionConfig? {
    // Signed bundle config takes precedence over user-writable Application Support to prevent local shadowing.
    let candidates = [
      bundleResourceURL?.appendingPathComponent("team-config.json"),
      appSupportRoot.appendingPathComponent("team-config.json"),
    ].compactMap { $0 }
    for url in candidates {
      guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
            values.isRegularFile == true,
            values.isSymbolicLink != true,
            let size = values.fileSize, size > 0, size <= 64 * 1024,
            let data = try? Data(contentsOf: url),
            data.count <= 64 * 1024,
            let decoded = try? JSONDecoder().decode(TeamDistributionConfig.self, from: data) else {
        continue
      }
      return decoded
    }
    return nil
  }
}

enum ModelDownloadStage: String, Equatable, Sendable {
  case connecting
  case downloading
  case verifying
  case installing
  case completed
}

struct ModelDownloadProgress: Equatable, Sendable {
  let artifact: QwenModelArtifact
  let receivedBytes: Int64
  let totalBytes: Int64
  let bytesPerSecond: Double
  let stage: ModelDownloadStage

  var fractionCompleted: Double {
    guard totalBytes > 0 else { return 0 }
    return min(1.0, max(0.0, Double(receivedBytes) / Double(totalBytes)))
  }

  var formattedReceived: String {
    formatByteSize(receivedBytes)
  }

  var formattedTotal: String {
    formatByteSize(totalBytes)
  }

  var formattedSpeed: String {
    guard bytesPerSecond > 1_024 else { return "" }
    let mbps = bytesPerSecond / 1_048_576.0
    if mbps >= 1.0 {
      return String(format: "%.1f MB/s", mbps)
    }
    return String(format: "%.0f KB/s", bytesPerSecond / 1_024.0)
  }
}

func formatByteSize(_ bytes: Int64) -> String {
  let value = Double(max(0, bytes))
  let gib = 1_073_741_824.0
  let mib = 1_048_576.0
  if value >= gib {
    return String(format: "%.2f GiB", value / gib)
  }
  if value >= mib {
    return String(format: "%.0f MiB", value / mib)
  }
  return String(format: "%.0f KiB", value / 1_024.0)
}

enum ModelDownloadError: LocalizedError, Equatable {
  case artifactNotDownloadable
  case invalidMirrorURL
  case httpError(Int)
  case invalidRedirect
  case sizeMismatch(expected: Int64, actual: Int64)
  case checksumMismatch
  case ioFailure(String)

  var errorDescription: String? {
    switch self {
    case .artifactNotDownloadable:
      "该模型条目未配置在线下载地址，请通过“本地导入”安装。"
    case .invalidMirrorURL:
      "镜像地址无效。外网地址需使用 https://，内网/本机地址可使用 http:// 或 https://，且不能包含凭据或非法路径。"
    case .httpError(let code):
      "模型服务器返回 HTTP \(code)，请切换镜像源或稍后重试。"
    case .invalidRedirect:
      "模型下载重定向超过上限或跳转到不安全地址。"
    case .sizeMismatch(let expected, let actual):
      "模型文件大小校验失败（期望 \(formatByteSize(expected))，实际 \(formatByteSize(actual))），已自动清理损坏缓存。"
    case .checksumMismatch:
      "模型 SHA-256 校验未通过，文件可能已损坏或与官方版本不一致，已自动清理。"
    case .ioFailure(let message):
      "写入模型文件失败：\(message)"
    }
  }
}

let defaultModelCacheRootURL = defaultQwenModelsRootURL

enum ModelDownloader {
  private static let maxRedirects = 8

  static func alternatePublicMirror(for mirror: ModelDownloadMirror) -> ModelDownloadMirror? {
    switch mirror {
    case .hfMirror: .huggingFace
    case .huggingFace: .hfMirror
    case .customTeam: nil
    }
  }

  static func isTransientDownloadError(_ error: Error) -> Bool {
    if error is CancellationError {
      return false
    }
    if let urlError = error as? URLError {
      switch urlError.code {
      case .timedOut,
           .networkConnectionLost,
           .cannotConnectToHost,
           .cannotFindHost,
           .dnsLookupFailed,
           .notConnectedToInternet,
           .resourceUnavailable:
        return true
      default:
        return false
      }
    }
    if let downloadError = error as? ModelDownloadError {
      if case .httpError(let statusCode) = downloadError {
        return statusCode == 408 || statusCode == 429 || (500...599).contains(statusCode)
      }
      return false
    }
    return false
  }

  static func isPrivateOrLocalHost(_ host: String) -> Bool {
    let lower = host.lowercased()
    if lower == "localhost" || lower == "127.0.0.1" || lower == "::1" || lower == "[::1]" {
      return true
    }
    if lower.hasSuffix(".local") || lower.hasSuffix(".internal") || lower.hasSuffix(".lan") || lower.hasSuffix(".corp") {
      return true
    }
    // Single-label enterprise intranet hostnames (e.g. "models", "nas")
    if !lower.contains(".") && !lower.contains(":") {
      return true
    }
    // RFC1918 private IPv4 ranges: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16
    let octets = lower.split(separator: ".").compactMap { Int($0) }
    if octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) {
      if octets[0] == 10 { return true }
      if octets[0] == 172 && (16...31).contains(octets[1]) { return true }
      if octets[0] == 192 && octets[1] == 168 { return true }
      if octets[0] == 127 { return true }
    }
    return false
  }

  static func validatedDownloadURL(_ raw: String, allowPrivateHTTP: Bool) throws -> URL {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty,
          trimmed.utf8.count <= 4096,
          trimmed.utf8.allSatisfy({ (33...126).contains($0) && $0 != 92 }),
          let parts = URLComponents(string: trimmed),
          let scheme = parts.scheme?.lowercased(),
          let host = parts.host?.lowercased(), !host.isEmpty, host.count <= 253,
          parts.user == nil, parts.password == nil, parts.fragment == nil,
          parts.port == nil || (1...65535).contains(parts.port!),
          let decodedPath = parts.percentEncodedPath.removingPercentEncoding,
          !decodedPath.contains("\\"),
          decodedPath.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }),
          !decodedPath.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
          let url = parts.url else {
      throw ModelDownloadError.invalidMirrorURL
    }
    if scheme == "https" {
      return url
    }
    if scheme == "http" && allowPrivateHTTP && isPrivateOrLocalHost(host) {
      return url
    }
    throw ModelDownloadError.invalidMirrorURL
  }

  static func downloadURL(
    for artifact: QwenModelArtifact,
    source: ModelDownloadSourceConfig
  ) throws -> URL {
    switch source.mirror {
    case .hfMirror:
      guard !artifact.huggingFaceRepo.isEmpty else { throw ModelDownloadError.artifactNotDownloadable }
      let urlString = "https://hf-mirror.com/\(artifact.huggingFaceRepo)/resolve/\(artifact.huggingFaceRevision)/\(artifact.filename)"
      return try validatedDownloadURL(urlString, allowPrivateHTTP: false)
    case .huggingFace:
      guard !artifact.huggingFaceRepo.isEmpty else { throw ModelDownloadError.artifactNotDownloadable }
      let urlString = "https://huggingface.co/\(artifact.huggingFaceRepo)/resolve/\(artifact.huggingFaceRevision)/\(artifact.filename)"
      return try validatedDownloadURL(urlString, allowPrivateHTTP: false)
    case .customTeam:
      let rawBase = source.customBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !rawBase.isEmpty else { throw ModelDownloadError.invalidMirrorURL }
      if rawBase.contains("{filename}") || rawBase.contains("{repo}") || rawBase.contains("{profile}") {
        let expanded = rawBase
          .replacingOccurrences(of: "{repo}", with: artifact.huggingFaceRepo)
          .replacingOccurrences(of: "{revision}", with: artifact.huggingFaceRevision)
          .replacingOccurrences(of: "{filename}", with: artifact.filename)
          .replacingOccurrences(of: "{profile}", with: artifact.profile.rawValue)
        return try validatedDownloadURL(expanded, allowPrivateHTTP: true)
      }
      let baseURL = try validatedDownloadURL(rawBase, allowPrivateHTTP: true)
      let normalized = baseURL.absoluteString.hasSuffix("/")
        ? baseURL.absoluteString
        : baseURL.absoluteString + "/"
      return try validatedDownloadURL(normalized + artifact.filename, allowPrivateHTTP: true)
    }
  }

  static func partialDownloadURL(
    for artifact: QwenModelArtifact,
    modelsRoot: URL = defaultQwenModelsRootURL
  ) -> URL {
    modelsRoot
      .resolvingSymlinksInPath()
      .standardizedFileURL
      .appendingPathComponent(".downloads", isDirectory: true)
      .appendingPathComponent("\(artifact.sha256).part")
  }

  static func partialDownloadBytes(
    for artifact: QwenModelArtifact,
    modelsRoot: URL = defaultQwenModelsRootURL
  ) -> Int64 {
    let url = partialDownloadURL(for: artifact, modelsRoot: modelsRoot)
    guard let values = try? url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
          values.isRegularFile == true,
          let size = values.fileSize else { return 0 }
    return Int64(size)
  }

  static func cleanPartialDownload(
    for artifact: QwenModelArtifact,
    modelsRoot: URL = defaultQwenModelsRootURL
  ) {
    let url = partialDownloadURL(for: artifact, modelsRoot: modelsRoot)
    try? FileManager.default.removeItem(at: url)
  }

  @discardableResult
  static func cleanupStalePartialDownloads(
    in cacheRoot: URL = defaultModelCacheRootURL,
    olderThan maxAge: TimeInterval = 7 * 86_400,
    now: Date = Date()
  ) -> Int {
    let fm = FileManager.default
    let resolvedRoot = cacheRoot.resolvingSymlinksInPath().standardizedFileURL
    var candidateDirs: [URL] = [resolvedRoot]
    if resolvedRoot.lastPathComponent != ".downloads" {
      candidateDirs.append(resolvedRoot.appendingPathComponent(".downloads", isDirectory: true))
    }
    var removedCount = 0
    for dir in candidateDirs {
      guard let items = try? fm.contentsOfDirectory(
        at: dir,
        includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey],
        options: []
      ) else {
        continue
      }
      for item in items where item.pathExtension.lowercased() == "part" {
        guard let values = try? item.resourceValues(
          forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .contentModificationDateKey]
        ),
              values.isRegularFile == true,
              values.isSymbolicLink != true,
              let modifiedAt = values.contentModificationDate else {
          continue
        }
        if now.timeIntervalSince(modifiedAt) > maxAge {
          if (try? fm.removeItem(at: item)) != nil {
            removedCount += 1
          }
        }
      }
    }
    return removedCount
  }

  static func computeStreamingSHA256(at url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
      try Task.checkCancellation()
      hasher.update(data: chunk)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
  }

  @discardableResult
  static func downloadAndInstall(
    artifact: QwenModelArtifact,
    source: ModelDownloadSourceConfig,
    modelsRoot: URL = defaultQwenModelsRootURL,
    configuration: URLSessionConfiguration = .ephemeral,
    maxRetries: Int = 2,
    retryBaseDelay: TimeInterval = 0.5,
    progress: @escaping @Sendable (ModelDownloadProgress) -> Void = { _ in }
  ) async throws -> InstalledQwenModel {
    try Task.checkCancellation()
    let rootURL = modelsRoot.resolvingSymlinksInPath().standardizedFileURL
    _ = cleanupStalePartialDownloads(in: rootURL)
    let locations = qwenModelLocations(for: artifact, modelsRoot: rootURL)
    if validModel(
      at: locations.modelURL,
      receiptURL: locations.receiptURL,
      expectedSize: artifact.size,
      expectedSHA256: artifact.sha256
    ) {
      progress(ModelDownloadProgress(
        artifact: artifact,
        receivedBytes: Int64(artifact.size),
        totalBytes: Int64(artifact.size),
        bytesPerSecond: 0,
        stage: .completed
      ))
      return InstalledQwenModel(
        artifact: artifact,
        modelURL: locations.modelURL,
        receiptURL: locations.receiptURL
      )
    }

    let primaryURL = try downloadURL(for: artifact, source: source)
    var candidateTargets: [(url: URL, allowPrivateHTTP: Bool)] = [
      (primaryURL, source.mirror == .customTeam),
    ]
    if let fallbackMirror = alternatePublicMirror(for: source.mirror) {
      let fallbackSource = ModelDownloadSourceConfig(mirror: fallbackMirror, customBaseURL: "")
      if let fallbackURL = try? downloadURL(for: artifact, source: fallbackSource),
         fallbackURL != primaryURL {
        candidateTargets.append((fallbackURL, false))
      }
    }

    let fileManager = FileManager.default
    let downloadsDir = rootURL.appendingPathComponent(".downloads", isDirectory: true)
    try fileManager.createDirectory(
      at: downloadsDir,
      withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700]
    )

    let partURL = partialDownloadURL(for: artifact, modelsRoot: rootURL)
    if let attrs = try? fileManager.attributesOfItem(atPath: partURL.path),
       attrs[.type] as? FileAttributeType == .typeRegular,
       let existing = (attrs[.size] as? NSNumber)?.intValue,
       existing > artifact.size {
      try? fileManager.removeItem(at: partURL)
    }

    let existingAfterCheck = ((try? fileManager.attributesOfItem(atPath: partURL.path))?[.size] as? NSNumber)?.intValue
    let alreadyDownloadedFull = existingAfterCheck == artifact.size
    if !alreadyDownloadedFull {
      let effectiveMaxRetries = max(0, maxRetries)
      let effectiveBaseDelay = max(0.0, retryBaseDelay)
      var lastTransientError: Error?
      var transferSucceeded = false

      mirrorLoop: for (mirrorIndex, target) in candidateTargets.enumerated() {
        for attempt in 0...effectiveMaxRetries {
          try Task.checkCancellation()

          var resumeOffset: Int64 = 0
          if let attrs = try? fileManager.attributesOfItem(atPath: partURL.path),
             attrs[.type] as? FileAttributeType == .typeRegular,
             let existing = (attrs[.size] as? NSNumber)?.intValue {
            if existing == artifact.size {
              transferSucceeded = true
              break mirrorLoop
            } else if existing > 0 && existing < artifact.size {
              resumeOffset = Int64(existing)
            } else if existing > artifact.size {
              try? fileManager.removeItem(at: partURL)
            }
          }

          let remainingBytes = max(Int64(0), Int64(artifact.size) - resumeOffset)
          if let avail = try? downloadsDir.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage,
             avail > 0,
             avail < remainingBytes + 64 * 1024 * 1024 {
            let needMB = (remainingBytes + 64 * 1024 * 1024) / (1024 * 1024)
            throw ModelDownloadError.ioFailure("磁盘剩余空间不足（至少需要约 \(needMB) MB）")
          }
          progress(ModelDownloadProgress(
            artifact: artifact,
            receivedBytes: resumeOffset,
            totalBytes: Int64(artifact.size),
            bytesPerSecond: 0,
            stage: .connecting
          ))

          let transfer = ModelFileTransfer(
            url: target.url,
            artifact: artifact,
            destinationURL: partURL,
            resumeOffset: resumeOffset,
            allowPrivateHTTP: target.allowPrivateHTTP,
            maxRedirects: maxRedirects,
            progress: progress
          )
          do {
            try await transfer.run(configuration: configuration)
            transferSucceeded = true
            break mirrorLoop
          } catch {
            if Task.isCancelled || error is CancellationError || (error as? URLError)?.code == .cancelled {
              throw CancellationError()
            }
            if let downloadErr = error as? ModelDownloadError, case .sizeMismatch = downloadErr {
              try? fileManager.removeItem(at: partURL)
              throw downloadErr
            }
            guard isTransientDownloadError(error) else {
              throw error
            }
            lastTransientError = error
            if attempt < effectiveMaxRetries {
              if effectiveBaseDelay > 0 {
                let backoff = effectiveBaseDelay * Double(1 << min(attempt, 10))
                let nanos = UInt64(min(backoff, 30.0) * 1_000_000_000)
                try await Task.sleep(nanoseconds: nanos)
              } else {
                try Task.checkCancellation()
              }
            } else if mirrorIndex + 1 < candidateTargets.count {
              try Task.checkCancellation()
            }
          }
        }
      }

      if !transferSucceeded {
        throw lastTransientError ?? ModelDownloadError.ioFailure("模型下载失败")
      }
    }

    try Task.checkCancellation()
    progress(ModelDownloadProgress(
      artifact: artifact,
      receivedBytes: Int64(artifact.size),
      totalBytes: Int64(artifact.size),
      bytesPerSecond: 0,
      stage: .verifying
    ))

    guard let finalAttrs = try? fileManager.attributesOfItem(atPath: partURL.path),
          finalAttrs[.type] as? FileAttributeType == .typeRegular,
          let actualSize = (finalAttrs[.size] as? NSNumber)?.intValue else {
      try? fileManager.removeItem(at: partURL)
      throw ModelDownloadError.ioFailure("临时文件不存在")
    }
    guard actualSize == artifact.size else {
      try? fileManager.removeItem(at: partURL)
      throw ModelDownloadError.sizeMismatch(expected: Int64(artifact.size), actual: Int64(actualSize))
    }

    let digest = try computeStreamingSHA256(at: partURL)
    guard digest == artifact.sha256 else {
      try? fileManager.removeItem(at: partURL)
      throw ModelDownloadError.checksumMismatch
    }

    try Task.checkCancellation()
    progress(ModelDownloadProgress(
      artifact: artifact,
      receivedBytes: Int64(artifact.size),
      totalBytes: Int64(artifact.size),
      bytesPerSecond: 0,
      stage: .installing
    ))

    let destinationURL = locations.modelURL.resolvingSymlinksInPath().standardizedFileURL
    let destinationDir = destinationURL.deletingLastPathComponent()
    try fileManager.createDirectory(at: destinationDir, withIntermediateDirectories: true)

    let syncHandle = try FileHandle(forWritingTo: partURL)
    defer { try? syncHandle.close() }
    try syncHandle.synchronize()
    try syncHandle.close()

    guard rename(partURL.path, destinationURL.path) == 0 else {
      throw ModelDownloadError.ioFailure(String(cString: strerror(errno)))
    }
    try? artifact.sha256.write(to: locations.receiptURL, atomically: true, encoding: .utf8)

    // Remove older sibling variants of the same profile after atomic install succeeds.
    let profileRoot = rootURL.appendingPathComponent(artifact.profile.storageDirectoryName, isDirectory: true)
    if let siblings = try? fileManager.contentsOfDirectory(at: profileRoot, includingPropertiesForKeys: nil) {
      for sibling in siblings where sibling.lastPathComponent != artifact.sha256 {
        try? fileManager.removeItem(at: sibling)
      }
    }

    progress(ModelDownloadProgress(
      artifact: artifact,
      receivedBytes: Int64(artifact.size),
      totalBytes: Int64(artifact.size),
      bytesPerSecond: 0,
      stage: .completed
    ))

    return InstalledQwenModel(
      artifact: artifact,
      modelURL: destinationURL,
      receiptURL: locations.receiptURL
    )
  }
}

private final class ModelFileTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let url: URL
  private let artifact: QwenModelArtifact
  private let destinationURL: URL
  private let resumeOffset: Int64
  private let allowPrivateHTTP: Bool
  private let maxRedirects: Int
  private let progress: @Sendable (ModelDownloadProgress) -> Void

  private let lock = NSLock()
  private var task: URLSessionDataTask?
  private var continuation: CheckedContinuation<Void, Error>?
  private var output: FileHandle?
  private var cancelled = false
  private var failure: Error?
  private var redirects = 0
  private var received: Int64 = 0
  private var sessionBytes: Int64 = 0
  private var startedAt: TimeInterval = 0
  private var lastReportedBytes: Int64 = 0
  private var lastReportedAt: TimeInterval = 0

  init(
    url: URL,
    artifact: QwenModelArtifact,
    destinationURL: URL,
    resumeOffset: Int64,
    allowPrivateHTTP: Bool,
    maxRedirects: Int,
    progress: @escaping @Sendable (ModelDownloadProgress) -> Void
  ) {
    self.url = url
    self.artifact = artifact
    self.destinationURL = destinationURL
    self.resumeOffset = resumeOffset
    self.allowPrivateHTTP = allowPrivateHTTP
    self.maxRedirects = maxRedirects
    self.progress = progress
  }

  func run(configuration: URLSessionConfiguration) async throws {
    let config = configuration.copy() as! URLSessionConfiguration
    config.timeoutIntervalForRequest = 45
    config.timeoutIntervalForResource = 60 * 60
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    defer {
      session.invalidateAndCancel()
      lock.withLock {
        try? output?.close()
        output = nil
      }
    }

    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        lock.withLock {
          guard !cancelled else {
            continuation.resume(throwing: CancellationError())
            return
          }
          self.continuation = continuation
          self.startedAt = ProcessInfo.processInfo.systemUptime
          self.lastReportedAt = self.startedAt
          let task = session.dataTask(with: makeRequest(for: url))
          self.task = task
          task.resume()
        }
      }
    } onCancel: {
      self.lock.withLock {
        self.cancelled = true
        self.task?.cancel()
      }
    }
  }

  private func makeRequest(for targetURL: URL) -> URLRequest {
    var request = URLRequest(url: targetURL)
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    request.setValue("Linea-Lite/0.3", forHTTPHeaderField: "User-Agent")
    if resumeOffset > 0 {
      request.setValue("bytes=\(resumeOffset)-", forHTTPHeaderField: "Range")
    }
    return request
  }

  func urlSession(
    _ session: URLSession,
    task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    let next: URLRequest? = lock.withLock {
      redirects += 1
      let initialWasHTTPS = url.scheme?.lowercased() == "https"
      guard redirects <= maxRedirects,
            let nextURL = newRequest.url,
            let validated = try? ModelDownloader.validatedDownloadURL(
              nextURL.absoluteString,
              allowPrivateHTTP: allowPrivateHTTP && !initialWasHTTPS
            ),
            let nextHost = validated.host?.lowercased(),
            allowPrivateHTTP || !ModelDownloader.isPrivateOrLocalHost(nextHost) else {
        failure = ModelDownloadError.invalidRedirect
        return nil
      }
      return makeRequest(for: validated)
    }
    completionHandler(next)
  }

  func urlSession(
    _ session: URLSession,
    dataTask: URLSessionDataTask,
    didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    let disposition: URLSession.ResponseDisposition = lock.withLock {
      guard let http = response as? HTTPURLResponse else {
        failure = ModelDownloadError.httpError(0)
        return .cancel
      }
      if http.statusCode == 416 {
        try? FileManager.default.removeItem(at: destinationURL)
        failure = ModelDownloadError.httpError(416)
        return .cancel
      }
      guard http.statusCode == 200 || (http.statusCode == 206 && resumeOffset > 0) else {
        failure = ModelDownloadError.httpError(http.statusCode)
        return .cancel
      }
      if let encoding = http.value(forHTTPHeaderField: "Content-Encoding")?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
         !encoding.isEmpty, encoding != "identity" {
        failure = ModelDownloadError.invalidRedirect
        return .cancel
      }
      let expectedTotal = Int64(artifact.size)
      let contentLength = response.expectedContentLength
      if http.statusCode == 200, contentLength > 0, contentLength != expectedTotal {
        try? FileManager.default.removeItem(at: destinationURL)
        failure = ModelDownloadError.sizeMismatch(expected: expectedTotal, actual: contentLength)
        return .cancel
      }
      if http.statusCode == 206 {
        if let contentRange = http.value(forHTTPHeaderField: "Content-Range") {
          // Validate standard "bytes <start>-<end>/<total>" so misbehaving proxies cannot corrupt offsets.
          let trimmedRange = contentRange.trimmingCharacters(in: .whitespaces)
          guard trimmedRange.lowercased().hasPrefix("bytes ") else {
            try? FileManager.default.removeItem(at: destinationURL)
            failure = ModelDownloadError.sizeMismatch(expected: expectedTotal, actual: resumeOffset)
            return .cancel
          }
          let spec = String(trimmedRange.dropFirst(6))
          let slashParts = spec.split(separator: "/", maxSplits: 1)
          let dashParts = slashParts.first?.split(separator: "-", maxSplits: 1) ?? []
          guard slashParts.count == 2, dashParts.count == 2,
                let startByte = Int64(dashParts[0]),
                let endByte = Int64(dashParts[1]),
                let totalBytes = Int64(slashParts[1]),
                startByte == resumeOffset,
                totalBytes == expectedTotal,
                endByte >= startByte else {
            try? FileManager.default.removeItem(at: destinationURL)
            failure = ModelDownloadError.sizeMismatch(expected: expectedTotal, actual: resumeOffset)
            return .cancel
          }
        }
        if contentLength > 0, resumeOffset + contentLength != expectedTotal {
          try? FileManager.default.removeItem(at: destinationURL)
          failure = ModelDownloadError.sizeMismatch(expected: expectedTotal, actual: resumeOffset + contentLength)
          return .cancel
        }
      }
      do {
        let fm = FileManager.default
        if http.statusCode == 206 && resumeOffset > 0 {
          guard fm.fileExists(atPath: destinationURL.path) else {
            failure = ModelDownloadError.ioFailure("断点缓存文件已失效，请重新下载")
            return .cancel
          }
          let handle = try FileHandle(forWritingTo: destinationURL)
          try handle.seekToEnd()
          output = handle
          received = resumeOffset
        } else {
          if fm.fileExists(atPath: destinationURL.path) {
            try fm.removeItem(at: destinationURL)
          }
          guard fm.createFile(atPath: destinationURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            failure = ModelDownloadError.ioFailure("无法创建临时下载文件")
            return .cancel
          }
          output = try FileHandle(forWritingTo: destinationURL)
          received = 0
        }
        sessionBytes = 0
        startedAt = ProcessInfo.processInfo.systemUptime
        lastReportedBytes = received
        lastReportedAt = startedAt
        return .allow
      } catch {
        failure = ModelDownloadError.ioFailure(error.localizedDescription)
        return .cancel
      }
    }
    completionHandler(disposition)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
    let update: ModelDownloadProgress? = lock.withLock {
      guard failure == nil, !cancelled else { return nil }
      let expectedTotal = Int64(artifact.size)
      guard Int64(chunk.count) <= expectedTotal - received else {
        try? output?.close()
        output = nil
        try? FileManager.default.removeItem(at: destinationURL)
        failure = ModelDownloadError.sizeMismatch(expected: expectedTotal, actual: received + Int64(chunk.count))
        dataTask.cancel()
        return nil
      }
      do {
        try output?.write(contentsOf: chunk)
      } catch {
        failure = ModelDownloadError.ioFailure(error.localizedDescription)
        dataTask.cancel()
        return nil
      }
      received += Int64(chunk.count)
      sessionBytes += Int64(chunk.count)
      let now = ProcessInfo.processInfo.systemUptime
      let elapsedSinceReport = now - lastReportedAt
      guard received - lastReportedBytes >= 256 * 1024 || elapsedSinceReport >= 0.15 || received == expectedTotal else {
        return nil
      }
      lastReportedBytes = received
      lastReportedAt = now
      let totalElapsed = max(0.05, now - startedAt)
      let speed = Double(sessionBytes) / totalElapsed
      return ModelDownloadProgress(
        artifact: artifact,
        receivedBytes: received,
        totalBytes: expectedTotal,
        bytesPerSecond: speed,
        stage: .downloading
      )
    }
    if let update {
      progress(update)
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let outcome: (CheckedContinuation<Void, Error>?, Result<Void, Error>, ModelDownloadProgress?) = lock.withLock {
      let cont = self.continuation
      self.continuation = nil
      self.task = nil
      try? self.output?.close()
      self.output = nil

      let expectedTotal = Int64(artifact.size)
      if cancelled {
        return (cont, .failure(CancellationError()), nil)
      }
      if let err = failure ?? error {
        return (cont, .failure(err), nil)
      }
      guard received == expectedTotal else {
        return (cont, .failure(ModelDownloadError.sizeMismatch(expected: expectedTotal, actual: received)), nil)
      }
      let totalElapsed = max(0.05, ProcessInfo.processInfo.systemUptime - startedAt)
      let finalProgress = ModelDownloadProgress(
        artifact: artifact,
        receivedBytes: received,
        totalBytes: expectedTotal,
        bytesPerSecond: Double(sessionBytes) / totalElapsed,
        stage: .downloading
      )
      return (cont, .success(()), finalProgress)
    }
    if let finalProgress = outcome.2 {
      progress(finalProgress)
    }
    outcome.0?.resume(with: outcome.1)
  }
}
