import AVFoundation
import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  private weak var webVC: WebViewController?

  func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    guard let windowScene = scene as? UIWindowScene else { return }

    let vc = WebViewController()
    self.webVC = vc

    let window = UIWindow(windowScene: windowScene)
    window.frame = windowScene.coordinateSpace.bounds
    window.backgroundColor = .black
    window.rootViewController = vc
    window.makeKeyAndVisible()
    self.window = window

    if let url = connectionOptions.urlContexts.first?.url {
      handleIncomingURL(url)
    }
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    guard let url = URLContexts.first?.url else { return }
    handleIncomingURL(url)
  }

  func sceneWillResignActive(_ scene: UIScene) {
    webVC?.notifyWillBackground()
  }

  func sceneDidEnterBackground(_ scene: UIScene) {
    webVC?.notifyDidEnterBackground()
  }

  func sceneWillEnterForeground(_ scene: UIScene) {
    webVC?.notifyForeground()
  }

  func sceneDidBecomeActive(_ scene: UIScene) {
    webVC?.notifyDidBecomeActive()
  }

  private func handleIncomingURL(_ url: URL) {
    guard url.scheme?.lowercased() == "liner" else { return }
    let validTypes: Set<String> = ["artist", "album", "playlist", "track", "profile"]
    let host = url.host?.lowercased() ?? ""
    let pathParts = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }

    let type: String
    let id: String
    if validTypes.contains(host), let first = pathParts.first {
      type = host
      id = first
    } else if pathParts.count >= 2, validTypes.contains(pathParts[0].lowercased()) {
      type = pathParts[0].lowercased()
      id = pathParts[1]
    } else {
      return
    }

    webVC?.dispatchDeeplink(type: type, id: id)
  }
}
