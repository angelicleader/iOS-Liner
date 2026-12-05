import AVFoundation
import SafariServices
import UIKit
import UniformTypeIdentifiers
import WebKit

final class WebViewController: UIViewController,
  WKScriptMessageHandler,
  WKUIDelegate,
  WKNavigationDelegate,
  WKHTTPCookieStoreObserver,
  UIDocumentPickerDelegate
{
  private var webView: WKWebView!
  private var localServer: LocalHTTPServer!
  private var nowPlaying: NowPlayingManager!
  private var nativeAudio: NativeAudioPlayer!
  private let youtubeWorker = YoutubeWorkerController()

  private var pendingFilePickerRequestId: String?
  private var currentStatusBarStyle: UIStatusBarStyle = .lightContent
  private var pendingDeeplinks: [(type: String, id: String)] = []
  private var pageLoaded = false
  private var appReady = false
  private var serverStartError: String?
  private var wwwIndexExists = false
  private var webProcessCrashCount = 0
  private var bootErrors: [String] = []
  private var bootWatchdog: DispatchWorkItem?
  private var bgTaskId: UIBackgroundTaskIdentifier = .invalid
  private var isAudioInterrupted = false

  private let loadingOverlay = UIView()
  private let spinner = UIActivityIndicatorView(style: .large)
  private let diagnosticOverlay = UIView()
  private let diagnosticTextView = UITextView()

  override var preferredStatusBarStyle: UIStatusBarStyle {
    currentStatusBarStyle
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black

    startLocalServer()
    setupNativeAudio()
    setupNowPlaying()
    setupAudioSessionObservers()
    youtubeWorker.attach(to: view)
    setupWebView()
    setupOverlays()
    loadApp()
  }

  deinit {
    bootWatchdog?.cancel()
    NotificationCenter.default.removeObserver(self)
    localServer?.stop()
  }

  // MARK: - Boot

  private func startLocalServer() {
    let wwwUrl = Bundle.main.resourceURL?.appendingPathComponent("www", isDirectory: true)
      ?? Bundle.main.bundleURL.appendingPathComponent("www", isDirectory: true)
    let indexFile = wwwUrl.appendingPathComponent("index.html")
    wwwIndexExists = FileManager.default.fileExists(atPath: indexFile.path)
    localServer = LocalHTTPServer(wwwRoot: wwwUrl)
    do {
      try localServer.start(preferredPort: 47821)
    } catch {
      serverStartError = error.localizedDescription
      NSLog("[Liner] Failed to start localhost server: %@", error.localizedDescription)
    }
  }

  private func setupNativeAudio() {
    nativeAudio = NativeAudioPlayer { [weak self] event in
      self?.dispatchNativeAudioEvent(event)
    }
  }

  private func setupNowPlaying() {
    nowPlaying = NowPlayingManager { [weak self] payload in
      self?.dispatchRemoteCommand(payload)
    }
  }

  private func setupAudioSessionObservers() {
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleAudioInterruption(_:)),
      name: AVAudioSession.interruptionNotification,
      object: AVAudioSession.sharedInstance()
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleRouteChange(_:)),
      name: AVAudioSession.routeChangeNotification,
      object: AVAudioSession.sharedInstance()
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleMediaServicesReset(_:)),
      name: AVAudioSession.mediaServicesWereResetNotification,
      object: AVAudioSession.sharedInstance()
    )
  }

  @objc private func handleAudioInterruption(_ notification: Notification) {
    guard let info = notification.userInfo,
          let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }

    let reasonVal = info[AVAudioSessionInterruptionReasonKey] as? UInt
    let optionsVal = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
    PlaybackDiagnostics.shared.record(
      "session",
      "interruption \(type == .began ? "began" : "ended") reason=\(reasonVal.map { "\($0)" } ?? "none") options=\(optionsVal) app=\(PlaybackDiagnostics.appState)"
    )
    if type == .began {
      isAudioInterrupted = true
      nativeAudio?.handleInterruptionBegan()
    } else if type == .ended {
      isAudioInterrupted = false
      let optVal = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
      let opts = AVAudioSession.InterruptionOptions(rawValue: optVal)
      nativeAudio?.handleInterruptionEnded(shouldResume: opts.contains(.shouldResume))
    }
  }

  @objc private func handleMediaServicesReset(_ notification: Notification) {
    PlaybackDiagnostics.shared.record("session", "media services were reset")
    NowPlayingManager.configurePlaybackAudioSession()
  }

  @objc private func handleRouteChange(_ notification: Notification) {
    guard let info = notification.userInfo,
          let reasonVal = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
          let reason = AVAudioSession.RouteChangeReason(rawValue: reasonVal) else { return }
    let outputs = AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
    PlaybackDiagnostics.shared.record("session", "route change reason=\(reasonVal) output=\(outputs)")
    if reason == .oldDeviceUnavailable {
      nativeAudio?.pause()
      dispatchRemoteCommand(["type": "pause"])
    }
  }

  private func setupWebView() {
    let config = WKWebViewConfiguration()
    config.allowsInlineMediaPlayback = true
    config.mediaTypesRequiringUserActionForPlayback = []
    config.allowsAirPlayForMediaPlayback = true
    config.allowsPictureInPictureMediaPlayback = true
    config.preferences.javaScriptCanOpenWindowsAutomatically = true

    let contentController = WKUserContentController()
    contentController.add(self, name: "linerIos")

    // Mitigate iOS 16 WebKit SharedWorker hang & capture early JS boot errors before React mounts
    let guardScript = """
    try { delete window.SharedWorker; } catch (e) {}
    window.addEventListener('error', function(ev) {
      try {
        var msg = (ev && ev.message) || 'Unknown JS error';
        var src = (ev && ev.filename) ? (' @ ' + ev.filename + ':' + ev.lineno + ':' + ev.colno) : '';
        window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.linerIos &&
          window.webkit.messageHandlers.linerIos.postMessage({ action: 'bootError', message: 'JS error: ' + msg + src });
      } catch (_) {}
    });
    window.addEventListener('unhandledrejection', function(ev) {
      try {
        var r = ev && ev.reason;
        var msg = (r && (r.stack || r.message)) ? String(r.stack || r.message) : String(r);
        window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.linerIos &&
          window.webkit.messageHandlers.linerIos.postMessage({ action: 'bootError', message: 'Unhandled rejection: ' + msg });
      } catch (_) {}
    });
    """
    contentController.addUserScript(
      WKUserScript(source: guardScript, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    )

    // Inject synchronous iOS native bootstrap configuration before any JS runs
    let bootstrapDict: [String: Any] = [
      "port": Int(localServer.port),
      "version": (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? "2.2.0",
      "iosVersion": UIDevice.current.systemVersion,
      "deviceModel": UIDevice.current.model,
      "initialAuthSession": AuthStorage.shared.load(named: "session.json") ?? NSNull(),
      "initialYoutubeAuthSession": AuthStorage.shared.load(named: "youtube-session.json") ?? NSNull(),
    ]
    if let jsonData = try? JSONSerialization.data(withJSONObject: bootstrapDict, options: []),
       let jsonStr = String(data: jsonData, encoding: .utf8) {
      let script = WKUserScript(
        source: "window.__linerIosNative = \(jsonStr);",
        injectionTime: .atDocumentStart,
        forMainFrameOnly: true
      )
      contentController.addUserScript(script)
    }

    config.userContentController = contentController

    webView = WKWebView(frame: .zero, configuration: config)
    webView.translatesAutoresizingMaskIntoConstraints = false
    webView.customUserAgent = LocalHTTPServer.linerDesktopUserAgent
    webView.backgroundColor = .black
    webView.isOpaque = false
    webView.scrollView.backgroundColor = .black
    webView.scrollView.bounces = false
    webView.scrollView.contentInsetAdjustmentBehavior = .never
    webView.uiDelegate = self
    webView.navigationDelegate = self
    if #available(iOS 16.4, *) {
      webView.isInspectable = true
    }

    // Mirror tryliner.fun cookies (including Cloudflare cf_clearance from Turnstile iframe)
    // into HTTPCookieStorage.shared and LocalHTTPServer.
    let cookieStore = config.websiteDataStore.httpCookieStore
    cookieStore.add(self)
    syncCookiesFromWebKit(cookieStore)

    view.addSubview(webView)
    NSLayoutConstraint.activate([
      webView.topAnchor.constraint(equalTo: view.topAnchor),
      webView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      webView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      webView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
    ])
  }

  private func setupOverlays() {
    // Launch spinner (auto-dismisses once React signals appReady or page loads)
    loadingOverlay.translatesAutoresizingMaskIntoConstraints = false
    loadingOverlay.backgroundColor = .black
    spinner.translatesAutoresizingMaskIntoConstraints = false
    spinner.color = UIColor(red: 0.86, green: 0.96, blue: 0.79, alpha: 1.0)
    spinner.startAnimating()
    loadingOverlay.addSubview(spinner)
    view.addSubview(loadingOverlay)

    NSLayoutConstraint.activate([
      loadingOverlay.topAnchor.constraint(equalTo: view.topAnchor),
      loadingOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      loadingOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      loadingOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      spinner.centerXAnchor.constraint(equalTo: loadingOverlay.centerXAnchor),
      spinner.centerYAnchor.constraint(equalTo: loadingOverlay.centerYAnchor),
    ])

    // Diagnostic overlay (hidden unless boot fails or times out)
    diagnosticOverlay.translatesAutoresizingMaskIntoConstraints = false
    diagnosticOverlay.backgroundColor = UIColor(white: 0.05, alpha: 0.98)
    diagnosticOverlay.isHidden = true

    let titleLabel = UILabel()
    titleLabel.translatesAutoresizingMaskIntoConstraints = false
    titleLabel.text = "Liner iOS — Boot Diagnostics"
    titleLabel.textColor = UIColor(red: 0.86, green: 0.96, blue: 0.79, alpha: 1.0)
    titleLabel.font = .boldSystemFont(ofSize: 17)

    diagnosticTextView.translatesAutoresizingMaskIntoConstraints = false
    diagnosticTextView.backgroundColor = UIColor(white: 0.1, alpha: 1.0)
    diagnosticTextView.textColor = .white
    diagnosticTextView.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
    diagnosticTextView.isEditable = false
    diagnosticTextView.layer.cornerRadius = 10
    diagnosticTextView.textContainerInset = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)

    let reloadBtn = UIButton(type: .system)
    reloadBtn.translatesAutoresizingMaskIntoConstraints = false
    reloadBtn.setTitle("Reload", for: .normal)
    reloadBtn.backgroundColor = UIColor(red: 0.86, green: 0.96, blue: 0.79, alpha: 1.0)
    reloadBtn.setTitleColor(.black, for: .normal)
    reloadBtn.titleLabel?.font = .boldSystemFont(ofSize: 15)
    reloadBtn.layer.cornerRadius = 10
    reloadBtn.addTarget(self, action: #selector(handleReloadTap), for: .touchUpInside)

    let copyBtn = UIButton(type: .system)
    copyBtn.translatesAutoresizingMaskIntoConstraints = false
    copyBtn.setTitle("Copy Log", for: .normal)
    copyBtn.backgroundColor = UIColor(white: 0.2, alpha: 1.0)
    copyBtn.setTitleColor(.white, for: .normal)
    copyBtn.titleLabel?.font = .systemFont(ofSize: 15, weight: .medium)
    copyBtn.layer.cornerRadius = 10
    copyBtn.addTarget(self, action: #selector(handleCopyLogTap), for: .touchUpInside)

    let btnStack = UIStackView(arrangedSubviews: [reloadBtn, copyBtn])
    btnStack.translatesAutoresizingMaskIntoConstraints = false
    btnStack.axis = .horizontal
    btnStack.spacing = 10
    btnStack.distribution = .fillEqually

    diagnosticOverlay.addSubview(titleLabel)
    diagnosticOverlay.addSubview(diagnosticTextView)
    diagnosticOverlay.addSubview(btnStack)
    view.addSubview(diagnosticOverlay)

    NSLayoutConstraint.activate([
      diagnosticOverlay.topAnchor.constraint(equalTo: view.topAnchor),
      diagnosticOverlay.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      diagnosticOverlay.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      diagnosticOverlay.trailingAnchor.constraint(equalTo: view.trailingAnchor),

      titleLabel.topAnchor.constraint(equalTo: diagnosticOverlay.safeAreaLayoutGuide.topAnchor, constant: 16),
      titleLabel.leadingAnchor.constraint(equalTo: diagnosticOverlay.leadingAnchor, constant: 16),
      titleLabel.trailingAnchor.constraint(equalTo: diagnosticOverlay.trailingAnchor, constant: -16),

      diagnosticTextView.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 12),
      diagnosticTextView.leadingAnchor.constraint(equalTo: diagnosticOverlay.leadingAnchor, constant: 16),
      diagnosticTextView.trailingAnchor.constraint(equalTo: diagnosticOverlay.trailingAnchor, constant: -16),
      diagnosticTextView.bottomAnchor.constraint(equalTo: btnStack.topAnchor, constant: -12),

      btnStack.leadingAnchor.constraint(equalTo: diagnosticOverlay.leadingAnchor, constant: 16),
      btnStack.trailingAnchor.constraint(equalTo: diagnosticOverlay.trailingAnchor, constant: -16),
      btnStack.bottomAnchor.constraint(equalTo: diagnosticOverlay.safeAreaLayoutGuide.bottomAnchor, constant: -16),
      btnStack.heightAnchor.constraint(equalToConstant: 44),
    ])
  }

  @objc private func handleReloadTap() {
    diagnosticOverlay.isHidden = true
    loadingOverlay.isHidden = false
    loadingOverlay.alpha = 1
    spinner.startAnimating()
    bootErrors.removeAll()
    appReady = false
    pageLoaded = false
    loadApp()
  }

  @objc private func handleCopyLogTap() {
    UIPasteboard.general.string = diagnosticTextView.text
  }

  private func hideLoadingOverlay() {
    guard !loadingOverlay.isHidden else { return }
    UIView.animate(withDuration: 0.2, animations: {
      self.loadingOverlay.alpha = 0
    }, completion: { _ in
      self.loadingOverlay.isHidden = true
      self.spinner.stopAnimating()
    })
  }

  private func showDiagnostic(reason: String) {
    DispatchQueue.main.async {
      self.bootWatchdog?.cancel()
      self.hideLoadingOverlay()
      let bundlePath = Bundle.main.bundlePath
      let lines: [String] = [
        "Reason: \(reason)",
        "iOS: \(UIDevice.current.systemVersion) (\(UIDevice.current.model))",
        "Bundle: \(bundlePath)",
        "www/index.html exists: \(self.wwwIndexExists)",
        "LocalHTTPServer port: \(self.localServer?.port ?? 0)",
        "Server start error: \(self.serverStartError ?? "none")",
        "Page loaded: \(self.pageLoaded), App ready: \(self.appReady)",
        "WebContent crashes: \(self.webProcessCrashCount)",
        "",
        "Captured errors:",
      ] + (self.bootErrors.isEmpty ? ["(none)"] : self.bootErrors)
      self.diagnosticTextView.text = lines.joined(separator: "\n")
      self.diagnosticOverlay.isHidden = false
    }
  }

  private func loadApp() {
    bootWatchdog?.cancel()
    if let err = serverStartError {
      showDiagnostic(reason: "LocalHTTPServer failed to start: \(err)")
      return
    }
    if localServer.port == 0 {
      showDiagnostic(reason: "LocalHTTPServer port is 0")
      return
    }
    if !wwwIndexExists {
      showDiagnostic(reason: "Bundled web app (www/index.html) is missing inside Liner.app")
      return
    }
    guard let url = URL(string: "http://127.0.0.1:\(localServer.port)/") else {
      showDiagnostic(reason: "Invalid localhost URL")
      return
    }

    let watchdog = DispatchWorkItem { [weak self] in
      guard let self = self, !self.appReady else { return }
      self.webView.evaluateJavaScript("document.getElementById('root')?.innerHTML.length ?? -1") { val, err in
        let rootLen = (val as? NSNumber)?.intValue ?? -1
        if rootLen > 0 {
          self.appReady = true
          self.hideLoadingOverlay()
          return
        }
        let evalErr = err.map { " (eval error: \($0.localizedDescription))" } ?? ""
        self.showDiagnostic(reason: "UI did not render within 10s (rootLen=\(rootLen))\(evalErr)")
      }
    }
    bootWatchdog = watchdog
    DispatchQueue.main.asyncAfter(deadline: .now() + 10.0, execute: watchdog)

    webView.load(URLRequest(url: url))
  }

  // MARK: - Foreground / Deeplinks / Remote Commands

  private func beginBackgroundTransitionTask() {
    guard bgTaskId == .invalid else { return }
    bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "LinerAudioBackgroundTransition") { [weak self] in
      PlaybackDiagnostics.shared.record("bg", "web background task expired")
      self?.endBackgroundTransitionTask()
    }
  }

  private func endBackgroundTransitionTask() {
    guard bgTaskId != .invalid else { return }
    let taskId = bgTaskId
    bgTaskId = .invalid
    UIApplication.shared.endBackgroundTask(taskId)
  }

  private func keepWebPlaybackAliveInBackground() {
    guard nowPlaying?.isActivelyPlaying == true, !isAudioInterrupted else { return }
    localServer?.ensureRunning()
    beginBackgroundTransitionTask()
  }

  func notifyWillBackground() {
    PlaybackDiagnostics.shared.record("app", "will resign active, playing=\(nowPlaying?.isActivelyPlaying == true)")
    keepWebPlaybackAliveInBackground()
  }

  func notifyDidEnterBackground() {
    PlaybackDiagnostics.shared.record("app", "entered background, playing=\(nowPlaying?.isActivelyPlaying == true)")
    guard nowPlaying?.isActivelyPlaying == true, !isAudioInterrupted else { return }
    keepWebPlaybackAliveInBackground()
  }

  func notifyForeground() {
    PlaybackDiagnostics.shared.record("app", "will enter foreground")
    endBackgroundTransitionTask()
    localServer?.ensureRunning()
    webView?.evaluateJavaScript("window.dispatchEvent(new Event('focus'));", completionHandler: nil)
  }

  func notifyDidBecomeActive() {
    endBackgroundTransitionTask()
    localServer?.ensureRunning()
  }

  private func dispatchNativeAudioEvent(_ payload: [String: Any]) {
    let block = {
      guard let data = try? JSONSerialization.data(withJSONObject: payload),
            let json = String(data: data, encoding: .utf8) else { return }
      self.webView?.evaluateJavaScript("window.__linerIosAudioEvent && window.__linerIosAudioEvent(\(json));", completionHandler: nil)
    }
    if Thread.isMainThread {
      block()
    } else {
      DispatchQueue.main.async(execute: block)
    }
  }

  func dispatchDeeplink(type: String, id: String) {
    DispatchQueue.main.async {
      guard self.pageLoaded else {
        self.pendingDeeplinks.append((type, id))
        return
      }
      let payload: [String: String] = ["type": type, "id": id]
      guard let data = try? JSONSerialization.data(withJSONObject: payload),
            let json = String(data: data, encoding: .utf8) else { return }
      self.webView.evaluateJavaScript("window.__linerIosDispatchDeeplink && window.__linerIosDispatchDeeplink(\(json));", completionHandler: nil)
    }
  }

  private func dispatchRemoteCommand(_ payload: [String: Any]) {
    DispatchQueue.main.async {
      guard let data = try? JSONSerialization.data(withJSONObject: payload),
            let json = String(data: data, encoding: .utf8) else { return }
      self.webView?.evaluateJavaScript("window.__linerIosRemoteCommand && window.__linerIosRemoteCommand(\(json));", completionHandler: nil)
    }
  }

  private func resolveRpc(requestId: String, value: Any? = nil, error: String? = nil) {
    DispatchQueue.main.async {
      let idJson = Self.jsonLiteral(requestId)
      let valJson = Self.jsonLiteral(value ?? NSNull())
      let errJson = error.map { Self.jsonLiteral($0) } ?? "undefined"
      let js = "window.__linerIosResolveRpc && window.__linerIosResolveRpc(\(idJson), \(valJson), \(errJson));"
      self.webView?.evaluateJavaScript(js, completionHandler: nil)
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

  // MARK: - WKHTTPCookieStoreObserver

  func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
    syncCookiesFromWebKit(cookieStore)
  }

  private func syncCookiesFromWebKit(_ cookieStore: WKHTTPCookieStore) {
    cookieStore.getAllCookies { [weak self] cookies in
      guard let self = self else { return }
      var latestClearance: String?
      for cookie in cookies {
        let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if domain == "tryliner.fun" || domain.hasSuffix(".tryliner.fun") {
          HTTPCookieStorage.shared.setCookie(cookie)
          if cookie.name == "cf_clearance" {
            latestClearance = cookie.value
          }
        }
      }
      if let clearance = latestClearance {
        self.localServer.setClearanceCookie(clearance)
      }
    }
  }

  // MARK: - WKNavigationDelegate & WKUIDelegate

  func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
    pageLoaded = true
    if !pendingDeeplinks.isEmpty {
      let queued = pendingDeeplinks
      pendingDeeplinks.removeAll()
      for item in queued {
        dispatchDeeplink(type: item.type, id: item.id)
      }
    }
  }

  func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
    bootErrors.append("didFailProvisionalNavigation: \(error.localizedDescription)")
    showDiagnostic(reason: "Failed to load local app: \(error.localizedDescription)")
  }

  func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
    bootErrors.append("didFail: \(error.localizedDescription)")
    if !appReady {
      showDiagnostic(reason: "Navigation failed: \(error.localizedDescription)")
    }
  }

  func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
    webProcessCrashCount += 1
    bootErrors.append("WKWebView WebContent process terminated (#\(webProcessCrashCount))")
    if webProcessCrashCount <= 2 {
      webView.reload()
    } else {
      showDiagnostic(reason: "WebKit WebContent process crashed repeatedly (check entitlements / tweak injection in Choicy)")
    }
  }

  func webView(
    _ webView: WKWebView,
    createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction,
    windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if let url = navigationAction.request.url {
      openExternalURL(url)
    }
    return nil
  }

  private func openExternalURL(_ url: URL) {
    DispatchQueue.main.async {
      guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else {
        UIApplication.shared.open(url, options: [:], completionHandler: nil)
        return
      }
      let presentSafari = {
        let safari = SFSafariViewController(url: url)
        safari.preferredControlTintColor = UIColor(red: 0.86, green: 0.96, blue: 0.79, alpha: 1.0)
        safari.dismissButtonStyle = .close
        self.present(safari, animated: true, completion: nil)
      }
      if self.presentedViewController != nil {
        self.dismiss(animated: false, completion: presentSafari)
      } else {
        presentSafari()
      }
    }
  }

  // MARK: - WKScriptMessageHandler (`linerIos`)

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let body = message.body as? [String: Any],
          let action = body["action"] as? String else { return }
    let requestId = body["requestId"] as? String

    switch action {
    case "appReady":
      appReady = true
      bootWatchdog?.cancel()
      diagnosticOverlay.isHidden = true
      hideLoadingOverlay()

    case "bootError":
      let msg = (body["message"] as? String) ?? "Unknown boot error"
      bootErrors.append(msg)
      if !appReady {
        showDiagnostic(reason: msg)
      }

    case "setTheme":
      let isLight = (body["theme"] as? String) == "light"
      currentStatusBarStyle = isLight ? .darkContent : .lightContent
      let bg: UIColor = isLight ? UIColor(red: 0.894, green: 0.894, blue: 0.906, alpha: 1) : .black
      view.backgroundColor = bg
      webView.backgroundColor = bg
      webView.scrollView.backgroundColor = bg
      setNeedsStatusBarAppearanceUpdate()

    case "haptic":
      triggerHaptic(style: (body["style"] as? String) ?? "light")

    case "setEdgeKey":
      localServer.setEdgeKey(body["key"] as? String)

    case "setAuthSession":
      AuthStorage.shared.save(body["session"] as? [String: Any], named: "session.json")

    case "setYoutubeAuthSession":
      AuthStorage.shared.save(body["session"] as? [String: Any], named: "youtube-session.json")

    case "copyPlaybackLog":
      let entries = (body["entries"] as? [[String: Any]]) ?? []
      let count = PlaybackDiagnostics.shared.copyToPasteboard(jsEntries: entries)
      if let rid = requestId { resolveRpc(requestId: rid, value: count) }

    case "updateNowPlaying":
      nowPlaying.update(body["nowPlaying"] as? [String: Any])

    case "openExternalUrl":
      if let urlStr = body["url"] as? String, let url = URL(string: urlStr) {
        openExternalURL(url)
      }

    // Cache stats & clearing
    case "getCacheStats":
      guard let rid = requestId else { return }
      let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      let diskBytes = cacheDir.map { Self.directorySize(at: $0) } ?? 0
      resolveRpc(requestId: rid, value: [
        "cacheSize": diskBytes,
        "httpCacheSize": diskBytes,
        "codeCacheSize": 0,
        "serviceWorkerSize": 0,
        "indexedDbSize": 0,
        "localStorageSize": 0,
        "blobStorageSize": 0,
        "cachePath": cacheDir?.path ?? "Library/Caches",
      ])

    case "clearCoversCache", "clearHttpCache":
      guard let rid = requestId else { return }
      URLCache.shared.removeAllCachedResponses()
      let types: Set<String> = [WKWebsiteDataTypeDiskCache, WKWebsiteDataTypeMemoryCache]
      WKWebsiteDataStore.default().removeData(ofTypes: types, modifiedSince: .distantPast) {
        self.resolveRpc(requestId: rid, value: true)
      }

    case "clearAudioCache":
      guard let rid = requestId else { return }
      URLCache.shared.removeAllCachedResponses()
      resolveRpc(requestId: rid, value: true)

    // Local Tracks
    case "localTracksList":
      guard let rid = requestId else { return }
      resolveRpc(requestId: rid, value: MediaLibraryManager.shared.listLocalTracks())

    case "localTracksPick":
      guard let rid = requestId else { return }
      presentAudioPicker(requestId: rid)

    case "localTracksImport":
      guard let rid = requestId else { return }
      let paths = (body["paths"] as? [String]) ?? []
      let urls = paths.map { URL(fileURLWithPath: $0) }
      DispatchQueue.global(qos: .userInitiated).async {
        let res = MediaLibraryManager.shared.importLocalURLs(urls)
        self.resolveRpc(requestId: rid, value: res)
      }

    case "localTracksRemove":
      guard let rid = requestId else { return }
      let ids = (body["ids"] as? [String]) ?? []
      MediaLibraryManager.shared.removeLocalTracks(ids: ids)
      resolveRpc(requestId: rid, value: true)

    case "localTracksRemoveAll":
      guard let rid = requestId else { return }
      resolveRpc(requestId: rid, value: MediaLibraryManager.shared.removeAllLocalTracks())

    case "localTracksUsage":
      guard let rid = requestId else { return }
      resolveRpc(requestId: rid, value: MediaLibraryManager.shared.localUsage())

    // Saved Offline Tracks
    case "savedTracksList":
      guard let rid = requestId else { return }
      resolveRpc(requestId: rid, value: MediaLibraryManager.shared.listSavedTracks())

    case "savedTracksSave":
      guard let rid = requestId else { return }
      let meta = (body["meta"] as? [String: Any]) ?? [:]
      let mimeType = (body["mimeType"] as? String) ?? "audio/mp4"
      let audioBase64 = (body["audioBase64"] as? String) ?? ""
      let coverBase64 = body["coverBase64"] as? String
      let coverMimeType = body["coverMimeType"] as? String
      let lyricsState = body["lyricsState"] as? String
      let lyrics = body["lyrics"]
      DispatchQueue.global(qos: .userInitiated).async {
        let rec = MediaLibraryManager.shared.saveTrack(
          meta: meta,
          mimeType: mimeType,
          audioBase64: audioBase64,
          coverBase64: coverBase64,
          coverMimeType: coverMimeType,
          lyricsState: lyricsState,
          lyrics: lyrics
        )
        self.resolveRpc(requestId: rid, value: rec)
      }

    case "savedTracksRemove":
      guard let rid = requestId else { return }
      let trackIds = (body["trackIds"] as? [String]) ?? []
      resolveRpc(requestId: rid, value: MediaLibraryManager.shared.removeSavedTracks(trackIds: trackIds))

    case "savedTracksRemoveAll":
      guard let rid = requestId else { return }
      resolveRpc(requestId: rid, value: MediaLibraryManager.shared.removeAllSavedTracks())

    case "savedTracksUsage":
      guard let rid = requestId else { return }
      resolveRpc(requestId: rid, value: MediaLibraryManager.shared.savedUsage())

    case "savedTracksUsageOf":
      guard let rid = requestId else { return }
      let trackIds = (body["trackIds"] as? [String]) ?? []
      resolveRpc(requestId: rid, value: MediaLibraryManager.shared.savedUsageOf(trackIds: trackIds))

    case "savedTracksGetLyrics":
      guard let rid = requestId else { return }
      let trackId = (body["trackId"] as? String) ?? ""
      resolveRpc(requestId: rid, value: MediaLibraryManager.shared.getSavedLyrics(trackId: trackId))

    case "savedTracksSetLyrics":
      guard let rid = requestId else { return }
      let trackId = (body["trackId"] as? String) ?? ""
      let state = (body["state"] as? String) ?? "missing"
      let lyrics = body["lyrics"]
      resolveRpc(requestId: rid, value: MediaLibraryManager.shared.setSavedLyrics(trackId: trackId, state: state, lyrics: lyrics))

    // Native AVPlayer Audio Engine
    case "audioLoad":
      let url = (body["url"] as? String) ?? ""
      let loadId = (body["loadId"] as? NSNumber)?.intValue ?? 0
      nativeAudio.load(url: url, loadId: loadId)

    case "audioPlay":
      nativeAudio.play()

    case "audioPause":
      nativeAudio.pause()

    case "audioSeek":
      let seconds = (body["seconds"] as? NSNumber)?.doubleValue ?? 0
      nativeAudio.seek(seconds: seconds)

    case "audioSetVolume":
      let volume = (body["volume"] as? NSNumber)?.floatValue ?? 1.0
      nativeAudio.setVolume(volume)

    case "audioSetMuted":
      let muted = (body["muted"] as? Bool) ?? false
      nativeAudio.setMuted(muted)

    case "audioSetRate":
      let rate = (body["rate"] as? NSNumber)?.floatValue ?? 1.0
      let preservesPitch = (body["preservesPitch"] as? Bool) ?? true
      nativeAudio.setRate(rate, preservesPitch: preservesPitch)

    case "audioStop":
      nativeAudio.stop()

    // YouTube Worker
    case "youtubePlayerEval":
      guard let rid = requestId else { return }
      let script = (body["script"] as? String) ?? ""
      let env = (body["env"] as? [String: Any]) ?? [:]
      youtubeWorker.request(method: "player-eval", payload: ["script": script, "env": env], timeoutSeconds: 15) { result in
        switch result {
        case .success(let val): self.resolveRpc(requestId: rid, value: val)
        case .failure(let err): self.resolveRpc(requestId: rid, error: err.localizedDescription)
        }
      }

    case "youtubeMintPoToken":
      guard let rid = requestId else { return }
      let identifier = (body["identifier"] as? String) ?? ""
      youtubeWorker.request(method: "mint", payload: ["identifier": identifier], timeoutSeconds: 20) { result in
        switch result {
        case .success(let val): self.resolveRpc(requestId: rid, value: val)
        case .failure(let err): self.resolveRpc(requestId: rid, error: err.localizedDescription)
        }
      }

    case "youtubeTvSession":
      guard let rid = requestId else { return }
      youtubeWorker.request(method: "tv-session", payload: [:], timeoutSeconds: 25) { result in
        switch result {
        case .success(let val): self.resolveRpc(requestId: rid, value: val)
        case .failure(let err): self.resolveRpc(requestId: rid, error: err.localizedDescription)
        }
      }

    case "youtubeSolveN":
      guard let rid = requestId else { return }
      let playerId = (body["playerId"] as? String) ?? ""
      let values = (body["values"] as? [String]) ?? []
      youtubeWorker.request(method: "solve-n", payload: ["playerId": playerId, "values": values], timeoutSeconds: 30) { result in
        switch result {
        case .success(let val): self.resolveRpc(requestId: rid, value: val)
        case .failure(let err): self.resolveRpc(requestId: rid, error: err.localizedDescription)
        }
      }

    default:
      if let rid = requestId {
        resolveRpc(requestId: rid, error: "Unknown iOS bridge action: \(action)")
      }
    }
  }

  // MARK: - Document Picker (Local Audio Import)

  private func presentAudioPicker(requestId: String) {
    pendingFilePickerRequestId = requestId
    let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.audio], asCopy: false)
    picker.delegate = self
    picker.allowsMultipleSelection = true
    present(picker, animated: true)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let rid = pendingFilePickerRequestId else { return }
    pendingFilePickerRequestId = nil
    DispatchQueue.global(qos: .userInitiated).async {
      let res = MediaLibraryManager.shared.importLocalURLs(urls)
      self.resolveRpc(requestId: rid, value: res)
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    guard let rid = pendingFilePickerRequestId else { return }
    pendingFilePickerRequestId = nil
    resolveRpc(requestId: rid, value: nil)
  }

  // MARK: - Haptics & Disk Utilities

  private func triggerHaptic(style: String) {
    switch style {
    case "selection":
      let gen = UISelectionFeedbackGenerator()
      gen.selectionChanged()
    case "medium":
      let gen = UIImpactFeedbackGenerator(style: .medium)
      gen.impactOccurred()
    case "heavy":
      let gen = UIImpactFeedbackGenerator(style: .heavy)
      gen.impactOccurred()
    case "success":
      let gen = UINotificationFeedbackGenerator()
      gen.notificationOccurred(.success)
    case "error":
      let gen = UINotificationFeedbackGenerator()
      gen.notificationOccurred(.error)
    default:
      let gen = UIImpactFeedbackGenerator(style: .light)
      gen.impactOccurred()
    }
  }

  private static func directorySize(at url: URL) -> Int64 {
    var total: Int64 = 0
    let enumerator = FileManager.default.enumerator(
      at: url,
      includingPropertiesForKeys: [.fileSizeKey],
      options: [.skipsHiddenFiles]
    )
    while let fileUrl = enumerator?.nextObject() as? URL {
      if let size = try? fileUrl.resourceValues(forKeys: [.fileSizeKey]).fileSize {
        total += Int64(size)
      }
    }
    return total
  }
}
