import Foundation

/// Persists Liner & YouTube auth sessions inside Library/Application Support/Liner/auth/
/// with NSFileProtectionCompleteUntilFirstUserAuthentication.
/// Using protected app-container files avoids Keychain -34018 errors on unsigned
/// TrollStore Lite / Dopamine Rootless builds that do not have an Apple provisioning profile.
final class AuthStorage {
  static let shared = AuthStorage()

  private let queue = DispatchQueue(label: "com.hkamori.liner.authstorage", qos: .userInitiated)
  private let authDir: URL

  private init() {
    let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    self.authDir = base.appendingPathComponent("Liner/auth", isDirectory: true)
    try? FileManager.default.createDirectory(at: authDir, withIntermediateDirectories: true)
  }

  func load(named fileName: String) -> [String: Any]? {
    queue.sync {
      let url = authDir.appendingPathComponent(fileName)
      guard let data = try? Data(contentsOf: url),
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let access = obj["accessToken"] as? String, !access.isEmpty,
            let refresh = obj["refreshToken"] as? String, !refresh.isEmpty else {
        return nil
      }
      return obj
    }
  }

  func save(_ session: [String: Any]?, named fileName: String) {
    queue.async {
      let url = self.authDir.appendingPathComponent(fileName)
      if let session = session,
         let data = try? JSONSerialization.data(withJSONObject: session, options: []) {
        try? FileManager.default.createDirectory(at: self.authDir, withIntermediateDirectories: true)
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      } else {
        try? FileManager.default.removeItem(at: url)
      }
    }
  }
}
