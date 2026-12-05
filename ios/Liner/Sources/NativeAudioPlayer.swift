import AVFoundation
import Foundation
import UIKit

/// Native host-process AVPlayer engine for iOS.
/// Owns hardware volume (0.0...1.0), playback speed/pitch, background/lock-screen
/// audio continuity, and direct authenticated streaming without WKWebView GPU-process suspension.
final class NativeAudioPlayer {
  typealias EventHandler = (_ payload: [String: Any]) -> Void

  private let onEvent: EventHandler
  private let player: AVPlayer

  private var currentLoadId = 0
  private var currentItem: AVPlayerItem?
  private var itemObservations: [NSKeyValueObservation] = []
  private var playerObservations: [NSKeyValueObservation] = []
  private var endObserver: NSObjectProtocol?
  private var failedObserver: NSObjectProtocol?
  private var stalledObserver: NSObjectProtocol?
  private var errorLogObserver: NSObjectProtocol?
  private let diagnostics = PlaybackDiagnostics.shared
  private var timeObserverToken: Any?

  private var desiredVolume: Float = 1.0
  private var isMuted = false
  private var desiredRate: Float = 1.0
  private var preservesPitch = true
  private var shouldPlay = false
  private var interruptedLoadId: Int?
  private var pendingSeekSec: Double?
  private var readyEmittedForLoad = false
  private var isSeeking = false
  private var endedEmittedForLoad = false
  private var bgTaskId: UIBackgroundTaskIdentifier = .invalid

  init(onEvent: @escaping EventHandler) {
    self.onEvent = onEvent
    self.player = AVPlayer()
    self.player.actionAtItemEnd = .pause
    self.player.allowsExternalPlayback = true
    self.player.audiovisualBackgroundPlaybackPolicy = .continuesIfPossible
    setupPlayerObservers()
  }

  deinit {
    if let token = timeObserverToken {
      player.removeTimeObserver(token)
      timeObserverToken = nil
    }
    playerObservations.removeAll()
    teardownItemObservers()
    endBackgroundTransitionTask()
  }

  // MARK: - Audio Session & Background Task

  private func beginBackgroundTransitionTask() {
    guard bgTaskId == .invalid else { return }
    bgTaskId = UIApplication.shared.beginBackgroundTask(withName: "LinerNativeAudioTransition") { [weak self] in
      self?.diagnostics.record("bg", "native audio background task expired")
      self?.endBackgroundTransitionTask()
    }
  }

  private func endBackgroundTransitionTask() {
    guard bgTaskId != .invalid else { return }
    let taskId = bgTaskId
    bgTaskId = .invalid
    UIApplication.shared.endBackgroundTask(taskId)
  }

  // MARK: - Control API (Main Queue)

  func load(url rawUrl: String, loadId: Int) {
    DispatchQueue.main.async {
      self.interruptedLoadId = nil
      self.currentLoadId = loadId
      self.readyEmittedForLoad = false
      self.endedEmittedForLoad = false
      self.pendingSeekSec = nil
      self.isSeeking = false
      self.shouldPlay = false

      if UIApplication.shared.applicationState != .active {
        self.beginBackgroundTransitionTask()
      }

      self.teardownItemObservers()
      self.player.pause()
      let described = URL(string: rawUrl).map { PlaybackDiagnostics.describe(url: $0) } ?? "[invalid]"
      self.diagnostics.record("cmd", "load #\(loadId) \(described) app=\(PlaybackDiagnostics.appState)")

      guard !rawUrl.isEmpty else {
        self.currentItem = nil
        self.player.replaceCurrentItem(with: nil)
        return
      }

      guard let asset = self.resolveAsset(for: rawUrl) else {
        self.diagnostics.record("error", "load #\(loadId) has an invalid audio URL")
        self.endBackgroundTransitionTask()
        self.emitError(loadId: loadId, message: "Invalid audio URL")
        return
      }

      let item = AVPlayerItem(asset: asset)
      item.audioTimePitchAlgorithm = self.preservesPitch ? .timeDomain : .varispeed
      self.currentItem = item
      self.attachItemObservers(item, loadId: loadId)

      self.player.volume = self.isMuted ? 0.0 : self.desiredVolume
      self.player.isMuted = self.isMuted
      self.player.replaceCurrentItem(with: item)
    }
  }

  func play() {
    DispatchQueue.main.async {
      self.diagnostics.record("cmd", "play #\(self.currentLoadId) app=\(PlaybackDiagnostics.appState) status=\(self.timeControlName)")
      if self.shouldPlay && self.player.timeControlStatus == .playing { return }
      self.shouldPlay = true
      do {
        try AVAudioSession.sharedInstance().setActive(true)
      } catch {
        self.diagnostics.record("error", "audio session activation failed: \(error.localizedDescription)")
        self.shouldPlay = false
        self.emitError(loadId: self.currentLoadId, message: error.localizedDescription)
        return
      }
      self.player.volume = self.isMuted ? 0.0 : self.desiredVolume
      self.player.isMuted = self.isMuted

      guard let item = self.currentItem else { return }
      if item.status == .readyToPlay {
        if let seekSec = self.pendingSeekSec {
          self.pendingSeekSec = nil
          self.performSeek(seconds: seekSec, loadId: self.currentLoadId, thenPlay: true)
        } else {
          self.player.rate = self.desiredRate
        }
      }
    }
  }

  func pause() {
    DispatchQueue.main.async {
      self.diagnostics.record("cmd", "pause #\(self.currentLoadId) app=\(PlaybackDiagnostics.appState)")
      self.interruptedLoadId = nil
      self.shouldPlay = false
      self.player.pause()
      self.endBackgroundTransitionTask()
      self.emitStateEvent("pause", loadId: self.currentLoadId)
    }
  }

  func seek(seconds: Double) {
    DispatchQueue.main.async {
      let target = max(0.0, seconds.isFinite ? seconds : 0.0)
      self.diagnostics.record("cmd", "seek #\(self.currentLoadId) to \(String(format: "%.1f", target))s app=\(PlaybackDiagnostics.appState)")
      guard let item = self.currentItem, item.status == .readyToPlay else {
        self.pendingSeekSec = target
        return
      }
      self.performSeek(seconds: target, loadId: self.currentLoadId, thenPlay: self.shouldPlay)
    }
  }

  func setVolume(_ value: Float) {
    DispatchQueue.main.async {
      let clamped = max(0.0, min(1.0, value.isFinite ? value : 1.0))
      self.desiredVolume = clamped
      self.player.volume = self.isMuted ? 0.0 : clamped
    }
  }

  func setMuted(_ muted: Bool) {
    DispatchQueue.main.async {
      self.isMuted = muted
      self.player.isMuted = muted
      self.player.volume = muted ? 0.0 : self.desiredVolume
    }
  }

  func setRate(_ rate: Float, preservesPitch: Bool) {
    DispatchQueue.main.async {
      let clamped = max(0.25, min(4.0, rate.isFinite && rate > 0 ? rate : 1.0))
      guard clamped != self.desiredRate || preservesPitch != self.preservesPitch else { return }
      self.diagnostics.record("cmd", "rate \(clamped) pitch=\(preservesPitch) app=\(PlaybackDiagnostics.appState)")
      self.desiredRate = clamped
      self.preservesPitch = preservesPitch
      let algorithm: AVAudioTimePitchAlgorithm = preservesPitch ? .timeDomain : .varispeed
      if self.currentItem?.audioTimePitchAlgorithm != algorithm {
        self.currentItem?.audioTimePitchAlgorithm = algorithm
      }
      if self.shouldPlay && self.player.timeControlStatus == .playing {
        self.player.rate = clamped
      }
    }
  }

  func stop() {
    DispatchQueue.main.async {
      self.diagnostics.record("cmd", "stop app=\(PlaybackDiagnostics.appState)")
      self.currentLoadId += 1
      self.shouldPlay = false
      self.pendingSeekSec = nil
      self.readyEmittedForLoad = false
      self.endedEmittedForLoad = false
      self.player.pause()
      self.teardownItemObservers()
      self.currentItem = nil
      self.player.replaceCurrentItem(with: nil)
      self.endBackgroundTransitionTask()
    }
  }

  func handleInterruptionBegan() {
    DispatchQueue.main.async {
      self.diagnostics.record("session", "interruption began while \(self.shouldPlay ? "playing" : "paused")")
      if self.shouldPlay { self.interruptedLoadId = self.currentLoadId }
      self.shouldPlay = false
      self.player.pause()
      self.endBackgroundTransitionTask()
    }
  }

  func handleInterruptionEnded(shouldResume: Bool) {
    DispatchQueue.main.async {
      let resume = shouldResume && self.interruptedLoadId == self.currentLoadId
      self.diagnostics.record("session", "interruption ended shouldResume=\(shouldResume) resuming=\(resume)")
      self.interruptedLoadId = nil
      if resume {
        do {
          try AVAudioSession.sharedInstance().setActive(true)
        } catch {
          NSLog("[Liner] AVAudioSession resume failed: %@", error.localizedDescription)
          self.diagnostics.record("error", "audio session resume failed: \(error.localizedDescription)")
          return
        }
        self.shouldPlay = true
        self.player.rate = self.desiredRate
      }
    }
  }

  // MARK: - Asset & Header Resolution

  private func resolveAsset(for rawUrl: String) -> AVURLAsset? {
    if rawUrl.hasPrefix("liner-local://") {
      let subPath = String(rawUrl.dropFirst("liner-local://".count))
      if let resolved = MediaLibraryManager.shared.resolveLocalMediaURL(path: subPath) {
        return AVURLAsset(url: resolved.url)
      }
      return nil
    }

    guard let parsed = URL(string: rawUrl) else { return nil }

    if parsed.isFileURL {
      return AVURLAsset(url: parsed)
    }

    if parsed.host == "127.0.0.1" || parsed.host == "localhost" {
      if parsed.path.hasPrefix("/__liner_local/") {
        let subPath = String(parsed.path.dropFirst("/__liner_local/".count))
        if let resolved = MediaLibraryManager.shared.resolveLocalMediaURL(path: subPath) {
          return AVURLAsset(url: resolved.url)
        }
        return nil
      }
      if parsed.path == "/__liner_proxy",
         let components = URLComponents(url: parsed, resolvingAgainstBaseURL: false),
         let targetParam = components.queryItems?.first(where: { $0.name == "url" })?.value,
         let upstreamUrl = URL(string: targetParam) {
        return makeRemoteAsset(url: upstreamUrl)
      }
    }

    return makeRemoteAsset(url: parsed)
  }

  private func makeRemoteAsset(url: URL) -> AVURLAsset {
    var headers: [String: String] = [
      "User-Agent": LocalHTTPServer.linerDesktopUserAgent,
    ]
    let host = url.host?.lowercased() ?? ""
    if host == "youtube.com" || host.hasSuffix(".youtube.com") || host == "googlevideo.com" || host.hasSuffix(".googlevideo.com") {
      let origin = url.absoluteString.contains("://www.youtube.com/")
        ? "https://www.youtube.com"
        : "https://music.youtube.com"
      headers["Origin"] = origin
      headers["Referer"] = "\(origin)/"
    } else if host == "soundcloud.com" || host.hasSuffix(".soundcloud.com") || host.hasSuffix(".sndcdn.com") {
      headers["Origin"] = "https://soundcloud.com"
      headers["Referer"] = "https://soundcloud.com/"
    }
    return AVURLAsset(url: url, options: ["AVURLAssetHTTPHeaderFieldsKey": headers])
  }

  // MARK: - Observers & State Emission

  private func setupPlayerObservers() {
    let tcObs = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
      DispatchQueue.main.async {
        guard let self = self, self.currentItem != nil else { return }
        let reason = self.player.reasonForWaitingToPlay?.rawValue ?? "none"
        self.diagnostics.record("player", "#\(self.currentLoadId) \(self.timeControlName) reason=\(reason) app=\(PlaybackDiagnostics.appState)")
        switch self.player.timeControlStatus {
        case .playing:
          self.endBackgroundTransitionTask()
          self.emitStateEvent("playing", loadId: self.currentLoadId)
        case .waitingToPlayAtSpecifiedRate:
          if self.shouldPlay && self.readyEmittedForLoad {
            self.emitStateEvent("waiting", loadId: self.currentLoadId)
          }
        case .paused:
          if !self.isSeeking && !self.shouldPlay && self.readyEmittedForLoad {
            self.emitStateEvent("pause", loadId: self.currentLoadId)
          }
        @unknown default:
          break
        }
      }
    }
    playerObservations = [tcObs]

    let interval = CMTime(seconds: 0.25, preferredTimescale: 600)
    timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] _ in
      guard let self = self, self.currentItem != nil else { return }
      if UIApplication.shared.applicationState == .active {
        self.emitStateEvent("timeupdate", loadId: self.currentLoadId)
      }
    }
  }

  private func teardownItemObservers() {
    itemObservations.removeAll()
    if let obs = endObserver {
      NotificationCenter.default.removeObserver(obs)
      endObserver = nil
    }
    if let obs = failedObserver {
      NotificationCenter.default.removeObserver(obs)
      failedObserver = nil
    }
    for obs in [stalledObserver, errorLogObserver].compactMap({ $0 }) {
      NotificationCenter.default.removeObserver(obs)
    }
    stalledObserver = nil
    errorLogObserver = nil
  }

  private var timeControlName: String {
    switch player.timeControlStatus {
    case .playing: return "playing"
    case .paused: return "paused"
    case .waitingToPlayAtSpecifiedRate: return "waiting"
    @unknown default: return "unknown"
    }
  }

  private func attachItemObservers(_ item: AVPlayerItem, loadId: Int) {
    let statusObs = item.observe(\.status, options: [.new]) { [weak self, weak item] _, _ in
      DispatchQueue.main.async {
        guard let self = self,
              let item = item,
              self.currentLoadId == loadId,
              self.currentItem === item else { return }

        switch item.status {
        case .readyToPlay:
          guard !self.readyEmittedForLoad else { return }
          self.readyEmittedForLoad = true
          let seconds = CMTimeGetSeconds(item.duration)
          self.diagnostics.record("item", "#\(loadId) ready duration=\(seconds.isFinite ? String(format: "%.1f", seconds) : "?")s")
          if let seekSec = self.pendingSeekSec {
            self.pendingSeekSec = nil
            self.performSeek(seconds: seekSec, loadId: loadId, thenPlay: self.shouldPlay)
          } else if self.shouldPlay {
            self.player.rate = self.desiredRate
          }
          self.emitStateEvent("loadedmetadata", loadId: loadId)
          self.emitStateEvent("durationchange", loadId: loadId)
          self.emitStateEvent("canplay", loadId: loadId)

        case .failed:
          self.diagnostics.record("error", "#\(loadId) item failed: \(self.errorDescription(item.error, item: item)) | \(PlaybackDiagnostics.accessSummary(item))")
          self.endBackgroundTransitionTask()
          self.shouldPlay = false
          self.emitError(loadId: loadId, message: self.errorDescription(item.error, item: item))

        case .unknown:
          break
        @unknown default:
          break
        }
      }
    }

    let durationObs = item.observe(\.duration, options: [.new]) { [weak self, weak item] _, _ in
      DispatchQueue.main.async {
        guard let self = self,
              let item = item,
              self.currentLoadId == loadId,
              self.currentItem === item,
              item.status == .readyToPlay else { return }
        self.emitStateEvent("durationchange", loadId: loadId)
      }
    }

    itemObservations = [statusObs, durationObs]

    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self, weak item] _ in
      guard let self = self,
            let item = item,
            self.currentLoadId == loadId,
            self.currentItem === item else { return }
      self.diagnostics.record("item", "#\(loadId) ended | \(PlaybackDiagnostics.accessSummary(item))")
      self.shouldPlay = false
      self.endedEmittedForLoad = true
      // Keep app awake for up to 30s so JS can resolve & start the next track while locked
      self.beginBackgroundTransitionTask()
      self.emitStateEvent("ended", loadId: loadId)
    }

    failedObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemFailedToPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self, weak item] note in
      guard let self = self,
            let item = item,
            self.currentLoadId == loadId,
            self.currentItem === item else { return }
      self.endBackgroundTransitionTask()
      self.shouldPlay = false
      let err = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error
      let message = self.errorDescription(err, item: item)
      self.diagnostics.record("error", "#\(loadId) failed to play to end: \(message) | \(PlaybackDiagnostics.accessSummary(item))")
      self.emitError(loadId: loadId, message: message)
    }

    stalledObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemPlaybackStalled,
      object: item,
      queue: .main
    ) { [weak self, weak item] _ in
      guard let self = self, self.currentLoadId == loadId else { return }
      self.diagnostics.record("item", "#\(loadId) stalled app=\(PlaybackDiagnostics.appState) | \(PlaybackDiagnostics.accessSummary(item))")
    }

    errorLogObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemNewErrorLogEntry,
      object: item,
      queue: .main
    ) { [weak self, weak item] _ in
      guard let self = self, self.currentLoadId == loadId else { return }
      self.diagnostics.record("item", "#\(loadId) error log: \(PlaybackDiagnostics.errorLogSummary(item, last: 1))")
    }
  }

  private func performSeek(seconds: Double, loadId: Int, thenPlay: Bool) {
    guard let item = currentItem, currentLoadId == loadId else { return }
    item.cancelPendingSeeks()
    isSeeking = true
    let cmTime = CMTime(seconds: max(0.0, seconds), preferredTimescale: 1000)
    item.seek(to: cmTime, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] finished in
      DispatchQueue.main.async {
        guard let self = self, self.currentLoadId == loadId else { return }
        self.isSeeking = false
        if finished {
          self.endedEmittedForLoad = false
          self.emitStateEvent("seeked", loadId: loadId)
          self.emitStateEvent("timeupdate", loadId: loadId)
          if thenPlay && self.shouldPlay && self.player.timeControlStatus != .playing {
            self.player.rate = self.desiredRate
          }
        }
      }
    }
  }

  private func snapshot(loadId: Int) -> [String: Any] {
    guard let item = currentItem, currentLoadId == loadId else {
      return [
        "loadId": loadId,
        "currentTime": 0.0,
        "duration": NSNull(),
        "bufferedEnd": 0.0,
        "rate": Double(desiredRate),
        "readyState": 0,
        "paused": true,
        "ended": false,
      ]
    }
    let rawTime = CMTimeGetSeconds(player.currentTime())
    let currentTime = rawTime.isFinite && rawTime >= 0 ? rawTime : 0.0
    let rawDur = CMTimeGetSeconds(item.duration)
    let durationVal: Any = rawDur.isFinite && rawDur > 0 ? rawDur : NSNull()
    var bufferedEnd = 0.0
    if let lastRange = item.loadedTimeRanges.last?.timeRangeValue {
      let end = CMTimeGetSeconds(CMTimeRangeGetEnd(lastRange))
      if end.isFinite && end > 0 { bufferedEnd = end }
    }
    let readyState: Int
    if item.status == .readyToPlay {
      readyState = player.timeControlStatus == .waitingToPlayAtSpecifiedRate ? 2 : 4
    } else {
      readyState = 0
    }
    let isPlaying = player.timeControlStatus == .playing
    return [
      "loadId": loadId,
      "currentTime": endedEmittedForLoad && rawDur.isFinite ? rawDur : currentTime,
      "duration": durationVal,
      "bufferedEnd": bufferedEnd,
      "rate": Double(desiredRate),
      "readyState": readyState,
      "paused": !isPlaying && !shouldPlay,
      "ended": endedEmittedForLoad,
    ]
  }

  private func emitStateEvent(_ type: String, loadId: Int) {
    var payload = snapshot(loadId: loadId)
    payload["type"] = type
    onEvent(payload)
  }

  private func errorDescription(_ error: Error?, item: AVPlayerItem) -> String {
    var parts: [String] = []
    var current = error as NSError?
    for _ in 0..<5 {
      guard let value = current else { break }
      parts.append("\(value.domain) \(value.code): \(value.localizedDescription)")
      current = value.userInfo[NSUnderlyingErrorKey] as? NSError
    }
    for event in item.errorLog()?.events.suffix(3) ?? [] {
      parts.append("\(event.errorDomain) \(event.errorStatusCode)")
    }
    return parts.isEmpty ? "AVPlayer failed to play audio" : parts.joined(separator: "; ")
  }

  private func emitError(loadId: Int, message: String) {
    var payload = snapshot(loadId: loadId)
    payload["type"] = "error"
    payload["code"] = 4
    payload["message"] = message
    onEvent(payload)
  }
}
