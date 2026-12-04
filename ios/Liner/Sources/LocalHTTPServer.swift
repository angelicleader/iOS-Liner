import Darwin
import Foundation

/// Embedded localhost HTTP/1.1 server bound strictly to 127.0.0.1.
/// Serves:
///   1. The bundled Liner web application (`Bundle.main/www/`) in a Secure Context (`http://127.0.0.1:<port>`)
///   2. Local & offline-saved audio/covers (`/__liner_local/...`) with HTTP 206 Byte-Range seeking
///   3. Transparent CORS + Edge + Cookie + Range proxy (`/__liner_proxy`) mirroring `electron/cors.ts` & `electron/edge-headers.ts`
final class LocalHTTPServer {
  private let wwwRoot: URL
  private let listenQueue = DispatchQueue(label: "com.hkamori.liner.http.accept", qos: .userInitiated)
  private let workerQueue = DispatchQueue(label: "com.hkamori.liner.http.worker", qos: .userInitiated, attributes: .concurrent)
  private let stateLock = NSLock()

  private var serverSocket: Int32 = -1
  private var isRunning = false
  private var edgeKey: String?
  private var clearanceCookie: String?

  private(set) var port: UInt16 = 0

  static let linerDesktopUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Liner/2.2.0 Chrome/142.0.0.0 Electron/44.9.3 Safari/537.36"

  private static let edgeHosts: Set<String> = ["api.tryliner.fun", "staging.tryliner.fun"]
  private static let skippedRequestHeaders: Set<String> = [
    "host",
    "connection",
    "keep-alive",
    "proxy-authenticate",
    "proxy-authorization",
    "te",
    "trailers",
    "transfer-encoding",
    "upgrade",
    "origin",
    "referer",
    "x-liner-target-url",
    "accept-encoding",
    "content-length",
    "sec-fetch-site",
    "sec-fetch-mode",
    "sec-fetch-dest",
    "sec-fetch-user",
    "sec-ch-ua",
    "sec-ch-ua-mobile",
    "sec-ch-ua-platform",
    "user-agent",
  ]
  private static let skippedResponseHeaders: Set<String> = [
    "connection",
    "keep-alive",
    "transfer-encoding",
    "content-encoding",
    "content-length",
    "access-control-allow-origin",
    "access-control-allow-headers",
    "access-control-allow-methods",
    "access-control-allow-credentials",
    "access-control-expose-headers",
    "access-control-max-age",
  ]

  private lazy var proxySession: URLSession = {
    let config = URLSessionConfiguration.default
    config.httpCookieAcceptPolicy = .always
    config.httpShouldSetCookies = true
    config.httpCookieStorage = HTTPCookieStorage.shared
    config.requestCachePolicy = .reloadIgnoringLocalCacheData
    config.timeoutIntervalForRequest = 30
    config.timeoutIntervalForResource = 300
    config.httpMaximumConnectionsPerHost = 8
    return URLSession(configuration: config)
  }()

  init(wwwRoot: URL) {
    self.wwwRoot = wwwRoot
  }

  func setEdgeKey(_ key: String?) {
    stateLock.lock()
    defer { stateLock.unlock() }
    if let key = key, !key.isEmpty {
      edgeKey = key
    } else {
      edgeKey = nil
    }
  }

  func setClearanceCookie(_ value: String?) {
    stateLock.lock()
    defer { stateLock.unlock() }
    if let value = value, !value.isEmpty {
      clearanceCookie = value
    } else {
      clearanceCookie = nil
    }
  }

  private func currentEdgeKey() -> String? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return edgeKey
  }

  private func currentClearanceCookie() -> String? {
    stateLock.lock()
    defer { stateLock.unlock() }
    return clearanceCookie
  }

  func start(preferredPort: UInt16 = 47821) throws {
    signal(SIGPIPE, SIG_IGN)
    if let sock = bindSocket(port: preferredPort) {
      serverSocket = sock
    } else if let sock = bindSocket(port: 0) {
      serverSocket = sock
    } else {
      throw NSError(domain: "LocalHTTPServer", code: Int(errno), userInfo: [
        NSLocalizedDescriptionKey: "Failed to bind localhost HTTP server",
      ])
    }

    var boundAddr = sockaddr_in()
    var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &boundAddr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
        _ = getsockname(serverSocket, sockPtr, &addrLen)
      }
    }
    self.port = UInt16(bigEndian: boundAddr.sin_port)
    self.isRunning = true

    listenQueue.async { [weak self] in
      self?.acceptLoop()
    }
  }

  func stop() {
    stateLock.lock()
    isRunning = false
    let sock = serverSocket
    serverSocket = -1
    stateLock.unlock()
    if sock >= 0 {
      close(sock)
    }
  }

  /// Re-binds the same loopback port if the iOS kernel reclaimed the listening socket
  /// after an extended paused suspension.
  func ensureRunning() {
    stateLock.lock()
    let activeSock = serverSocket
    let running = isRunning
    let targetPort = port
    stateLock.unlock()

    if running && activeSock >= 0 {
      var addr = sockaddr_in()
      var len = socklen_t(MemoryLayout<sockaddr_in>.size)
      let ok = withUnsafeMutablePointer(to: &addr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
          getsockname(activeSock, sockPtr, &len) == 0
        }
      }
      if ok { return }
    }

    guard targetPort > 0 else { return }
    stop()
    if let sock = bindSocket(port: targetPort) {
      stateLock.lock()
      serverSocket = sock
      isRunning = true
      stateLock.unlock()
      listenQueue.async { [weak self] in
        self?.acceptLoop()
      }
    }
  }

  private func bindSocket(port: UInt16) -> Int32? {
    let sock = socket(AF_INET, SOCK_STREAM, 0)
    guard sock >= 0 else { return nil }

    var reuse: Int32 = 1
    setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))

    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

    let bindResult = withUnsafePointer(to: &addr) { ptr in
      ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
        bind(sock, sockPtr, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bindResult == 0, listen(sock, 128) == 0 else {
      close(sock)
      return nil
    }
    return sock
  }

  private func acceptLoop() {
    while isRunning && serverSocket >= 0 {
      var clientAddr = sockaddr_in()
      var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
      let clientSock = withUnsafeMutablePointer(to: &clientAddr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
          accept(serverSocket, sockPtr, &clientLen)
        }
      }
      if clientSock < 0 {
        let err = errno
        if err == EINTR || err == ECONNABORTED || err == EAGAIN || err == EWOULDBLOCK {
          continue
        }
        stateLock.lock()
        isRunning = false
        if serverSocket >= 0 {
          close(serverSocket)
          serverSocket = -1
        }
        stateLock.unlock()
        break
      }

      var noSigPipe: Int32 = 1
      setsockopt(clientSock, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout<Int32>.size))

      workerQueue.async { [weak self] in
        self?.handleClient(clientSock)
      }
    }
  }

  private struct ParsedRequest {
    let method: String
    let rawTarget: String
    let path: String
    let query: String
    let headers: [String: String]
    let body: Data
  }

  private func handleClient(_ sock: Int32) {
    defer {
      shutdown(sock, SHUT_WR)
      close(sock)
    }
    guard let req = readRequest(sock) else { return }

    if req.method == "OPTIONS" {
      sendCorsPreflight(sock, origin: req.headers["origin"])
      return
    }

    if req.path == "/__liner_proxy" {
      handleProxy(sock, req: req)
      return
    }

    if req.path.hasPrefix("/__liner_local/") {
      let subPath = String(req.path.dropFirst("/__liner_local/".count))
      if let resolved = MediaLibraryManager.shared.resolveLocalMediaURL(path: subPath) {
        serveFile(sock, url: resolved.url, mimeType: resolved.mimeType, rangeHeader: req.headers["range"], headOnly: req.method == "HEAD")
      } else {
        sendSimple(sock, status: 404, reason: "Not Found", body: Data("Not Found".utf8))
      }
      return
    }

    serveStaticAsset(sock, req: req)
  }

  private func readRequest(_ sock: Int32) -> ParsedRequest? {
    var buffer = Data()
    var chunk = [UInt8](repeating: 0, count: 16384)
    let headerDelimiter = Data([13, 10, 13, 10]) // \r\n\r\n
    var headerEndRange: Range<Data.Index>? = nil

    while headerEndRange == nil {
      let n = recv(sock, &chunk, chunk.count, 0)
      if n <= 0 { return nil }
      buffer.append(contentsOf: chunk[0..<n])
      headerEndRange = buffer.range(of: headerDelimiter)
      if buffer.count > 256 * 1024 && headerEndRange == nil {
        return nil
      }
    }

    guard let delimiterRange = headerEndRange else { return nil }
    let headerData = buffer.subdata(in: 0..<delimiterRange.lowerBound)
    guard let headerText = String(data: headerData, encoding: .utf8) else { return nil }
    let lines = headerText.components(separatedBy: "\r\n")
    guard let requestLine = lines.first else { return nil }
    let reqParts = requestLine.split(separator: " ", maxSplits: 2)
    guard reqParts.count >= 2 else { return nil }

    let method = String(reqParts[0]).uppercased()
    let rawTarget = String(reqParts[1])
    let targetSplit = rawTarget.split(separator: "?", maxSplits: 1)
    let path = String(targetSplit[0])
    let query = targetSplit.count > 1 ? String(targetSplit[1]) : ""

    var headers: [String: String] = [:]
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":") else { continue }
      let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      if !name.isEmpty { headers[name] = value }
    }

    var body = buffer.subdata(in: delimiterRange.upperBound..<buffer.count)
    if let clStr = headers["content-length"], let expectedLen = Int(clStr), expectedLen > 0 {
      let maxAllowed = 64 * 1024 * 1024
      guard expectedLen <= maxAllowed else { return nil }
      while body.count < expectedLen {
        let remaining = expectedLen - body.count
        let n = recv(sock, &chunk, min(chunk.count, remaining), 0)
        if n <= 0 { break }
        body.append(contentsOf: chunk[0..<n])
      }
      if body.count > expectedLen {
        body = body.subdata(in: 0..<expectedLen)
      }
    }

    return ParsedRequest(
      method: method,
      rawTarget: rawTarget,
      path: path,
      query: query,
      headers: headers,
      body: body
    )
  }

  // MARK: - CORS + Edge + Range Proxy

  private func handleProxy(_ sock: Int32, req: ParsedRequest) {
    let targetString = req.headers["x-liner-target-url"] ?? queryParam(named: "url", from: req.query)
    guard let targetString = targetString,
          let targetUrl = URL(string: targetString),
          let scheme = targetUrl.scheme?.lowercased(),
          scheme == "https" || scheme == "http" else {
      sendSimple(sock, status: 400, reason: "Bad Request", body: Data("Invalid target URL".utf8))
      return
    }

    var urlReq = URLRequest(url: targetUrl)
    urlReq.httpMethod = req.method
    urlReq.httpShouldHandleCookies = true

    var customUserAgent: String? = nil
    for (key, value) in req.headers {
      if key == "x-liner-user-agent" {
        customUserAgent = value
        continue
      }
      if Self.skippedRequestHeaders.contains(key) { continue }
      urlReq.setValue(value, forHTTPHeaderField: key)
    }

    let host = targetUrl.host?.lowercased() ?? ""
    let isLinerZone = host == "tryliner.fun" || host.hasSuffix(".tryliner.fun")
    urlReq.setValue(customUserAgent ?? Self.linerDesktopUserAgent, forHTTPHeaderField: "User-Agent")

    if isLinerZone {
      if Self.edgeHosts.contains(host),
         let edge = currentEdgeKey(),
         urlReq.value(forHTTPHeaderField: "x-liner-edge") == nil {
        urlReq.setValue(edge, forHTTPHeaderField: "x-liner-edge")
      }
      if let clearance = currentClearanceCookie() {
        let pair = "cf_clearance=\(clearance)"
        let existing = urlReq.value(forHTTPHeaderField: "Cookie") ?? ""
        let parts = existing.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("cf_clearance=") }
        urlReq.setValue(([pair] + parts).joined(separator: "; "), forHTTPHeaderField: "Cookie")
      }
    }

    if !req.body.isEmpty && req.method != "GET" && req.method != "HEAD" {
      urlReq.httpBody = req.body
    }

    let semaphore = DispatchSemaphore(value: 0)
    var responseData: Data?
    var httpResponse: HTTPURLResponse?
    var requestError: Error?

    let task = proxySession.dataTask(with: urlReq) { data, response, error in
      responseData = data
      httpResponse = response as? HTTPURLResponse
      requestError = error
      semaphore.signal()
    }
    task.resume()
    _ = semaphore.wait(timeout: .now() + 300)

    if let error = requestError {
      let msg = Data("Proxy fetch failed: \(error.localizedDescription)".utf8)
      sendSimple(sock, status: 502, reason: "Bad Gateway", body: msg, origin: req.headers["origin"])
      return
    }

    guard let http = httpResponse else {
      sendSimple(sock, status: 502, reason: "Bad Gateway", body: Data("Empty upstream response".utf8), origin: req.headers["origin"])
      return
    }

    let body = req.method == "HEAD" ? Data() : (responseData ?? Data())
    let origin = req.headers["origin"] ?? "http://127.0.0.1:\(port)"
    var outHeaders: [(String, String)] = []

    for (rawKey, rawVal) in http.allHeaderFields {
      let key = String(describing: rawKey)
      let lower = key.lowercased()
      if Self.skippedResponseHeaders.contains(lower) { continue }
      outHeaders.append((key, String(describing: rawVal)))
    }

    outHeaders.append(("Access-Control-Allow-Origin", origin))
    outHeaders.append(("Access-Control-Allow-Credentials", "true"))
    outHeaders.append(("Access-Control-Allow-Headers", "*, authorization, content-type, range, x-liner-signature, x-liner-timestamp, x-liner-nonce, x-liner-edge, x-api-version, x-liner-platform, x-liner-version, x-liner-os"))
    outHeaders.append(("Access-Control-Allow-Methods", "GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS"))
    outHeaders.append(("Access-Control-Expose-Headers", "*, cf-mitigated, x-edge-emulator, retry-after, date, x-request-id, x-instance, x-liner-instance, content-range, accept-ranges, content-length"))
    outHeaders.append(("Content-Length", "\(body.count)"))
    outHeaders.append(("Connection", "close"))

    let reason = HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
    sendRawResponse(sock, status: http.statusCode, reason: reason, headers: outHeaders, body: body)
  }

  // MARK: - Static Web App & Byte-Range Local Media

  private func serveStaticAsset(_ sock: Int32, req: ParsedRequest) {
    var relPath = req.path.removingPercentEncoding ?? req.path
    if relPath == "/" || relPath.isEmpty {
      relPath = "/index.html"
    }
    let cleanRel = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard !cleanRel.contains("..") else {
      sendSimple(sock, status: 403, reason: "Forbidden", body: Data("Forbidden".utf8))
      return
    }

    var fileUrl = wwwRoot.appendingPathComponent(cleanRel)
    var isDir: ObjCBool = false
    if !FileManager.default.fileExists(atPath: fileUrl.path, isDirectory: &isDir) || isDir.boolValue {
      // SPA fallback to index.html for unknown routes
      fileUrl = wwwRoot.appendingPathComponent("index.html")
      guard FileManager.default.fileExists(atPath: fileUrl.path) else {
        sendSimple(sock, status: 404, reason: "Not Found", body: Data("Liner web bundle missing (www/index.html)".utf8))
        return
      }
    }

    let mime = Self.mimeType(forExtension: fileUrl.pathExtension.lowercased())
    serveFile(sock, url: fileUrl, mimeType: mime, rangeHeader: req.headers["range"], headOnly: req.method == "HEAD")
  }

  private func serveFile(_ sock: Int32, url: URL, mimeType: String, rangeHeader: String?, headOnly: Bool) {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
          let fileSizeNum = attrs[.size] as? NSNumber else {
      sendSimple(sock, status: 404, reason: "Not Found", body: Data("Not Found".utf8))
      return
    }

    let totalSize = fileSizeNum.int64Value
    var start: Int64 = 0
    var end: Int64 = max(0, totalSize - 1)
    var isPartial = false

    if let range = rangeHeader, range.lowercased().hasPrefix("bytes="), totalSize > 0 {
      let spec = String(range.dropFirst("bytes=".count)).split(separator: ",").first.map(String.init) ?? ""
      let bounds = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
      if bounds.count == 2 {
        if let s = Int64(bounds[0]) {
          start = min(max(0, s), totalSize - 1)
          if let e = Int64(bounds[1]) {
            end = min(max(start, e), totalSize - 1)
          } else {
            end = totalSize - 1
          }
          isPartial = true
        } else if let suffix = Int64(bounds[1]), suffix > 0 {
          start = max(0, totalSize - suffix)
          end = totalSize - 1
          isPartial = true
        }
      }
    }

    let contentLength = totalSize == 0 ? 0 : (end - start + 1)
    var headers: [(String, String)] = [
      ("Content-Type", mimeType),
      ("Accept-Ranges", "bytes"),
      ("Content-Length", "\(contentLength)"),
      ("Access-Control-Allow-Origin", "*"),
      ("Cross-Origin-Resource-Policy", "cross-origin"),
      ("Connection", "close"),
    ]
    if isPartial {
      headers.append(("Content-Range", "bytes \(start)-\(end)/\(totalSize)"))
    }

    let status = isPartial ? 206 : 200
    let reason = isPartial ? "Partial Content" : "OK"
    var headStr = "HTTP/1.1 \(status) \(reason)\r\n"
    for (k, v) in headers { headStr += "\(k): \(v)\r\n" }
    headStr += "\r\n"
    guard sendAll(sock, data: Data(headStr.utf8)) else { return }

    if headOnly || contentLength == 0 { return }

    guard let handle = try? FileHandle(forReadingFrom: url) else { return }
    defer { try? handle.close() }
    try? handle.seek(toOffset: UInt64(start))

    var remaining = contentLength
    while remaining > 0 {
      let toRead = Int(min(remaining, 65536))
      guard let data = try? handle.read(upToCount: toRead), !data.isEmpty else { break }
      if !sendAll(sock, data: data) { break }
      remaining -= Int64(data.count)
    }
  }

  // MARK: - Helpers

  private func sendCorsPreflight(_ sock: Int32, origin: String?) {
    let allowOrigin = origin ?? "*"
    let headers: [(String, String)] = [
      ("Access-Control-Allow-Origin", allowOrigin),
      ("Access-Control-Allow-Credentials", "true"),
      ("Access-Control-Allow-Headers", "*, authorization, content-type, range, x-liner-signature, x-liner-timestamp, x-liner-nonce, x-liner-edge, x-api-version, x-liner-platform, x-liner-version, x-liner-os, x-liner-target-url"),
      ("Access-Control-Allow-Methods", "GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS"),
      ("Access-Control-Max-Age", "600"),
      ("Content-Length", "0"),
      ("Connection", "close"),
    ]
    sendRawResponse(sock, status: 200, reason: "OK", headers: headers, body: Data())
  }

  private func sendSimple(_ sock: Int32, status: Int, reason: String, body: Data, origin: String? = nil) {
    var headers: [(String, String)] = [
      ("Content-Type", "text/plain; charset=utf-8"),
      ("Content-Length", "\(body.count)"),
      ("Access-Control-Allow-Origin", origin ?? "*"),
      ("Connection", "close"),
    ]
    if origin != nil {
      headers.append(("Access-Control-Allow-Credentials", "true"))
    }
    sendRawResponse(sock, status: status, reason: reason, headers: headers, body: body)
  }

  private func sendRawResponse(_ sock: Int32, status: Int, reason: String, headers: [(String, String)], body: Data) {
    var head = "HTTP/1.1 \(status) \(reason)\r\n"
    for (k, v) in headers { head += "\(k): \(v)\r\n" }
    head += "\r\n"
    guard sendAll(sock, data: Data(head.utf8)) else { return }
    if !body.isEmpty {
      _ = sendAll(sock, data: body)
    }
  }

  private func sendAll(_ sock: Int32, data: Data) -> Bool {
    data.withUnsafeBytes { rawBuf in
      guard let base = rawBuf.baseAddress else { return true }
      var sent = 0
      while sent < data.count {
        let n = send(sock, base.advanced(by: sent), data.count - sent, 0)
        if n < 0 {
          if errno == EINTR || errno == EAGAIN { continue }
          return false
        }
        if n == 0 { return false }
        sent += n
      }
      return true
    }
  }

  private func queryParam(named key: String, from query: String) -> String? {
    for pair in query.split(separator: "&") {
      let kv = pair.split(separator: "=", maxSplits: 1)
      if kv.count == 2, kv[0] == key {
        return String(kv[1]).removingPercentEncoding
      }
    }
    return nil
  }

  private static func mimeType(forExtension ext: String) -> String {
    switch ext {
    case "html", "htm": return "text/html; charset=utf-8"
    case "js", "mjs", "cjs": return "application/javascript; charset=utf-8"
    case "css": return "text/css; charset=utf-8"
    case "json": return "application/json; charset=utf-8"
    case "wasm": return "application/wasm"
    case "svg": return "image/svg+xml"
    case "png": return "image/png"
    case "jpg", "jpeg": return "image/jpeg"
    case "webp": return "image/webp"
    case "gif": return "image/gif"
    case "ico": return "image/x-icon"
    case "woff": return "font/woff"
    case "woff2": return "font/woff2"
    case "ttf": return "font/ttf"
    case "otf": return "font/otf"
    case "mp3": return "audio/mpeg"
    case "m4a", "aac", "mp4": return "audio/mp4"
    case "wav": return "audio/wav"
    case "ogg": return "audio/ogg"
    case "flac": return "audio/flac"
    default: return "application/octet-stream"
    }
  }
}
