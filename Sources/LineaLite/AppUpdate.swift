import Foundation
import CryptoKit
import CoreServices
import Security

enum AppUpdateError: LocalizedError, Equatable {
  case invalidURL
  case invalidVersion
  case invalidManifest
  case incompatibleSystem(String)
  case invalidResponse
  case tooLarge
  case verificationFailed
  case signatureVerificationFailed
  case invalidDestination

  var errorDescription: String? {
    switch self {
    case .invalidURL: "请填写有效的 HTTPS 更新地址（域名主机，不含账号密码、片段或非法路径）。"
    case .invalidVersion: "版本号格式无效（需为 1–3 段纯数字且不含前导零）。"
    case .invalidManifest: "更新清单格式无效或版本不受支持。"
    case .incompatibleSystem(let version): "该更新需要 macOS \(version) 或更高版本。"
    case .invalidResponse: "更新服务器返回了无效响应或重定向。"
    case .tooLarge: "更新文件体积超过安全上限。"
    case .verificationFailed: "下载的 DMG 未通过体积、格式或 SHA-256 校验。"
    case .signatureVerificationFailed: "更新清单签名或安装包开发者团队签名校验未通过，已拦截安装。"
    case .invalidDestination: "请选择有效的本地目录保存 .dmg 安装包。"
    }
  }
}

struct AppUpdateVersion: Comparable, Sendable {
  private let components: [Int]

  init(_ value: String) throws {
    let parts = value.split(separator: ".", omittingEmptySubsequences: false)
    guard (1...3).contains(parts.count), parts.allSatisfy({ part in
      (1...9).contains(part.utf8.count)
        && part.utf8.allSatisfy { (48...57).contains($0) }
        && (part.count == 1 || part.first != "0")
    }) else { throw AppUpdateError.invalidVersion }
    components = parts.map { Int($0)! } + Array(repeating: 0, count: 3 - parts.count)
  }

  static func < (lhs: Self, rhs: Self) -> Bool {
    lhs.components.lexicographicallyPrecedes(rhs.components)
  }
}

struct AppUpdateManifest: Codable, Equatable, Sendable {
  let schemaVersion: Int
  let version: String
  let minimumSystemVersion: String
  let downloadURL: URL
  let sha256: String
  let byteCount: Int64?
  let signature: String?
  let releaseNotes: String?

  init(
    schemaVersion: Int,
    version: String,
    minimumSystemVersion: String,
    downloadURL: URL,
    sha256: String,
    byteCount: Int64?,
    signature: String? = nil,
    releaseNotes: String? = nil
  ) {
    self.schemaVersion = schemaVersion
    self.version = version
    self.minimumSystemVersion = minimumSystemVersion
    self.downloadURL = downloadURL
    self.sha256 = sha256
    self.byteCount = byteCount
    self.signature = signature
    self.releaseNotes = releaseNotes
  }

  fileprivate enum CodingKeys: String, CodingKey, CaseIterable {
    case schemaVersion, version, minimumSystemVersion, downloadURL, sha256, byteCount, signature, releaseNotes
  }

  var canonicalSigningPayload: Data {
    let sizeField = byteCount.map(String.init) ?? ""
    let payload = "linea-update-v1\n\(schemaVersion)\n\(version)\n\(minimumSystemVersion)\n\(downloadURL.absoluteString)\n\(sha256)\n\(sizeField)"
    return Data(payload.utf8)
  }

  func validate() throws {
    guard schemaVersion == 1 else { throw AppUpdateError.invalidManifest }
    _ = try AppUpdateVersion(version)
    _ = try AppUpdateVersion(minimumSystemVersion)
    _ = try AppUpdate.validatedHTTPSURL(downloadURL.absoluteString)
    guard downloadURL.pathExtension.lowercased() == "dmg", !downloadURL.hasDirectoryPath,
          sha256.utf8.count == 64,
          sha256.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else {
      throw AppUpdateError.invalidManifest
    }
    if let byteCount, !(512...AppUpdate.maximumDownloadBytes).contains(byteCount) {
      throw AppUpdateError.invalidManifest
    }
    if let signature {
      guard let sigData = Data(base64Encoded: signature), sigData.count == 64 else {
        throw AppUpdateError.signatureVerificationFailed
      }
    }
    if let releaseNotes, releaseNotes.count > 8_192 {
      throw AppUpdateError.invalidManifest
    }
  }
}

struct AppUpdateProgress: Sendable {
  let receivedBytes: Int64
  let totalBytes: Int64?

  var fractionCompleted: Double? {
    totalBytes.flatMap { $0 > 0 ? min(1, Double(receivedBytes) / Double($0)) : nil }
  }
}

enum AppUpdate {
  static let maximumManifestBytes: Int64 = 64 * 1024
  static let maximumDownloadBytes: Int64 = 1024 * 1024 * 1024

  /// Optional Ed25519 public key (32-byte raw key, base64-encoded) configured in Info.plist (`LineaUpdatePublicKey`).
  static var pinnedPublicKeyBase64: String? {
    let raw = (Bundle.main.object(forInfoDictionaryKey: "LineaUpdatePublicKey") as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return (raw?.isEmpty == false) ? raw : nil
  }

  /// Extracts the running app's Apple Developer Team ID (`subject.OU`) when signed with Developer ID.
  /// Returns `nil` for unsigned/ad-hoc/self-signed local builds and CLI test runners.
  static func currentBundleTeamID() -> String? {
    var code: SecCode?
    guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
    var staticCode: SecStaticCode?
    guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
    var infoCF: CFDictionary?
    guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoCF) == errSecSuccess,
          let info = infoCF as? [String: Any],
          let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String,
          teamID.count == 10,
          teamID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
      return nil
    }
    return teamID
  }

  static func verifyManifestSignature(_ manifest: AppUpdateManifest, publicKeyBase64: String) throws {
    guard let keyData = Data(base64Encoded: publicKeyBase64),
          let publicKey = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData),
          let signatureBase64 = manifest.signature,
          let signatureData = Data(base64Encoded: signatureBase64),
          signatureData.count == 64,
          publicKey.isValidSignature(signatureData, for: manifest.canonicalSigningPayload) else {
      throw AppUpdateError.signatureVerificationFailed
    }
  }

  static func verifyDMGCodeSignature(at url: URL, expectedTeamID: String) throws {
    guard expectedTeamID.count == 10,
          expectedTeamID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
      throw AppUpdateError.signatureVerificationFailed
    }
    var staticCode: SecStaticCode?
    guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess,
          let staticCode else {
      throw AppUpdateError.signatureVerificationFailed
    }
    let reqString = "anchor apple generic and certificate leaf[subject.OU] = \"\(expectedTeamID)\""
    var requirement: SecRequirement?
    guard SecRequirementCreateWithString(reqString as CFString, [], &requirement) == errSecSuccess,
          let requirement else {
      throw AppUpdateError.signatureVerificationFailed
    }
    guard SecStaticCodeCheckValidity(staticCode, [], requirement) == errSecSuccess else {
      throw AppUpdateError.signatureVerificationFailed
    }
  }

  // This is a URL policy, not a DNS/IP firewall. Only configure a feed operator you trust.
  static func validatedHTTPSURL(_ value: String) throws -> URL {
    guard value.utf8.count <= 8192,
          value.utf8.allSatisfy({ (33...126).contains($0) && $0 != 92 }),
          let parts = URLComponents(string: value), parts.scheme?.lowercased() == "https",
          parts.user == nil, parts.password == nil, parts.fragment == nil,
          parts.port == nil || (1...65535).contains(parts.port!),
          let host = parts.host?.lowercased(), host.count <= 253,
          let path = parts.percentEncodedPath.removingPercentEncoding,
          !path.contains("\\"), !path.contains("%"),
          path.unicodeScalars.allSatisfy({ $0.value >= 32 && $0.value != 127 }),
          !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
          let url = parts.url else { throw AppUpdateError.invalidURL }
    let labels = host.split(separator: ".", omittingEmptySubsequences: false)
    let localSuffixes = ["localhost", "local", "invalid"]
    guard labels.allSatisfy({ label in
            (1...63).contains(label.count) && label.first != "-" && label.last != "-"
              && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
          }),
          let suffix = labels.last,
          suffix.utf8.allSatisfy({ (97...122).contains($0) }),
          !localSuffixes.contains(String(suffix)) else { throw AppUpdateError.invalidURL }
    return url
  }

  static func permitsRedirect(from original: URL, to next: URL, sameOrigin: Bool) -> Bool {
    guard (try? validatedHTTPSURL(next.absoluteString)) != nil else { return false }
    return !sameOrigin || (next.host?.lowercased() == original.host?.lowercased()
      && (next.port ?? 443) == (original.port ?? 443))
  }

  static func parseManifest(
    _ data: Data,
    pinnedPublicKeyBase64: String? = AppUpdate.pinnedPublicKeyBase64
  ) throws -> AppUpdateManifest {
    guard data.count <= maximumManifestBytes else { throw AppUpdateError.tooLarge }
    guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          Set(object.keys).isSubset(of: Set(AppUpdateManifest.CodingKeys.allCases.map(\.rawValue))),
          object["byteCount"] == nil || !(object["byteCount"] is NSNull),
          object["signature"] == nil || !(object["signature"] is NSNull),
          object["releaseNotes"] == nil || !(object["releaseNotes"] is NSNull),
          let manifest = try? JSONDecoder().decode(AppUpdateManifest.self, from: data) else {
      throw AppUpdateError.invalidManifest
    }
    try manifest.validate()
    if let publicKey = pinnedPublicKeyBase64, !publicKey.isEmpty {
      try verifyManifestSignature(manifest, publicKeyBase64: publicKey)
    }
    return manifest
  }

  static func newerManifest(
    _ manifest: AppUpdateManifest,
    currentVersion: String,
    systemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
  ) throws -> AppUpdateManifest? {
    try manifest.validate()
    guard try AppUpdateVersion(currentVersion) < AppUpdateVersion(manifest.version) else { return nil }
    try requireCompatibleSystem(manifest, systemVersion: systemVersion)
    return manifest
  }

  static func fetchNewer(
    from endpoint: URL,
    currentVersion: String,
    systemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
    configuration: URLSessionConfiguration = .ephemeral,
    pinnedPublicKeyBase64: String? = AppUpdate.pinnedPublicKeyBase64
  ) async throws -> AppUpdateManifest? {
    _ = try AppUpdateVersion(currentVersion)
    let url = try validatedHTTPSURL(endpoint.absoluteString)
    let data = try await UpdateTransfer(
      url: url, maximumBytes: maximumManifestBytes, sameOriginRedirects: true
    ).run(configuration: configuration, resourceTimeout: 30)
    try Task.checkCancellation()
    let manifest = try parseManifest(data, pinnedPublicKeyBase64: pinnedPublicKeyBase64)
    return try newerManifest(manifest, currentVersion: currentVersion, systemVersion: systemVersion)
  }

  static func downloadVerified(
    _ manifest: AppUpdateManifest,
    to destination: URL? = nil,
    allowOverwrite: Bool = false,
    expectedTeamID: String? = AppUpdate.currentBundleTeamID(),
    configuration: URLSessionConfiguration = .ephemeral,
    progress: @escaping @Sendable (AppUpdateProgress) -> Void = { _ in }
  ) async throws -> URL {
    try manifest.validate()
    try requireCompatibleSystem(manifest, systemVersion: ProcessInfo.processInfo.operatingSystemVersion)
    try Task.checkCancellation()
    let fileManager = FileManager.default
    let target: URL
    if let destination {
      target = try validatedDestination(destination, allowOverwrite: allowOverwrite)
    } else {
      let downloads = try fileManager.url(
        for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: true
      )
      target = try validatedDestination(downloads.appendingPathComponent(
        "Linea-Lite-\(manifest.version)-\(UUID().uuidString).dmg"
      ))
    }
    let staging = target.deletingLastPathComponent()
      .appendingPathComponent(".linea-update-\(UUID().uuidString)", isDirectory: true)
    try fileManager.createDirectory(
      at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
    )
    defer { try? fileManager.removeItem(at: staging) }
    var file = staging.appendingPathComponent("installer.dmg")
    guard fileManager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
      throw AppUpdateError.invalidDestination
    }
    let output = try FileHandle(forWritingTo: file)
    defer { try? output.close() }
    _ = try await UpdateTransfer(
      url: manifest.downloadURL, maximumBytes: manifest.byteCount ?? maximumDownloadBytes,
      expectedBytes: manifest.byteCount, output: output, progress: progress
    ).run(configuration: configuration, resourceTimeout: 15 * 60)
    try output.close()
    try verifyDownloadedFile(at: file, manifest: manifest, expectedTeamID: expectedTeamID)
    var values = URLResourceValues()
    values.quarantineProperties = [
      kLSQuarantineTypeKey as String: kLSQuarantineTypeWebDownload as String,
      kLSQuarantineDataURLKey as String: manifest.downloadURL,
    ]
    try file.setResourceValues(values)
    try Task.checkCancellation()
    if allowOverwrite && fileManager.fileExists(atPath: target.path) {
      guard let replaced = try fileManager.replaceItemAt(target, withItemAt: file) else {
        throw AppUpdateError.invalidDestination
      }
      return replaced
    }
    // Same-volume move publishes only the verified, quarantined file and never replaces a target unless confirmed.
    try fileManager.moveItem(at: file, to: target)
    return target
  }

  static func validatedDestination(_ url: URL, allowOverwrite: Bool = false) throws -> URL {
    guard url.isFileURL, url.host == nil || url.host == "",
          url.query == nil, url.fragment == nil,
          url.pathExtension.lowercased() == "dmg", !url.hasDirectoryPath,
          !url.path.contains("\\"), !url.path.contains("\0"),
          !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
      throw AppUpdateError.invalidDestination
    }
    let directory = url.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
    let target = directory.appendingPathComponent(url.lastPathComponent)
    guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true,
          (try? FileManager.default.destinationOfSymbolicLink(atPath: target.path)) == nil else {
      throw AppUpdateError.invalidDestination
    }
    if FileManager.default.fileExists(atPath: target.path) {
      guard allowOverwrite,
            (try? target.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
        throw AppUpdateError.invalidDestination
      }
    }
    return target
  }

  static func verifyDownloadedFile(
    at url: URL,
    manifest: AppUpdateManifest,
    expectedTeamID: String? = AppUpdate.currentBundleTeamID()
  ) throws {
    try manifest.validate()
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
    guard values.isRegularFile == true, values.isSymbolicLink != true,
          let size = values.fileSize, (512...Int(maximumDownloadBytes)).contains(size),
          manifest.byteCount == nil || manifest.byteCount == Int64(size) else {
      throw AppUpdateError.verificationFailed
    }
    let input = try FileHandle(forReadingFrom: url)
    defer { try? input.close() }
    var hash = SHA256()
    var count: Int64 = 0
    while let data = try input.read(upToCount: 1024 * 1024), !data.isEmpty {
      try Task.checkCancellation()
      count += Int64(data.count)
      guard count <= maximumDownloadBytes else { throw AppUpdateError.tooLarge }
      hash.update(data: data)
    }
    guard count == Int64(size),
          hash.finalize().map({ String(format: "%02x", $0) }).joined() == manifest.sha256 else {
      throw AppUpdateError.verificationFailed
    }
    // Packaged UDIF DMGs end with a 512-byte trailer whose signature is "koly".
    try input.seek(toOffset: UInt64(size - 512))
    guard try input.read(upToCount: 4) == Data("koly".utf8) else {
      throw AppUpdateError.verificationFailed
    }
    // When running from a Developer-ID-signed bundle, enforce matching Apple Team ID on the downloaded DMG.
    if let expectedTeamID, !expectedTeamID.isEmpty {
      try verifyDMGCodeSignature(at: url, expectedTeamID: expectedTeamID)
    }
  }

  private static func requireCompatibleSystem(
    _ manifest: AppUpdateManifest, systemVersion: OperatingSystemVersion
  ) throws {
    let system = "\(systemVersion.majorVersion).\(systemVersion.minorVersion).\(systemVersion.patchVersion)"
    guard try AppUpdateVersion(system) >= AppUpdateVersion(manifest.minimumSystemVersion) else {
      throw AppUpdateError.incompatibleSystem(manifest.minimumSystemVersion)
    }
  }
}

// One transfer per instance. All mutable state is locked; progress runs outside the lock.
private final class UpdateTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
  private let url: URL
  private let maximumBytes: Int64
  private let expectedBytes: Int64?
  private let sameOriginRedirects: Bool
  private let output: FileHandle?
  private let progress: @Sendable (AppUpdateProgress) -> Void
  private let lock = NSLock()
  private var task: URLSessionDataTask?
  private var continuation: CheckedContinuation<Data, Error>?
  private var cancelled = false
  private var failure: Error?
  private var data = Data()
  private var received: Int64 = 0
  private var declaredBytes: Int64?
  private var reported: Int64 = 0
  private var redirects = 0

  init(
    url: URL, maximumBytes: Int64, expectedBytes: Int64? = nil,
    sameOriginRedirects: Bool = false, output: FileHandle? = nil,
    progress: @escaping @Sendable (AppUpdateProgress) -> Void = { _ in }
  ) {
    self.url = url
    self.maximumBytes = maximumBytes
    self.expectedBytes = expectedBytes
    self.sameOriginRedirects = sameOriginRedirects
    self.output = output
    self.progress = progress
  }

  func run(configuration: URLSessionConfiguration, resourceTimeout: TimeInterval) async throws -> Data {
    let config = configuration.copy() as! URLSessionConfiguration
    config.timeoutIntervalForRequest = 30
    config.timeoutIntervalForResource = resourceTimeout
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.urlCredentialStorage = nil
    config.urlCache = nil
    config.httpAdditionalHeaders = nil
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    defer { session.invalidateAndCancel() }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        lock.withLock {
          guard !cancelled else {
            continuation.resume(throwing: CancellationError())
            return
          }
          self.continuation = continuation
          let task = session.dataTask(with: request(for: url))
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

  private func request(for url: URL) -> URLRequest {
    var request = URLRequest(url: url)
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    return request
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    let next: URLRequest? = lock.withLock {
      redirects += 1
      guard redirects <= 5, let nextURL = newRequest.url,
            AppUpdate.permitsRedirect(from: url, to: nextURL, sameOrigin: sameOriginRedirects) else {
        failure = AppUpdateError.invalidResponse
        return nil
      }
      return request(for: nextURL)
    }
    completionHandler(next)
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
  ) {
    let disposition: URLSession.ResponseDisposition = lock.withLock {
      guard let http = response as? HTTPURLResponse, http.statusCode == 200,
            let finalURL = http.url,
            AppUpdate.permitsRedirect(from: url, to: finalURL, sameOrigin: sameOriginRedirects),
            http.value(forHTTPHeaderField: "Content-Encoding")?.lowercased() ?? "identity" == "identity" else {
        failure = AppUpdateError.invalidResponse
        return .cancel
      }
      declaredBytes = response.expectedContentLength >= 0 ? response.expectedContentLength : nil
      if let declaredBytes, declaredBytes > maximumBytes {
        failure = AppUpdateError.tooLarge
        return .cancel
      }
      if let expectedBytes, let declaredBytes, expectedBytes != declaredBytes {
        failure = AppUpdateError.verificationFailed
        return .cancel
      }
      return .allow
    }
    completionHandler(disposition)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive chunk: Data) {
    let update: AppUpdateProgress? = lock.withLock {
      guard failure == nil, !cancelled else { return nil }
      guard Int64(chunk.count) <= maximumBytes - received else {
        failure = AppUpdateError.tooLarge
        dataTask.cancel()
        return nil
      }
      do {
        if let output { try output.write(contentsOf: chunk) } else { data.append(chunk) }
      } catch {
        failure = error
        dataTask.cancel()
        return nil
      }
      received += Int64(chunk.count)
      let total = expectedBytes ?? declaredBytes
      guard received - reported >= 256 * 1024 || received == total else { return nil }
      reported = received
      return AppUpdateProgress(receivedBytes: received, totalBytes: total)
    }
    if let update { progress(update) }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    let result: (CheckedContinuation<Data, Error>?, Result<Data, Error>, AppUpdateProgress) = lock.withLock {
      let continuation = self.continuation
      self.continuation = nil
      self.task = nil
      let error = cancelled ? CancellationError() : (failure ?? error)
      let countsMatch = (expectedBytes == nil || expectedBytes == received)
        && (declaredBytes == nil || declaredBytes == received)
      let result: Result<Data, Error> = error.map { .failure($0) }
        ?? (countsMatch ? .success(data) : .failure(AppUpdateError.verificationFailed))
      return (continuation, result, AppUpdateProgress(receivedBytes: received, totalBytes: expectedBytes ?? declaredBytes))
    }
    if case .success = result.1 { progress(result.2) }
    result.0?.resume(with: result.1)
  }
}
