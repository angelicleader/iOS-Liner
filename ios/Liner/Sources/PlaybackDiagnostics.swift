import AVFoundation
import Foundation
import UIKit

final class PlaybackDiagnostics {
  static let shared = PlaybackDiagnostics()

  private struct Entry {
    let at: Date
    let tag: String
    let message: String
  }

  private let limit = 200
  private let lock = NSLock()
  private var entries: [Entry] = []

  private static let urlPattern = try? NSRegularExpression(
    pattern: "(?:https?|file)://[^\\s\"'<>)]+",
    options: [.caseInsensitive]
  )
  private static let secretPattern = try? NSRegularExpression(
    pattern: "\\b(pot|sig|signature|lsig|token|access_token|n)=[^\\s&;,]+",
    options: [.caseInsensitive]
  )

  func record(_ tag: String, _ message: String) {
    let entry = Entry(at: Date(), tag: tag, message: Self.redact(message))
    lock.lock()
    entries.append(entry)
    if entries.count > limit { entries.removeFirst(entries.count - limit) }
    lock.unlock()
  }

  static func describe(url: URL) -> String {
    if url.isFileURL { return "file://[local]/\(url.lastPathComponent)" }
    let path = url.path.count > 40 ? "/…" : url.path
    let query = (url.query?.isEmpty == false) ? "?…" : ""
    return "\(url.scheme ?? "?")://\(url.host ?? "?")\(path)\(query)"
  }

  static func redact(_ text: String) -> String {
    var result = text
    if let regex = urlPattern {
      let ns = result as NSString
      let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
      for match in matches.reversed() {
        let raw = (result as NSString).substring(with: match.range)
        let replacement = URL(string: raw).map { describe(url: $0) } ?? "[url]"
        result = (result as NSString).replacingCharacters(in: match.range, with: replacement)
      }
    }
    if let regex = secretPattern {
      let range = NSRange(location: 0, length: (result as NSString).length)
      result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1=…")
    }
    return result
  }

  static var appState: String {
    switch UIApplication.shared.applicationState {
    case .active: return "active"
    case .inactive: return "inactive"
    case .background: return "background"
    @unknown default: return "unknown"
    }
  }

  static func accessSummary(_ item: AVPlayerItem?) -> String {
    guard let event = item?.accessLog()?.events.last else { return "access log empty" }
    let host = event.uri.flatMap { URL(string: $0) }.map { describe(url: $0) } ?? "?"
    let observed = Int(event.observedBitrate.isFinite ? event.observedBitrate : 0)
    let indicated = Int(event.indicatedBitrate.isFinite ? event.indicatedBitrate : 0)
    return "access stalls=\(event.numberOfStalls) bytes=\(event.numberOfBytesTransferred) observed=\(observed)bps indicated=\(indicated)bps transfer=\(Int(event.transferDuration))s uri=\(host)"
  }

  static func errorLogSummary(_ item: AVPlayerItem?, last count: Int = 3) -> String {
    let events = item?.errorLog()?.events.suffix(count) ?? []
    if events.isEmpty { return "error log empty" }
    return events.map { event in
      let host = event.uri.flatMap { URL(string: $0) }.map { describe(url: $0) } ?? "?"
      return "\(event.errorDomain) \(event.errorStatusCode) \(event.errorComment ?? "") uri=\(host)"
    }.joined(separator: " | ")
  }

  func copyToPasteboard(jsEntries: [[String: Any]]) -> Int {
    lock.lock()
    let native = entries
    lock.unlock()
    var lines: [(Date, String)] = native.map { ($0.at, "native \($0.tag) \($0.message)") }
    for raw in jsEntries {
      guard let at = (raw["at"] as? NSNumber)?.doubleValue,
            let tag = raw["tag"] as? String,
            let message = raw["message"] as? String else { continue }
      lines.append((Date(timeIntervalSince1970: at / 1000), "js \(tag) \(Self.redact(message))"))
    }
    lines.sort { $0.0 < $1.0 }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "HH:mm:ss.SSS"
    let text = (Self.header() + lines.map { "\(formatter.string(from: $0.0)) \($0.1)" })
      .joined(separator: "\n")
    UIPasteboard.general.string = text
    return lines.count
  }

  private static func header() -> [String] {
    let info = Bundle.main.infoDictionary
    let version = info?["CFBundleShortVersionString"] as? String ?? "?"
    let build = info?["CFBundleVersion"] as? String ?? "?"
    let session = AVAudioSession.sharedInstance()
    let outputs = session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")
    return [
      "Liner iOS playback log",
      "App \(version) (\(build)), iOS \(UIDevice.current.systemVersion), \(deviceModel())",
      "State \(appState), session \(session.category.rawValue)/\(session.mode.rawValue), output \(outputs), other audio \(session.isOtherAudioPlaying)",
      "",
    ]
  }

  private static func deviceModel() -> String {
    var info = utsname()
    uname(&info)
    return withUnsafePointer(to: &info.machine) { pointer in
      pointer.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
    }
  }
}
