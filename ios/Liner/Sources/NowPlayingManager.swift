import AVFoundation
import MediaPlayer
import UIKit

final class NowPlayingManager {
  typealias CommandHandler = (_ payload: [String: Any]) -> Void

  private let onCommand: CommandHandler
  private var lastArtworkUrl: String?
  private var cachedArtwork: MPMediaItemArtwork?
  private var artworkTask: URLSessionDataTask?

  private var keepAlivePlayer: AVAudioPlayer?
  private var stopKeepAliveWorkItem: DispatchWorkItem?
  private(set) var isActivelyPlaying = false

  init(onCommand: @escaping CommandHandler) {
    self.onCommand = onCommand
    setupRemoteCommands()
    prepareKeepAlivePlayer()
  }

  /// Ensures AVAudioSession is configured for long-form background music playback.
  static func activatePlaybackAudioSession() {
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(.playback, mode: .default, policy: .longFormAudio, options: [])
      try session.setActive(true)
    } catch {
      do {
        try session.setCategory(.playback, mode: .default, options: [])
        try session.setActive(true)
      } catch {
        NSLog("[Liner] AVAudioSession activation failed: %@", error.localizedDescription)
      }
    }
  }

  private func setupRemoteCommands() {
    let center = MPRemoteCommandCenter.shared()

    center.playCommand.isEnabled = true
    center.playCommand.addTarget { [weak self] _ in
      Self.activatePlaybackAudioSession()
      self?.startKeepAlive()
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
      Self.activatePlaybackAudioSession()
      self?.onCommand(["type": "toggle"])
      return .success
    }

    center.nextTrackCommand.isEnabled = true
    center.nextTrackCommand.addTarget { [weak self] _ in
      Self.activatePlaybackAudioSession()
      self?.startKeepAlive()
      self?.onCommand(["type": "next"])
      return .success
    }

    center.previousTrackCommand.isEnabled = true
    center.previousTrackCommand.addTarget { [weak self] _ in
      Self.activatePlaybackAudioSession()
      self?.startKeepAlive()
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

  /// Generates a 1-second 8kHz 16-bit mono digitally silent PCM WAV in memory.
  /// Anchors UIBackgroundModes:audio in the host process while music plays so iOS 16
  /// never suspends LocalHTTPServer (127.0.0.1:47821) or drops AVAudioSession on screen lock.
  private static func makeSilentWavData() -> Data {
    let sampleRate: UInt32 = 8000
    let channels: UInt16 = 1
    let bitsPerSample: UInt16 = 16
    let byteRate: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
    let blockAlign: UInt16 = channels * (bitsPerSample / 8)
    let dataSize: UInt32 = byteRate // 1.0 second of all-zero PCM samples
    let riffChunkSize: UInt32 = 36 + dataSize

    var data = Data(capacity: Int(44 + dataSize))
    func appendLE<T: FixedWidthInteger>(_ val: T) {
      var le = val.littleEndian
      withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }

    data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // "RIFF"
    appendLE(riffChunkSize)
    data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // "WAVE"
    data.append(contentsOf: [0x66, 0x6D, 0x74, 0x20]) // "fmt "
    appendLE(UInt32(16)) // PCM subchunk size
    appendLE(UInt16(1))  // AudioFormat = PCM
    appendLE(channels)
    appendLE(sampleRate)
    appendLE(byteRate)
    appendLE(blockAlign)
    appendLE(bitsPerSample)
    data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // "data"
    appendLE(dataSize)
    data.append(Data(count: Int(dataSize))) // true digital silence
    return data
  }

  private func prepareKeepAlivePlayer() {
    do {
      let player = try AVAudioPlayer(data: Self.makeSilentWavData(), fileTypeHint: AVFileType.wav.rawValue)
      player.numberOfLoops = -1
      player.volume = 0.01
      player.prepareToPlay()
      keepAlivePlayer = player
    } catch {
      NSLog("[Liner] Failed to prepare silent keepalive player: %@", error.localizedDescription)
    }
  }

  func startKeepAlive() {
    stopKeepAliveWorkItem?.cancel()
    stopKeepAliveWorkItem = nil
    Self.activatePlaybackAudioSession()
    if keepAlivePlayer == nil {
      prepareKeepAlivePlayer()
    }
    if let player = keepAlivePlayer, !player.isPlaying {
      player.play()
    }
  }

  private func scheduleStopKeepAlive(delaySec: TimeInterval = 10.0) {
    stopKeepAliveWorkItem?.cancel()
    let item = DispatchWorkItem { [weak self] in
      guard let self = self, !self.isActivelyPlaying else { return }
      self.keepAlivePlayer?.pause()
    }
    stopKeepAliveWorkItem = item
    DispatchQueue.main.asyncAfter(deadline: .now() + delaySec, execute: item)
  }

  func pauseKeepAliveForInterruption() {
    stopKeepAliveWorkItem?.cancel()
    stopKeepAliveWorkItem = nil
    keepAlivePlayer?.pause()
  }

  func resumeKeepAliveIfPlaying() {
    guard isActivelyPlaying else { return }
    startKeepAlive()
  }

  func handleMediaServicesReset() {
    keepAlivePlayer?.stop()
    keepAlivePlayer = nil
    Self.activatePlaybackAudioSession()
    prepareKeepAlivePlayer()
    if isActivelyPlaying {
      startKeepAlive()
    }
  }

  func update(_ payload: [String: Any]?) {
    guard let payload = payload else {
      isActivelyPlaying = false
      scheduleStopKeepAlive(delaySec: 4.0)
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
    if isPlaying {
      startKeepAlive()
    } else {
      // Grace window keeps the host audio assertion alive across track transitions
      scheduleStopKeepAlive(delaySec: 10.0)
    }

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
