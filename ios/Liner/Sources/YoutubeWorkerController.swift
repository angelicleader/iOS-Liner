import Foundation
import WebKit

/// Hidden off-screen WKWebView loaded at https://www.youtube.com/robots.txt.
/// Mirrors Electron's hidden PoToken/YouTube worker window so youtubei.js decipher
/// snippets (`youtubePlayerEval`) execute safely outside the main Liner webview.
final class YoutubeWorkerController: NSObject, WKNavigationDelegate {
  private var webView: WKWebView?
  private var isLoaded = false
  private var pendingLoadCallbacks: [() -> Void] = []

  func ensureReady(completion: @escaping () -> Void) {
    DispatchQueue.main.async {
      if self.isLoaded, self.webView != nil {
        completion()
        return
      }
      self.pendingLoadCallbacks.append(completion)
      if self.webView != nil { return }

      let config = WKWebViewConfiguration()
      config.websiteDataStore = .default()
      let wv = WKWebView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), configuration: config)
      wv.navigationDelegate = self
      wv.isHidden = true
      self.webView = wv

      if let url = URL(string: "https://www.youtube.com/robots.txt") {
        wv.load(URLRequest(url: url))
      }
    }
  }

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    isLoaded = true
    let callbacks = pendingLoadCallbacks
    pendingLoadCallbacks.removeAll()
    callbacks.forEach { $0() }
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    let callbacks = pendingLoadCallbacks
    pendingLoadCallbacks.removeAll()
    callbacks.forEach { $0() }
  }

  func evalPlayer(
    script: String,
    env: [String: Any],
    completion: @escaping (Result<[String: String], Error>) -> Void
  ) {
    ensureReady { [weak self] in
      guard let self = self, let wv = self.webView else {
        completion(.failure(NSError(domain: "YoutubeWorker", code: -1, userInfo: [
          NSLocalizedDescriptionKey: "YouTube worker unavailable",
        ])))
        return
      }

      let js = """
      (function(script, env) {
        const exportedVars = {};
        const fn = new Function('n', 'sp', 'sig', script + '\\nreturn typeof exportedVars !== "undefined" ? exportedVars : { n: typeof n === "string" ? n : "", sp: typeof sp === "string" ? sp : "", sig: typeof sig === "string" ? sig : "" };');
        const out = fn(env.n || '', env.sp || '', env.sig || '') || {};
        const result = {};
        for (const k of Object.keys(out)) {
          if (typeof out[k] === 'string') result[k] = out[k];
        }
        return result;
      })(script, env);
      """

      wv.callAsyncJavaScript(
        js,
        arguments: ["script": script, "env": env],
        in: nil,
        in: .page
      ) { result in
        switch result {
        case .success(let value):
          var out: [String: String] = [:]
          if let dict = value as? [String: Any] {
            for (k, v) in dict {
              if let s = v as? String { out[k] = s }
            }
          }
          completion(.success(out))
        case .failure(let error):
          completion(.failure(error))
        }
      }
    }
  }
}
