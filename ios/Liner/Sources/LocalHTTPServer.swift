import Darwin
import Foundation

/// Embedded localhost HTTP/1.1 server bound strictly to 127.0.0.1.
/// Serves:
///   1. The bundled Liner web application (`Bundle.main/www/`) in a Secure Context (`http://127.0.0.1:<port>`)
///   2. Local & offline-saved audio/covers (`/__liner_local/...`) with HTTP 206 Byte-Range seeking
///   3. Non-blocking streaming CORS + Edge + Cookie + Range proxy (`/__liner_proxy`)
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
  fileprivate static let skippedResponseHeaders: Set<String> = [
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

  /// Streams upstream URLSession chunks straight to client sockets with zero blocked GCD threads.
  private final class StreamingProxyDelegate: NSObject, URLSessionDataDelegate {
    private let lock = NSLock()
    private var contexts: [Int: StreamContext] = [:]

    final class StreamContext {
      let sock: Int32
      let origin: String
      let headOnly: Bool
      let writeQueue: DispatchQueue
      var headersSent = false
      var useChunked = false
      var closed = false

      init(sock: Int32, origin: String, headOnly: Bool, targetQueue: DispatchQueue) {
        self.sock = sock
        self.origin = origin
        self.headOnly = headOnly
        self.writeQueue = DispatchQueue(label: "com.hkamori.liner.http.stream.\(sock)", target: targetQueue)
      }
    }

    private let targetQueue: DispatchQueue

    init(targetQueue: DispatchQueue) {
      self.targetQueue = targetQueue
    }

    func register(task: URLSessionDataTask, sock: Int32, origin: String, headOnly: Bool) {
      lock.lock()
      contexts[task.taskIdentifier] = StreamContext(sock: sock, origin: origin, headOnly: headOnly, targetQueue: targetQueue)
      lock.unlock()
    }

    private func context(for task: URLSessionTask) -> StreamContext? {
      lock.lock()
      defer { lock.unlock() }
      return contexts[task.taskIdentifier]
    }

    private func removeContext(for task: URLSessionTask) -> StreamContext? {
      lock.lock()
      defer { lock.unlock() }
      return contexts.removeValue(forKey: task.taskIdentifier)
    }

    private func closeSocket(_ ctx: StreamContext) {
      guard !ctx.closed else { return }
      ctx.closed = true
      shutdown(ctx.sock, SHUT_WR)
      close(ctx.sock)
    }

    func urlSession(
      _ session: URLSession,
      dataTask: URLSessionDataTask,
      didReceive response: URLResponse,
      completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
      guard let ctx = context(for: dataTask) else {
        completionHandler(.cancel)
        return
      }
      guard let http = response as? HTTPURLResponse else {
        _ = removeContext(for: dataTask)
        ctx.writeQueue.async {
          LocalHTTPServer.sendSimple(
            ctx.sock,
            status: 502,
            reason: "Bad Gateway",
            body: Data("Invalid upstream response".utf8),
            origin: ctx.origin
          )
          self.closeSocket(ctx)
        }
        completionHandler(.cancel)
        return
      }

      var outHeaders: [(String, String)] = []
      var hasContentEncoding = false
      for (rawKey, rawVal) in http.allHeaderFields {
        let key = String(describing: rawKey)
        let lower = key.lowercased()
        if lower == "content-encoding" {
          hasContentEncoding = true
        }
        if LocalHTTPServer.skippedResponseHeaders.contains(lower) { continue }
        outHeaders.append((key, String(describing: rawVal)))
      }

      let noBodyStatus = http.statusCode == 204 || http.statusCode == 304 || (http.statusCode >= 100 && http.statusCode < 200)
      let skipBody = ctx.headOnly || noBodyStatus
      let expectedLen = http.expectedContentLength
      // Only trust expectedContentLength for byte-range 206 media responses without Content-Encoding;
      // on iOS, URLSession transparently decompresses gzip/br while sometimes still reporting compressed length.
      let canUseKnownLength = http.statusCode == 206 && !hasContentEncoding && expectedLen >= 0
      var useChunked = false
      if skipBody {
        if !noBodyStatus {
          outHeaders.append(("Content-Length", expectedLen >= 0 ? "\(expectedLen)" : "0"))
        }
      } else if canUseKnownLength {
        outHeaders.append(("Content-Length", "\(expectedLen)"))
      } else {
        useChunked = true
        outHeaders.append(("Transfer-Encoding", "chunked"))
      }

      outHeaders.append(("Access-Control-Allow-Origin", ctx.origin))
      outHeaders.append(("Access-Control-Allow-Credentials", "true"))
      outHeaders.append(("Access-Control-Expose-Headers", "*, date, x-instance, cf-mitigated, retry-after, x-request-id, content-range, accept-ranges"))
      outHeaders.append(("Connection", "close"))

      var head = "HTTP/1.1 \(http.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode))\r\n"
      for (k, v) in outHeaders {
        head += "\(k): \(v)\r\n"
      }
      head += "\r\n"
      let headData = Data(head.utf8)

      if skipBody {
        _ = removeContext(for: dataTask)
        ctx.writeQueue.async {
          ctx.headersSent = true
          ctx.useChunked = false
          _ = LocalHTTPServer.writeAll(ctx.sock, data: headData)
          self.closeSocket(ctx)
        }
        completionHandler(.cancel)
        return
      }

      ctx.writeQueue.async {
        guard !ctx.closed else { return }
        ctx.headersSent = true
        ctx.useChunked = useChunked
        if !LocalHTTPServer.writeAll(ctx.sock, data: headData) {
          dataTask.cancel()
          self.closeSocket(ctx)
          _ = self.removeContext(for: dataTask)
        }
      }

      completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
      guard !data.isEmpty, let ctx = context(for: dataTask) else { return }
      ctx.writeQueue.async {
        guard !ctx.closed else { return }
        let ok: Bool
        if ctx.useChunked {
          let prefix = Data("\(String(data.count, radix: 16))\r\n".utf8)
          let suffix = Data("\r\n".utf8)
          ok = LocalHTTPServer.writeAll(ctx.sock, data: prefix)
            && LocalHTTPServer.writeAll(ctx.sock, data: data)
            && LocalHTTPServer.writeAll(ctx.sock, data: suffix)
        } else {
          ok = LocalHTTPServer.writeAll(ctx.sock, data: data)
        }
        if !ok {
          // Client closed socket (e.g. skipped track or seeked) — cancel upstream download immediately
          dataTask.cancel()
          self.closeSocket(ctx)
          _ = self.removeContext(for: dataTask)
        }
      }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
      guard let ctx = removeContext(for: task) else { return }
      ctx.writeQueue.async {
        defer { self.closeSocket(ctx) }
        guard !ctx.closed else { return }

        if !ctx.headersSent {
          if let err = error as NSError?, err.code == NSURLErrorCancelled {
            return
          }
          let msg = Data("Proxy fetch failed: \(error?.localizedDescription ?? "Unknown error")".utf8)
          LocalHTTPServer.sendSimple(ctx.sock, status: 502, reason: "Bad Gateway", body: msg, origin: ctx.origin)
          return
        }

        if ctx.useChunked && error == nil {
          _ = LocalHTTPServer.writeAll(ctx.sock, data: Data("0\r\n\r\n".utf8))
        }
      }
    }
  }

  private let proxyDelegate: StreamingProxyDelegate
  private let proxyDelegateQueue: OperationQueue
  private let proxySession: URLSession

  init(wwwRoot: URL) {
    self.wwwRoot = wwwRoot
    let delegate = StreamingProxyDelegate(targetQueue: workerQueue)
    let delegateQueue = OperationQueue()
    delegateQueue.name = "com.hkamori.liner.http.proxyDelegate"
    // Strictly serial delivery guarantees FIFO chunk ordering; writes run asynchronously per-socket
    delegateQueue.maxConcurrentOperationCount = 1
    delegateQueue.qualityOfService = .userInitiated

    let config = URLSessionConfiguration.default
    config.httpCookieAcceptPolicy = .always
    config.httpShouldSetCookies = true
    config.httpCookieStorage = HTTPCookieStorage.shared
    config.urlCache = URLCache(memoryCapacity: 24 * 1024 * 1024, diskCapacity: 64 * 1024 * 1024, diskPath: "LinerProxyCache")
    config.requestCachePolicy = .useProtocolCachePolicy
    config.timeoutIntervalForRequest = 15
    config.timeoutIntervalForResource = 300
    config.httpMaximumConnectionsPerHost = 24

    self.proxyDelegate = delegate
    self.proxyDelegateQueue = delegateQueue
    self.proxySession = URLSession(configuration: config, delegate: delegate, delegateQueue: delegateQueue)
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
    while true {
      stateLock.lock()
      let running = isRunning
      let srvSock = serverSocket
      stateLock.unlock()
      if !running || srvSock < 0 { break }

      var clientAddr = sockaddr_in()
      var clientLen = socklen_t(MemoryLayout<sockaddr_in>.size)
      let clientSock = withUnsafeMutablePointer(to: &clientAddr) { ptr in
        ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockPtr in
          accept(srvSock, sockPtr, &clientLen)
        }
      }
      if clientSock < 0 {
        let err = errno
        if err == EINTR || err == ECONNABORTED || err == EAGAIN || err == EWOULDBLOCK {
          continue
        }
        stateLock.lock()
        isRunning = false
        if serverSocket == srvSock && serverSocket >= 0 {
          close(serverSocket)
          serverSocket = -1
        }
        stateLock.unlock()
        break
      }

      var one: Int32 = 1
      setsockopt(clientSock, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
      setsockopt(clientSock, IPPROTO_TCP, TCP_NODELAY, &one, socklen_t(MemoryLayout<Int32>.size))

      // Prevent speculative/idle WebKit connections from ever stalling worker threads
      var rcvTimeout = timeval(tv_sec: 5, tv_usec: 0)
      setsockopt(clientSock, SOL_SOCKET, SO_RCVTIMEO, &rcvTimeout, socklen_t(MemoryLayout<timeval>.size))
      var sndTimeout = timeval(tv_sec: 15, tv_usec: 0)
      setsockopt(clientSock, SOL_SOCKET, SO_SNDTIMEO, &sndTimeout, socklen_t(MemoryLayout<timeval>.size))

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
    guard let req = readRequest(sock) else {
      shutdown(sock, SHUT_WR)
      close(sock)
      return
    }

    if req.method == "OPTIONS" {
      sendCorsPreflight(sock, origin: req.headers["origin"])
      shutdown(sock, SHUT_WR)
      close(sock)
      return
    }

    if req.path == "/__liner_proxy" {
      // Async streaming proxy takes ownership of `sock` and closes it upon completion
      handleProxyAsync(sock, req: req)
      return
    }

    defer {
      shutdown(sock, SHUT_WR)
      close(sock)
    }

    if req.path == "/__liner_temp_audio" && req.method == "POST" {
      handleTempAudioUpload(sock, req: req)
      return
    }

    if req.path.hasPrefix("/__liner_local/") {
      let subPath = String(req.path.dropFirst("/__liner_local/".count))
      if let resolved = MediaLibraryManager.shared.resolveLocalMediaURL(path: subPath) {
        serveFile(sock, url: resolved.url, mimeType: resolved.mimeType, rangeHeader: req.headers["range"], headOnly: req.method == "HEAD")
      } else {
        Self.sendSimple(sock, status: 404, reason: "Not Found", body: Data("Not Found".utf8))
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
      if n < 0 {
        if errno == EINTR { continue }
        return nil
      }
      if n == 0 { return nil }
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
        if n < 0 {
          if errno == EINTR { continue }
          break
        }
        if n == 0 { break }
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

  // MARK: - Non-Blocking Streaming CORS + Edge + Range Proxy

  private func handleProxyAsync(_ sock: Int32, req: ParsedRequest) {
    let targetString = req.headers["x-liner-target-url"] ?? queryParam(named: "url", from: req.query)
    guard let targetString = targetString,
          let targetUrl = URL(string: targetString),
          let scheme = targetUrl.scheme?.lowercased(),
          scheme == "https" || scheme == "http" else {
      Self.sendSimple(sock, status: 400, reason: "Bad Request", body: Data("Invalid target URL".utf8))
      shutdown(sock, SHUT_WR)
      close(sock)
      return
    }

    let host = targetUrl.host?.lowercased() ?? ""
    let isLinerZone = host == "tryliner.fun" || host.hasSuffix(".tryliner.fun")
    let isImageLike = req.method == "GET" && (
      host.hasSuffix("ytimg.com") ||
      host.hasSuffix("googleusercontent.com") ||
      host.hasSuffix("ggpht.com") ||
      host.hasSuffix("mzstatic.com") ||
      host.hasSuffix("scdn.co") ||
      host.hasSuffix("dzcdn.net") ||
      (host.hasSuffix("sndcdn.com") && !targetUrl.path.contains("/media/"))
    )

    var urlReq = URLRequest(url: targetUrl)
    urlReq.httpMethod = req.method
    urlReq.httpShouldHandleCookies = true
    urlReq.cachePolicy = isImageLike ? .returnCacheDataElseLoad : .reloadIgnoringLocalCacheData

    var customUserAgent: String? = nil
    for (key, value) in req.headers {
      if key == "x-liner-user-agent" {
        customUserAgent = value
        continue
      }
      if Self.skippedRequestHeaders.contains(key) { continue }
      urlReq.setValue(value, forHTTPHeaderField: key)
    }

    urlReq.setValue(customUserAgent ?? Self.linerDesktopUserAgent, forHTTPHeaderField: "User-Agent")

    if host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "googlevideo.com" || host.hasSuffix(".googlevideo.com") {
      let ytOrigin = targetUrl.absoluteString.contains("://www.youtube.com/")
        ? "https://www.youtube.com"
        : "https://music.youtube.com"
      urlReq.setValue(ytOrigin, forHTTPHeaderField: "Origin")
      urlReq.setValue("\(ytOrigin)/", forHTTPHeaderField: "Referer")
    } else if host == "music.apple.com" || host.hasSuffix(".music.apple.com") {
      urlReq.setValue("https://music.apple.com", forHTTPHeaderField: "Origin")
      urlReq.setValue("https://music.apple.com/", forHTTPHeaderField: "Referer")
    } else if host == "soundcloud.com" || host.hasSuffix(".soundcloud.com") || host.hasSuffix(".sndcdn.com") {
      urlReq.setValue("https://soundcloud.com", forHTTPHeaderField: "Origin")
      urlReq.setValue("https://soundcloud.com/", forHTTPHeaderField: "Referer")
    }

    if req.headers["range"] != nil || host.hasSuffix(".googlevideo.com") || host.hasSuffix(".r2.cloudflarestorage.com") {
      urlReq.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    }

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

    let origin = req.headers["origin"] ?? "http://127.0.0.1:\(port)"
    let task = proxySession.dataTask(with: urlReq)
    proxyDelegate.register(task: task, sock: sock, origin: origin, headOnly: req.method == "HEAD")
    task.resume()
  }

  private func handleTempAudioUpload(_ sock: Int32, req: ParsedRequest) {
    let origin = req.headers["origin"] ?? "http://127.0.0.1:\(port)"
    let allowedExts: Set<String> = ["mp3", "m4a", "mp4", "aac", "wav", "flac", "webm", "ogg"]
    let requestedExt = (queryParam(named: "ext", from: req.query) ?? "m4a").lowercased()
    let ext = allowedExts.contains(requestedExt) ? requestedExt : "m4a"

    let tmpDir = FileManager.default.temporaryDirectory
    if let existing = try? FileManager.default.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil) {
      for file in existing where file.lastPathComponent.hasPrefix("liner-active-blob.") {
        try? FileManager.default.removeItem(at: file)
      }
    }

    let destUrl = tmpDir.appendingPathComponent("liner-active-blob.\(ext)")
    do {
      try req.body.write(to: destUrl, options: .atomic)
      let payload: [String: String] = ["fileUrl": destUrl.absoluteString]
      let jsonData = try JSONSerialization.data(withJSONObject: payload, options: [])
      let headers: [(String, String)] = [
        ("Content-Type", "application/json; charset=utf-8"),
        ("Content-Length", "\(jsonData.count)"),
        ("Access-Control-Allow-Origin", origin),
        ("Access-Control-Allow-Credentials", "true"),
        ("Connection", "close"),
      ]
      Self.sendResponse(sock, status: 200, reason: "OK", headers: headers, body: jsonData)
    } catch {
      Self.sendSimple(sock, status: 500, reason: "Internal Server Error", body: Data("Temp write failed".utf8), origin: origin)
    }
  }

  // MARK: - Static Web Bundle & Local File Serving

  private func serveStaticAsset(_ sock: Int32, req: ParsedRequest) {
    var relPath = req.path.removingPercentEncoding ?? req.path
    if relPath == "/" || relPath.isEmpty {
      relPath = "/index.html"
    }
    let cleanRel = relPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let candidate = wwwRoot.appendingPathComponent(cleanRel).standardizedFileURL
    let rootPath = wwwRoot.standardizedFileURL.path

    var target = candidate
    var isDir: ObjCBool = false
    if !target.path.hasPrefix(rootPath) || !FileManager.default.fileExists(atPath: target.path, isDirectory: &isDir) || isDir.boolValue {
      target = wwwRoot.appendingPathComponent("index.html")
    }

    guard FileManager.default.fileExists(atPath: target.path) else {
      Self.sendSimple(sock, status: 404, reason: "Not Found", body: Data("Missing bundled asset".utf8))
      return
    }

    serveFile(
      sock,
      url: target,
      mimeType: Self.mimeType(for: target.pathExtension),
      rangeHeader: req.headers["range"],
      headOnly: req.method == "HEAD"
    )
  }

  private func serveFile(_ sock: Int32, url: URL, mimeType: String, rangeHeader: String?, headOnly: Bool) {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
          let fileSize = (attrs[.size] as? NSNumber)?.int64Value,
          let handle = try? FileHandle(forReadingFrom: url) else {
      Self.sendSimple(sock, status: 404, reason: "Not Found", body: Data("File unreadable".utf8))
      return
    }
    defer { try? handle.close() }

    var start: Int64 = 0
    var end: Int64 = max(0, fileSize - 1)
    var statusCode = 200
    var reason = "OK"

    if let rangeHeader = rangeHeader, rangeHeader.lowercased().hasPrefix("bytes="), fileSize > 0 {
      let rangeSpec = rangeHeader.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
      let parts = rangeSpec.split(separator: "-", omittingEmptySubsequences: false)
      if parts.count == 2 {
        let startStr = String(parts[0]).trimmingCharacters(in: .whitespaces)
        let endStr = String(parts[1]).trimmingCharacters(in: .whitespaces)
        if let parsedStart = Int64(startStr) {
          start = min(max(0, parsedStart), fileSize - 1)
          if let parsedEnd = Int64(endStr) {
            end = min(max(start, parsedEnd), fileSize - 1)
          } else {
            end = fileSize - 1
          }
          statusCode = 206
          reason = "Partial Content"
        } else if let suffixLen = Int64(endStr), suffixLen > 0 {
          start = max(0, fileSize - suffixLen)
          end = fileSize - 1
          statusCode = 206
          reason = "Partial Content"
        }
      }
    }

    let length = fileSize > 0 ? (end - start + 1) : 0
    var headers: [(String, String)] = [
      ("Content-Type", mimeType),
      ("Content-Length", "\(length)"),
      ("Accept-Ranges", "bytes"),
      ("Access-Control-Allow-Origin", "*"),
      ("Connection", "close"),
    ]
    if statusCode == 206 {
      headers.append(("Content-Range", "bytes \(start)-\(end)/\(fileSize)"))
    }

    var head = "HTTP/1.1 \(statusCode) \(reason)\r\n"
    for (k, v) in headers {
      head += "\(k): \(v)\r\n"
    }
    head += "\r\n"
    guard Self.writeAll(sock, data: Data(head.utf8)) else { return }

    if headOnly || length <= 0 { return }

    do {
      try handle.seek(toOffset: UInt64(start))
      var remaining = length
      while remaining > 0 {
        let toRead = Int(min(remaining, 65536))
        guard let chunk = try handle.read(upToCount: toRead), !chunk.isEmpty else { break }
        if !Self.writeAll(sock, data: chunk) { break }
        remaining -= Int64(chunk.count)
      }
    } catch {
      // client disconnected mid-stream
    }
  }

  // MARK: - Helpers

  private func sendCorsPreflight(_ sock: Int32, origin: String?) {
    let headers: [(String, String)] = [
      ("Access-Control-Allow-Origin", origin ?? "*"),
      ("Access-Control-Allow-Credentials", "true"),
      ("Access-Control-Allow-Headers", "*, authorization, content-type, range, x-liner-signature, x-liner-timestamp, x-liner-nonce, x-liner-edge, x-api-version, x-liner-platform, x-liner-version, x-liner-os, x-liner-target-url, x-liner-user-agent"),
      ("Access-Control-Allow-Methods", "GET, HEAD, POST, PUT, PATCH, DELETE, OPTIONS"),
      ("Access-Control-Max-Age", "600"),
      ("Content-Length", "0"),
      ("Connection", "close"),
    ]
    Self.sendResponse(sock, status: 200, reason: "OK", headers: headers, body: Data())
  }

  fileprivate static func sendSimple(_ sock: Int32, status: Int, reason: String, body: Data, origin: String? = nil) {
    var headers: [(String, String)] = [
      ("Content-Type", "text/plain; charset=utf-8"),
      ("Content-Length", "\(body.count)"),
      ("Connection", "close"),
    ]
    if let origin = origin {
      headers.append(("Access-Control-Allow-Origin", origin))
      headers.append(("Access-Control-Allow-Credentials", "true"))
    } else {
      headers.append(("Access-Control-Allow-Origin", "*"))
    }
    sendResponse(sock, status: status, reason: reason, headers: headers, body: body)
  }

  fileprivate static func sendResponse(_ sock: Int32, status: Int, reason: String, headers: [(String, String)], body: Data) {
    var head = "HTTP/1.1 \(status) \(reason)\r\n"
    for (k, v) in headers {
      head += "\(k): \(v)\r\n"
    }
    head += "\r\n"
    guard writeAll(sock, data: Data(head.utf8)) else { return }
    if !body.isEmpty {
      _ = writeAll(sock, data: body)
    }
  }

  @discardableResult
  fileprivate static func writeAll(_ sock: Int32, data: Data) -> Bool {
    return data.withUnsafeBytes { rawBuf -> Bool in
      guard let base = rawBuf.baseAddress else { return true }
      var sent = 0
      let total = rawBuf.count
      while sent < total {
        let n = Darwin.send(sock, base.advanced(by: sent), total - sent, 0)
        if n < 0 {
          if errno == EINTR || errno == EAGAIN || errno == EWOULDBLOCK {
            continue
          }
          return false
        }
        if n == 0 { return false }
        sent += n
      }
      return true
    }
  }

  private func queryParam(named name: String, from query: String) -> String? {
    for pair in query.split(separator: "&") {
      let kv = pair.split(separator: "=", maxSplits: 1)
      if kv.count == 2 && String(kv[0]) == name {
        return String(kv[1]).removingPercentEncoding
      }
    }
    return nil
  }

  private static func mimeType(for ext: String) -> String {
    switch ext.lowercased() {
    case "html", "htm": return "text/html; charset=utf-8"
    case "js", "mjs": return "application/javascript; charset=utf-8"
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
    case "m4a", "mp4": return "audio/mp4"
    case "aac": return "audio/aac"
    case "flac": return "audio/flac"
    case "wav": return "audio/wav"
    case "ogg", "opus": return "audio/ogg"
    case "webm": return "audio/webm"
    default: return "application/octet-stream"
    }
  }
}
