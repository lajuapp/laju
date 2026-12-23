import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    for ctx in URLContexts {
      _ = LajuPushCallKitBridge.shared.handleOpenUrl(ctx.url)
    }
    super.scene(scene, openURLContexts: URLContexts)
  }

  override func scene(_ scene: UIScene, continue userActivity: NSUserActivity) {
    if userActivity.activityType == NSUserActivityTypeBrowsingWeb,
       let url = userActivity.webpageURL {
      _ = LajuPushCallKitBridge.shared.handleOpenUrl(url)
    }
    super.scene(scene, continue: userActivity)
  }
}
