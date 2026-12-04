import AVFoundation
import Foundation

final class MediaLibraryManager {
  static let shared = MediaLibraryManager()

  private let queue = DispatchQueue(label: "com.hkamori.liner.medialibrary", qos: .userInitiated)
  private let localDir: URL
  private let savedDir: URL
  private let localIndexUrl: URL
  private let savedIndexUrl: URL

  private var localRecords: [[String: Any]] = []
  private var savedRecords: [[String: Any]] = []

  private init() {
    let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    let root = appSupport.appendingPathComponent("Liner", isDirectory: true)
    self.localDir = root.appendingPathComponent("local-tracks", isDirectory: true)
    self.savedDir = root.appendingPathComponent("saved-tracks", isDirectory: true)
    self.localIndexUrl = localDir.appendingPathComponent("index.json")
    self.savedIndexUrl = savedDir.appendingPathComponent("index.json")

    try? FileManager.default.createDirectory(at: localDir, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: savedDir, withIntermediateDirectories: true)

    self.localRecords = Self.readIndex(from: localIndexUrl)
    self.savedRecords = Self.readIndex(from: savedIndexUrl)
  }

  private static func readIndex(from url: URL) -> [[String: Any]] {
    guard let data = try? Data(contentsOf: url),
          let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
      return []
    }
    return arr
  }

  private func writeIndex(_ records: [[String: Any]], to url: URL) {
    guard let data = try? JSONSerialization.data(withJSONObject: records, options: []) else { return }
    try? data.write(to: url, options: .atomic)
  }

  // MARK: - Local Protocol Resolution (/__liner_local/...)

  func resolveLocalMediaURL(path: String) -> (url: URL, mimeType: String)? {
    // Expected paths:
    //   audio/<id>
    //   cover/<id>
    //   saved-audio/<key>
    //   saved-cover/<key>
    let clean = path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let parts = clean.split(separator: "/", maxSplits: 1).map(String.init)
    guard parts.count == 2 else { return nil }
    let kind = parts[0]
    let id = parts[1].removingPercentEncoding ?? parts[1]

    return queue.sync {
      switch kind {
      case "audio":
        guard let rec = localRecords.first(where: { ($0["id"] as? String) == id }),
              let file = rec["audioFile"] as? String else { return nil }
        let url = localDir.appendingPathComponent(file)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (url, (rec["mimeType"] as? String) ?? "audio/mpeg")

      case "cover":
        guard let rec = localRecords.first(where: { ($0["id"] as? String) == id }),
              let file = rec["coverFile"] as? String else { return nil }
        let url = localDir.appendingPathComponent(file)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (url, file.hasSuffix(".png") ? "image/png" : "image/jpeg")

      case "saved-audio":
        guard let rec = savedRecords.first(where: { ($0["key"] as? String) == id }),
              let file = rec["audioFile"] as? String else { return nil }
        let url = savedDir.appendingPathComponent(file)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (url, (rec["mimeType"] as? String) ?? "audio/mp4")

      case "saved-cover":
        guard let rec = savedRecords.first(where: { ($0["key"] as? String) == id }),
              let file = rec["coverFile"] as? String else { return nil }
        let url = savedDir.appendingPathComponent(file)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return (url, file.hasSuffix(".png") ? "image/png" : "image/jpeg")

      default:
        return nil
      }
    }
  }

  // MARK: - Local Tracks

  func listLocalTracks() -> [[String: Any]] {
    queue.sync { localRecords }
  }

  func importLocalURLs(_ urls: [URL]) -> [String: Any] {
    var added: [[String: Any]] = []
    var duplicates = 0
    var failed: [String] = []

    for sourceUrl in urls {
      let accessed = sourceUrl.startAccessingSecurityScopedResource()
      defer { if accessed { sourceUrl.stopAccessingSecurityScopedResource() } }

      let fileName = sourceUrl.lastPathComponent
      let ext = sourceUrl.pathExtension.lowercased()
      let id = UUID().uuidString.lowercased()
      let destAudioFile = "\(id).\(ext.isEmpty ? "mp3" : ext)"
      let destAudioUrl = localDir.appendingPathComponent(destAudioFile)

      do {
        let alreadyExists = queue.sync {
          localRecords.contains { ($0["fileName"] as? String) == fileName }
        }
        if alreadyExists {
          duplicates += 1
          continue
        }

        try FileManager.default.copyItem(at: sourceUrl, to: destAudioUrl)
        let attrs = try FileManager.default.attributesOfItem(atPath: destAudioUrl.path)
        let byteSize = (attrs[.size] as? NSNumber)?.int64Value ?? 0

        let asset = AVURLAsset(url: destAudioUrl)
        let durationSec = CMTimeGetSeconds(asset.duration)
        let durationMs = durationSec.isFinite && durationSec > 0 ? Int(durationSec * 1000) : 0

        var title = sourceUrl.deletingPathExtension().lastPathComponent
        var artist = "Unknown Artist"
        var album: String? = nil
        var coverFile: String? = nil

        for item in asset.commonMetadata {
          guard let key = item.commonKey else { continue }
          switch key {
          case .commonKeyTitle:
            if let s = item.stringValue, !s.isEmpty { title = s }
          case .commonKeyArtist:
            if let s = item.stringValue, !s.isEmpty { artist = s }
          case .commonKeyAlbumName:
            if let s = item.stringValue, !s.isEmpty { album = s }
          case .commonKeyArtwork:
            if let imgData = item.dataValue, !imgData.isEmpty {
              let cName = "\(id)_cover.jpg"
              try? imgData.write(to: localDir.appendingPathComponent(cName), options: .atomic)
              coverFile = cName
            }
          default:
            break
          }
        }

        var record: [String: Any] = [
          "id": id,
          "title": title,
          "artist": artist,
          "durationMs": durationMs,
          "fileName": fileName,
          "audioFile": destAudioFile,
          "mimeType": Self.mimeType(forExtension: ext),
          "byteSize": byteSize,
          "addedAt": Int(Date().timeIntervalSince1970 * 1000),
        ]
        if let album = album { record["album"] = album }
        if let coverFile = coverFile { record["coverFile"] = coverFile }

        queue.sync {
          localRecords.append(record)
          writeIndex(localRecords, to: localIndexUrl)
        }
        added.append(record)
      } catch {
        try? FileManager.default.removeItem(at: destAudioUrl)
        failed.append(fileName)
      }
    }

    return ["added": added, "duplicates": duplicates, "failed": failed]
  }

  func removeLocalTracks(ids: [String]) {
    let idSet = Set(ids)
    queue.sync {
      var remaining: [[String: Any]] = []
      for rec in localRecords {
        if let id = rec["id"] as? String, idSet.contains(id) {
          if let audioFile = rec["audioFile"] as? String {
            try? FileManager.default.removeItem(at: localDir.appendingPathComponent(audioFile))
          }
          if let coverFile = rec["coverFile"] as? String {
            try? FileManager.default.removeItem(at: localDir.appendingPathComponent(coverFile))
          }
        } else {
          remaining.append(rec)
        }
      }
      localRecords = remaining
      writeIndex(localRecords, to: localIndexUrl)
    }
  }

  func removeAllLocalTracks() -> Int {
    queue.sync {
      let count = localRecords.count
      for rec in localRecords {
        if let audioFile = rec["audioFile"] as? String {
          try? FileManager.default.removeItem(at: localDir.appendingPathComponent(audioFile))
        }
        if let coverFile = rec["coverFile"] as? String {
          try? FileManager.default.removeItem(at: localDir.appendingPathComponent(coverFile))
        }
      }
      localRecords = []
      writeIndex(localRecords, to: localIndexUrl)
      return count
    }
  }

  func localUsage() -> [String: Any] {
    queue.sync {
      let bytes = localRecords.reduce(Int64(0)) { $0 + (($1["byteSize"] as? NSNumber)?.int64Value ?? 0) }
      return ["count": localRecords.count, "bytes": bytes]
    }
  }

  // MARK: - Saved Offline Tracks

  func listSavedTracks() -> [[String: Any]] {
    queue.sync { savedRecords }
  }

  func saveTrack(
    meta: [String: Any],
    mimeType: String,
    audioBase64: String,
    coverBase64: String?,
    coverMimeType: String?,
    lyricsState: String?,
    lyrics: Any?
  ) -> [String: Any]? {
    guard let trackId = meta["trackId"] as? String, !trackId.isEmpty,
          let audioData = Data(base64Encoded: audioBase64) else {
      return nil
    }

    let safeKey = Self.safeKey(for: trackId)
    let ext = Self.fileExtension(forMimeType: mimeType)
    let audioFile = "\(safeKey).\(ext)"
    let audioUrl = savedDir.appendingPathComponent(audioFile)

    do {
      try audioData.write(to: audioUrl, options: .atomic)
    } catch {
      return nil
    }

    var totalBytes = Int64(audioData.count)
    var coverFile: String? = nil
    if let coverB64 = coverBase64, let coverData = Data(base64Encoded: coverB64), !coverData.isEmpty {
      let cExt = (coverMimeType ?? "").contains("png") ? "png" : "jpg"
      let cName = "\(safeKey)_cover.\(cExt)"
      try? coverData.write(to: savedDir.appendingPathComponent(cName), options: .atomic)
      coverFile = cName
      totalBytes += Int64(coverData.count)
    }

    if let lyrics = lyrics, !(lyrics is NSNull),
       let lyricsData = try? JSONSerialization.data(withJSONObject: lyrics, options: []) {
      try? lyricsData.write(to: savedDir.appendingPathComponent("\(safeKey)_lyrics.json"), options: .atomic)
    }

    var record = meta
    record["key"] = safeKey
    record["audioFile"] = audioFile
    record["mimeType"] = mimeType
    record["byteSize"] = totalBytes
    record["savedAt"] = Int(Date().timeIntervalSince1970 * 1000)
    if let coverFile = coverFile { record["coverFile"] = coverFile }
    if let lyricsState = lyricsState { record["lyrics"] = lyricsState }

    queue.sync {
      savedRecords.removeAll { ($0["trackId"] as? String) == trackId }
      savedRecords.append(record)
      writeIndex(savedRecords, to: savedIndexUrl)
    }

    return record
  }

  func removeSavedTracks(trackIds: [String]) -> Int {
    let idSet = Set(trackIds)
    return queue.sync {
      var removed = 0
      var remaining: [[String: Any]] = []
      for rec in savedRecords {
        if let tid = rec["trackId"] as? String, idSet.contains(tid) {
          deleteSavedFiles(for: rec)
          removed += 1
        } else {
          remaining.append(rec)
        }
      }
      savedRecords = remaining
      writeIndex(savedRecords, to: savedIndexUrl)
      return removed
    }
  }

  func removeAllSavedTracks() -> Int {
    queue.sync {
      let count = savedRecords.count
      for rec in savedRecords { deleteSavedFiles(for: rec) }
      savedRecords = []
      writeIndex(savedRecords, to: savedIndexUrl)
      return count
    }
  }

  func savedUsage() -> [String: Any] {
    queue.sync {
      let bytes = savedRecords.reduce(Int64(0)) { $0 + (($1["byteSize"] as? NSNumber)?.int64Value ?? 0) }
      let freeBytes = (try? FileManager.default.attributesOfFileSystem(forPath: savedDir.path)[.systemFreeSize] as? NSNumber)?.int64Value
      var out: [String: Any] = ["count": savedRecords.count, "bytes": bytes]
      if let free = freeBytes { out["freeBytes"] = free } else { out["freeBytes"] = NSNull() }
      return out
    }
  }

  func savedUsageOf(trackIds: [String]) -> [String: Any] {
    let idSet = Set(trackIds)
    return queue.sync {
      let matched = savedRecords.filter {
        guard let tid = $0["trackId"] as? String else { return false }
        return idSet.contains(tid)
      }
      let bytes = matched.reduce(Int64(0)) { $0 + (($1["byteSize"] as? NSNumber)?.int64Value ?? 0) }
      return ["count": matched.count, "bytes": bytes]
    }
  }

  func getSavedLyrics(trackId: String) -> Any? {
    queue.sync {
      guard let rec = savedRecords.first(where: { ($0["trackId"] as? String) == trackId }),
            let key = rec["key"] as? String else { return nil }
      let url = savedDir.appendingPathComponent("\(key)_lyrics.json")
      guard let data = try? Data(contentsOf: url) else { return nil }
      return try? JSONSerialization.jsonObject(with: data)
    }
  }

  func setSavedLyrics(trackId: String, state: String, lyrics: Any?) -> Bool {
    queue.sync {
      guard let idx = savedRecords.firstIndex(where: { ($0["trackId"] as? String) == trackId }),
            let key = savedRecords[idx]["key"] as? String else { return false }
      let url = savedDir.appendingPathComponent("\(key)_lyrics.json")
      if state == "found", let lyrics = lyrics, !(lyrics is NSNull),
         let data = try? JSONSerialization.data(withJSONObject: lyrics, options: []) {
        try? data.write(to: url, options: .atomic)
      } else {
        try? FileManager.default.removeItem(at: url)
      }
      savedRecords[idx]["lyrics"] = state
      writeIndex(savedRecords, to: savedIndexUrl)
      return true
    }
  }

  private func deleteSavedFiles(for rec: [String: Any]) {
    if let audioFile = rec["audioFile"] as? String {
      try? FileManager.default.removeItem(at: savedDir.appendingPathComponent(audioFile))
    }
    if let coverFile = rec["coverFile"] as? String {
      try? FileManager.default.removeItem(at: savedDir.appendingPathComponent(coverFile))
    }
    if let key = rec["key"] as? String {
      try? FileManager.default.removeItem(at: savedDir.appendingPathComponent("\(key)_lyrics.json"))
    }
  }

  private static func safeKey(for trackId: String) -> String {
    let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_"))
    let filtered = trackId.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
    let str = String(filtered)
    return str.isEmpty ? UUID().uuidString : str
  }

  private static func mimeType(forExtension ext: String) -> String {
    switch ext {
    case "mp3": return "audio/mpeg"
    case "m4a", "aac", "mp4": return "audio/mp4"
    case "flac": return "audio/flac"
    case "wav": return "audio/wav"
    case "ogg": return "audio/ogg"
    case "opus": return "audio/opus"
    case "webm": return "audio/webm"
    default: return "audio/mpeg"
    }
  }

  private static func fileExtension(forMimeType mime: String) -> String {
    let lower = mime.lowercased()
    if lower.contains("mp4") || lower.contains("aac") || lower.contains("m4a") { return "m4a" }
    if lower.contains("mpeg") || lower.contains("mp3") { return "mp3" }
    if lower.contains("flac") { return "flac" }
    if lower.contains("wav") { return "wav" }
    if lower.contains("ogg") { return "ogg" }
    if lower.contains("webm") { return "webm" }
    return "m4a"
  }
}
