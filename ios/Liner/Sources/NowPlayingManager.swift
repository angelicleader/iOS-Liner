import AVFoundation
import MediaPlayer
import UIKit

final class NowPlayingManager {
  typealias CommandHandler = (_ payload: [String: Any]) -> Void

  private let onCommand: CommandHandler
  private var lastArtworkUrl: String?
  private var cachedArtwork: MPMediaItemArtwork?
  private var artworkTask: URLSessionDataTask?
  private(set) var isActivelyPlaying = false

  init(onCommand: @escaping CommandHandler) {
    self.onCommand = onCommand
    setupRemoteCommands()
  }

  /// Configures AVAudioSession ONCE at launch (or after media services reset / interruption end).
  /// Never call this repeatedly during active WKWebView playback, and never run a competing
  /// AVAudioPlayer in the host process — doing so triggers AVAudioSessionInterruption in
  /// WebKit's GPU process and immediately pauses HTMLAudioElement playback.
  static func configurePlaybackAudioSession() {
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
      try session.setActive(true)
    } catch {
      NSLog("[Liner] AVAudioSession setup failed: %@", error.localizedDescription)
    }
  }

  private func setupRemoteCommands() {
    let center = MPRemoteCommandCenter.shared()

    center.playCommand.isEnabled = true
    center.playCommand.addTarget { [weak self] _ in
      self?.onCommand(["type": "play"])
      return .success
    }

    center.pauseCommand.isEnabled = true
    center.pauseCommand.addTarget { [weak self] _ in
      self?.onCommand(["type": "pause"])
      return .success
    }

    center.togglePlayPauseCommand.isEnabled = true
    center.togglePlayPauseCommand.addTarget { [weak self] _ in
      self?.onCommand(["type": "toggle"])
      return .success
    }

    center.nextTrackCommand.isEnabled = true
    center.nextTrackCommand.addTarget { [weak self] _ in
      self?.onCommand(["type": "next"])
      return .success
    }

    center.previousTrackCommand.isEnabled = true
    center.previousTrackCommand.addTarget { [weak self] _ in
      self?.onCommand(["type": "previous"])
      return .success
    }

    center.changePlaybackPositionCommand.isEnabled = true
    center.changePlaybackPositionCommand.addTarget { [weak self] event in
      guard let posEvent = event as? MPChangePlaybackPositionCommandEvent else {
        return .commandFailed
      }
      self?.onCommand(["type": "seek", "positionSec": posEvent.positionTime])
      return .success
    }

    center.skipForwardCommand.isEnabled = true
    center.skipForwardCommand.preferredIntervals = [15]
    center.skipForwardCommand.addTarget { [weak self] event in
      let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
      self?.onCommand(["type": "skipForward", "deltaSec": interval])
      return .success
    }

    center.skipBackwardCommand.isEnabled = true
    center.skipBackwardCommand.preferredIntervals = [15]
    center.skipBackwardCommand.addTarget { [weak self] event in
      let interval = (event as? MPSkipIntervalCommandEvent)?.interval ?? 15
      self?.onCommand(["type": "skipBackward", "deltaSec": interval])
      return .success
    }
  }

  func update(_ payload: [String: Any]?) {
    guard let payload = payload else {
      isActivelyPlaying = false
      MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
      MPNowPlayingInfoCenter.default().playbackState = .stopped
      lastArtworkUrl = nil
      cachedArtwork = nil
      return
    }

    let title = (payload["title"] as? String) ?? ""
    let artist = (payload["artist"] as? String) ?? ""
    let album = (payload["album"] as? String) ?? "Liner"
    let durationSec = (payload["durationSec"] as? NSNumber)?.doubleValue ?? 0
    let positionSec = (payload["positionSec"] as? NSNumber)?.doubleValue ?? 0
    let playbackRate = (payload["playbackRate"] as? NSNumber)?.doubleValue ?? 1.0
    let isPlaying = (payload["isPlaying"] as? Bool) ?? false
    let coverUrl = payload["coverUrl"] as? String

    isActivelyPlaying = isPlaying

    var info: [String: Any] = [
      MPMediaItemPropertyTitle: title,
      MPMediaItemPropertyArtist: artist,
      MPMediaItemPropertyAlbumTitle: album,
      MPMediaItemPropertyPlaybackDuration: durationSec,
      MPNowPlayingInfoPropertyElapsedPlaybackTime: positionSec,
      MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? playbackRate : 0.0,
      MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
    ]

    if let coverUrl = coverUrl, coverUrl == lastArtworkUrl, let cached = cachedArtwork {
      info[MPMediaItemPropertyArtwork] = cached
    }

    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    MPNowPlayingInfoCenter.default().playbackState = isPlaying ? .playing : .paused

    if let coverUrl = coverUrl, !coverUrl.isEmpty, coverUrl != lastArtworkUrl {
      lastArtworkUrl = coverUrl
      cachedArtwork = nil
      loadArtwork(from: coverUrl)
    }
  }

  private func loadArtwork(from urlString: String) {
    artworkTask?.cancel()
    guard let url = URL(string: urlString) else { return }

    let task = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
      guard let self = self,
            let data = data,
            let image = UIImage(data: data) else { return }
      let artwork = MPMediaItemArtwork(boundsSize: image.size) { _ in image }
      DispatchQueue.main.async {
        guard self.lastArtworkUrl == urlString else { return }
        self.cachedArtwork = artwork
        var current = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
        current[MPMediaItemPropertyArtwork] = artwork
        MPNowPlayingInfoCenter.default().nowPlayingInfo = current
      }
    }
    artworkTask = task
    task.resume()
  }
}
