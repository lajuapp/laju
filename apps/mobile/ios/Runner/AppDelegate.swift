import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var bridgesRegistered = false

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    // Register UNUserNotificationCenter delegate & PushKit VoIP registry immediately so killed-state
    // background VoIP wakes can report incoming calls to CallKit before any UIWindowScene mounts.
    LajuPushCallKitBridge.shared.bootstrapEarly()
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  /// Called reliably by Flutter under UIScene lifecycle once the implicit FlutterEngine is ready.
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    registerLajuBridges(registry: engineBridge.pluginRegistry)
  }

  private func registerLajuBridges(registry: FlutterPluginRegistry) {
    guard !bridgesRegistered,
          let registrar = registry.registrar(forPlugin: "LajuNativeBridges") else {
      return
    }
    bridgesRegistered = true
    let messenger = registrar.messenger()

    LajuDeviceBridge.shared.register(with: messenger)
    LajuMediaBridge.shared.register(with: messenger)
    LajuAudioVoiceBridge.shared.register(with: messenger)
    LajuBiometricLocationBridge.shared.register(with: messenger)
    LajuPushCallKitBridge.shared.register(with: messenger)

    let videoFactory = LajuVideoPlayerFactory(messenger: messenger)
    registrar.register(videoFactory, withId: "com.laju/native_video_view")
  }

  override func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    LajuPushCallKitBridge.shared.didRegisterForRemoteNotifications(deviceToken: deviceToken)
    super.application(application, didRegisterForRemoteNotificationsWithDeviceToken: deviceToken)
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if LajuPushCallKitBridge.shared.handleOpenUrl(url) {
      return true
    }
    return super.application(app, open: url, options: options)
  }

  override func application(
    _ application: UIApplication,
    continue userActivity: NSUserActivity,
    restorationHandler: @escaping ([UIUserActivityRestoring]?) -> Void
  ) -> Bool {
    if userActivity.activityType == NSUserActivityTypeBrowsingWeb,
       let url = userActivity.webpageURL,
       LajuPushCallKitBridge.shared.handleOpenUrl(url) {
      return true
    }
    return super.application(application, continue: userActivity, restorationHandler: restorationHandler)
  }
}
