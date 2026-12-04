import AVFoundation
import SafariServices
import UIKit
import UniformTypeIdentifiers
import WebKit

final class WebViewController: UIViewController,
  WKScriptMessageHandler,
  WKUIDelegate,
  WKNavigationDelegate,
  UIDocumentPickerDelegate
{
  private var webView: WKWebView!
  private var localServer: LocalHTTPServer!
  private var nowPlaying: NowPlayingManager!
  private let youtubeWorker = YoutubeWorkerController()

  private var pendingFilePickerRequestId: String?
  private var currentStatusBarStyle: UIStatusBarStyle = .lightContent
  private var pendingDeeplinks: [(type: String, id: String)] = []
  private var pageLoaded = false

  override var preferredStatusBarStyle: UIStatusBarStyle {
    currentStatusBarStyle
  }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black

    startLocalServer()
    setupNowPlaying()
    setupAudioSessionObservers()
    setupWebView()
    loadApp()
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
    localServer?.stop()
  }

  // MARK: - Boot

  private func startLocalServer() {
    let wwwUrl = Bundle.main.resourceURL?.appendingPathComponent("www", isDirectory: true)
      ?? Bundle.main.bundleURL.appendingPathComponent("www", isDirectory: true)
    localServer = LocalHTTPServer(wwwRoot: wwwUrl)
    do {
      try localServer.start(preferredPort: 47821)
    } catch {
      NSLog("[Liner] Failed to start localhost server: %@", error.localizedDescription)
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
  }

  @objc private func handleAudioInterruption(_ notification: Notification) {
    guard let info = notification.userInfo,
          let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }

    if type == .began {
      dispatchRemoteCommand(["type": "pause"])
    } else if type == .ended {
      let optVal = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
      let opts = AVAudioSession.InterruptionOptions(rawValue: optVal)
      if opts.contains(.shouldResume) {
        try? AVAudioSession.sharedInstance().setActive(true)
        dispatchRemoteCommand(["type": "play"])
      }
    }
  }

  @objc private func handleRouteChange(_ notification: Notification) {
    guard let info = notification.userInfo,
          let reasonVal = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
          let reason = AVAudioSession.RouteChangeReason(rawValue: reasonVal) else { return }
    if reason == .oldDeviceUnavailable {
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

    webView = WKWebView(frame: view.bounds, configuration: config)
    webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    webView.backgroundColor = .black
    webView.isOpaque = true
    webView.scrollView.backgroundColor = .black
    webView.scrollView.bounces = false
    webView.scrollView.contentInsetAdjustmentBehavior = .never
    webView.uiDelegate = self
    webView.navigationDelegate = self
    if #available(iOS 16.4, *) {
      webView.isInspectable = true
    }

    view.addSubview(webView)
  }

  private func loadApp() {
    guard let url = URL(string: "http://127.0.0.1:\(localServer.port)/") else { return }
    webView.load(URLRequest(url: url))
  }

  // MARK: - Foreground / Deeplinks / Remote Commands

  func notifyForeground() {
    webView?.evaluateJavaScript("window.dispatchEvent(new Event('focus'));", completionHandler: nil)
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
      let safari = SFSafariViewController(url: url)
      safari.preferredControlTintColor = UIColor(red: 0.86, green: 0.96, blue: 0.79, alpha: 1.0)
      safari.dismissButtonStyle = .close
      self.present(safari, animated: true, completion: nil)
    }
  }

  // MARK: - WKScriptMessageHandler (`linerIos`)

  func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
    guard let body = message.body as? [String: Any],
          let action = body["action"] as? String else { return }
    let requestId = body["requestId"] as? String

    switch action {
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

    // YouTube Worker
    case "youtubePlayerEval":
      guard let rid = requestId else { return }
      let script = (body["script"] as? String) ?? ""
      let env = (body["env"] as? [String: Any]) ?? [:]
      youtubeWorker.evalPlayer(script: script, env: env) { result in
        switch result {
        case .success(let dict): self.resolveRpc(requestId: rid, value: dict)
        case .failure(let err): self.resolveRpc(requestId: rid, error: err.localizedDescription)
        }
      }

    case "youtubeMintPoToken", "youtubeTvSession", "youtubeSolveN":
      guard let rid = requestId else { return }
      resolveRpc(requestId: rid, error: "YouTube BotGuard worker not active on iOS; falling back to primary stream")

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
