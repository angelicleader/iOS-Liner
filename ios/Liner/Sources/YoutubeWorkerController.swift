import Foundation
import UIKit
import WebKit

private final class WeakYoutubeWorkerMessageHandler: NSObject, WKScriptMessageHandler {
  weak var target: WKScriptMessageHandler?

  init(_ target: WKScriptMessageHandler) {
    self.target = target
  }

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    target?.userContentController(userContentController, didReceive: message)
  }
}

/// Hidden off-screen WKWebView loaded at https://www.youtube.com/robots.txt.
/// Mirrors Electron's PoTokenService window: runs BotGuard PO token minter,
/// YouTube TV session helper, meriyah n-solver, and youtubei.js decipher eval.
final class YoutubeWorkerController: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
  private weak var containerView: UIView?
  private var webView: WKWebView?
  private var isReady = false
  private var nextRequestId = 1
  private var readyCallbacks: [() -> Void] = []
  private var pendingRequests: [Int: (timeout: DispatchWorkItem, completion: (Result<Any, Error>) -> Void)] = [:]

  private static let allowedFetchHosts: Set<String> = [
    "www.google.com",
    "www.gstatic.com",
    "jnn-pa.googleapis.com",
    "www.youtube.com",
    "music.youtube.com",
    "youtube.com",
  ]

  private lazy var fetchSession: URLSession = {
    let config = URLSessionConfiguration.default
    config.httpCookieAcceptPolicy = .always
    config.httpShouldSetCookies = true
    config.httpCookieStorage = HTTPCookieStorage.shared
    config.timeoutIntervalForRequest = 15
    config.timeoutIntervalForResource = 25
    return URLSession(configuration: config)
  }()

  func attach(to view: UIView) {
    DispatchQueue.main.async {
      self.containerView = view
      if let wv = self.webView, wv.superview == nil {
        view.insertSubview(wv, at: 0)
      }
    }
  }

  func ensureReady(timeoutSeconds: TimeInterval = 20, completion: @escaping (Error?) -> Void) {
    DispatchQueue.main.async {
      if self.isReady, self.webView != nil {
        completion(nil)
        return
      }

      var finished = false
      let timeoutWork = DispatchWorkItem { [weak self] in
        guard !finished else { return }
        finished = true
        self?.resetWorker(error: NSError(domain: "YoutubeWorker", code: -2, userInfo: [
          NSLocalizedDescriptionKey: "YouTube BotGuard worker timed out waiting to start",
        ]))
        completion(NSError(domain: "YoutubeWorker", code: -2, userInfo: [
          NSLocalizedDescriptionKey: "YouTube BotGuard worker timed out waiting to start",
        ]))
      }
      DispatchQueue.main.asyncAfter(deadline: .now() + min(timeoutSeconds, 18), execute: timeoutWork)

      self.readyCallbacks.append {
        guard !finished else { return }
        finished = true
        timeoutWork.cancel()
        completion(nil)
      }

      if self.webView != nil { return }
      self.createAndLoadWebView()
    }
  }

  private func loadWorkerBundleSource() -> String? {
    if let url = Bundle.main.url(forResource: "ios-youtube-worker", withExtension: "js", subdirectory: "www"),
       let src = try? String(contentsOf: url, encoding: .utf8) {
      return src
    }
    if let resUrl = Bundle.main.resourceURL?.appendingPathComponent("www/ios-youtube-worker.js"),
       let src = try? String(contentsOf: resUrl, encoding: .utf8) {
      return src
    }
    return nil
  }

  private func createAndLoadWebView() {
    let config = WKWebViewConfiguration()
    config.websiteDataStore = .default()
    let ucc = WKUserContentController()
    ucc.add(WeakYoutubeWorkerMessageHandler(self), name: "linerYoutubeWorker")

    if let workerJs = loadWorkerBundleSource() {
      ucc.addUserScript(
        WKUserScript(source: workerJs, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
      )
    } else {
      NSLog("[Liner] WARNING: www/ios-youtube-worker.js missing from bundle")
    }
    config.userContentController = ucc

    let wv = WKWebView(frame: CGRect(x: -10, y: -10, width: 1, height: 1), configuration: config)
    wv.navigationDelegate = self
    wv.customUserAgent = LocalHTTPServer.linerDesktopUserAgent
    wv.alpha = 0.01
    wv.isUserInteractionEnabled = false
    if let container = containerView {
      container.insertSubview(wv, at: 0)
    }
    self.webView = wv

    if let url = URL(string: "https://www.youtube.com/robots.txt") {
      wv.load(URLRequest(url: url))
    }
  }

  private func resetWorker(error: Error? = nil) {
    isReady = false
    if let wv = webView {
      wv.configuration.userContentController.removeScriptMessageHandler(forName: "linerYoutubeWorker")
      wv.removeFromSuperview()
      webView = nil
    }
    let callbacks = readyCallbacks
    readyCallbacks.removeAll()
    callbacks.forEach { $0() }

    let err = error ?? NSError(domain: "YoutubeWorker", code: -3, userInfo: [
      NSLocalizedDescriptionKey: "YouTube worker reset",
    ])
    let pending = pendingRequests
    pendingRequests.removeAll()
    for (_, entry) in pending {
      entry.timeout.cancel()
      entry.completion(.failure(err))
    }
  }

  func request(
    method: String,
    payload: [String: Any] = [:],
    timeoutSeconds: TimeInterval = 20,
    completion: @escaping (Result<Any, Error>) -> Void
  ) {
    ensureReady(timeoutSeconds: timeoutSeconds) { [weak self] err in
      guard let self = self else { return }
      if let err = err {
        completion(.failure(err))
        return
      }
      guard let wv = self.webView else {
        completion(.failure(NSError(domain: "YoutubeWorker", code: -1, userInfo: [
          NSLocalizedDescriptionKey: "YouTube worker unavailable",
        ])))
        return
      }

      let reqId = self.nextRequestId
      self.nextRequestId += 1

      let timeoutWork = DispatchWorkItem { [weak self] in
        guard let self = self,
              let entry = self.pendingRequests.removeValue(forKey: reqId) else { return }
        entry.completion(.failure(NSError(domain: "YoutubeWorker", code: -4, userInfo: [
          NSLocalizedDescriptionKey: "YouTube worker \(method) timed out",
        ])))
      }
      self.pendingRequests[reqId] = (timeout: timeoutWork, completion: completion)
      DispatchQueue.main.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutWork)

      let methodJson = Self.jsonLiteral(method)
      let payloadJson = Self.jsonLiteral(payload)
      let js = "window.__linerYtWorkerDispatch && window.__linerYtWorkerDispatch(\(reqId), \(methodJson), \(payloadJson));"
      wv.evaluateJavaScript(js) { [weak self] _, evalErr in
        guard let self = self, let evalErr = evalErr else { return }
        if let entry = self.pendingRequests.removeValue(forKey: reqId) {
          entry.timeout.cancel()
          entry.completion(.failure(evalErr))
        }
      }
    }
  }

  // MARK: - WKNavigationDelegate

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    resetWorker(error: error)
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    resetWorker(error: error)
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    resetWorker(error: NSError(domain: "YoutubeWorker", code: -5, userInfo: [
      NSLocalizedDescriptionKey: "YouTube worker WebContent process terminated",
    ]))
  }

  // MARK: - WKScriptMessageHandler

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let body = message.body as? [String: Any],
          let type = body["type"] as? String else { return }

    switch type {
    case "ready":
      isReady = true
      let callbacks = readyCallbacks
      readyCallbacks.removeAll()
      callbacks.forEach { $0() }

    case "result":
      guard let reqId = (body["id"] as? NSNumber)?.intValue,
            let entry = pendingRequests.removeValue(forKey: reqId) else { return }
      entry.timeout.cancel()
      if let errStr = body["error"] as? String {
        entry.completion(.failure(NSError(domain: "YoutubeWorker", code: -6, userInfo: [
          NSLocalizedDescriptionKey: errStr,
        ])))
      } else {
        entry.completion(.success(body["value"] ?? NSNull()))
      }

    case "fetch":
      guard let fetchId = (body["fetchId"] as? NSNumber)?.intValue,
            let rawUrl = body["url"] as? String else { return }
      handleNativeFetch(
        fetchId: fetchId,
        rawUrl: rawUrl,
        method: (body["method"] as? String) ?? "GET",
        headers: (body["headers"] as? [String: String]) ?? [:],
        bodyString: body["body"] as? String,
        userAgent: body["userAgent"] as? String
      )

    default:
      break
    }
  }

  private func handleNativeFetch(
    fetchId: Int,
    rawUrl: String,
    method: String,
    headers: [String: String],
    bodyString: String?,
    userAgent: String?
  ) {
    guard let url = URL(string: rawUrl),
          let scheme = url.scheme?.lowercased(),
          scheme == "https",
          let host = url.host?.lowercased(),
          Self.allowedFetchHosts.contains(host) else {
      resolveNativeFetch(fetchId: fetchId, status: 0, text: "", error: "Disallowed worker fetch URL: \(rawUrl)")
      return
    }

    var req = URLRequest(url: url)
    req.httpMethod = method
    req.httpShouldHandleCookies = true
    for (k, v) in headers {
      let lower = k.lowercased()
      if lower == "origin" || lower == "referer" || lower == "user-agent" { continue }
      req.setValue(v, forHTTPHeaderField: k)
    }
    req.setValue(userAgent ?? LocalHTTPServer.linerDesktopUserAgent, forHTTPHeaderField: "User-Agent")

    if host == "jnn-pa.googleapis.com" || host.hasSuffix("youtube.com") {
      req.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
      req.setValue("https://www.youtube.com/", forHTTPHeaderField: "Referer")
    }

    if let bodyString = bodyString, !bodyString.isEmpty, method != "GET", method != "HEAD" {
      req.httpBody = Data(bodyString.utf8)
    }

    fetchSession.dataTask(with: req) { [weak self] data, response, error in
      if let error = error {
        self?.resolveNativeFetch(fetchId: fetchId, status: 0, text: "", error: error.localizedDescription)
        return
      }
      let status = (response as? HTTPURLResponse)?.statusCode ?? 200
      let text = data.flatMap { String(data: $0, encoding: .utf8) } ?? ""
      self?.resolveNativeFetch(fetchId: fetchId, status: status, text: text, error: nil)
    }.resume()
  }

  private func resolveNativeFetch(fetchId: Int, status: Int, text: String, error: String?) {
    DispatchQueue.main.async {
      guard let wv = self.webView else { return }
      let textJson = Self.jsonLiteral(text)
      let errJson = error.map { Self.jsonLiteral($0) } ?? "undefined"
      let js = "window.__linerYtWorkerFetchResult && window.__linerYtWorkerFetchResult(\(fetchId), \(status), \(textJson), \(errJson));"
      wv.evaluateJavaScript(js, completionHandler: nil)
    }
  }

  private static func jsonLiteral(_ obj: Any) -> String {
    if obj is NSNull { return "null" }
    if let str = obj as? String,
       let data = try? JSONSerialization.data(withJSONObject: [str]),
       let wrapped = String(data: data, encoding: .utf8),
       wrapped.count >= 2 {
      return String(wrapped.dropFirst().dropLast())
    }
    if JSONSerialization.isValidJSONObject(obj),
       let data = try? JSONSerialization.data(withJSONObject: obj),
       let text = String(data: data, encoding: .utf8) {
      return text
    }
    if let num = obj as? NSNumber {
      if CFGetTypeID(num) == CFBooleanGetTypeID() {
        return num.boolValue ? "true" : "false"
      }
      return num.stringValue
    }
    return "null"
  }
}
