import AVFoundation
import CallKit
import Flutter
import PushKit
import UIKit
import UserNotifications

/// Handles `com.laju/system_notifications`, Apple APNs remote notifications, PushKit VoIP pushes,
/// and CallKit native incoming call screens on iOS.
final class LajuPushCallKitBridge: NSObject,
  UNUserNotificationCenterDelegate,
  PKPushRegistryDelegate,
  CXProviderDelegate
{
  static let shared = LajuPushCallKitBridge()

  private var channel: FlutterMethodChannel?
  private var activeConversationId: String?
  private var pendingLaunchPayload: [String: Any]?
  private var handledCallIds = Set<String>()

  private(set) var apnsTokenHex: String?
  private(set) var voipTokenHex: String?

  private var voipRegistry: PKPushRegistry?
  private var callKitProvider: CXProvider?
  private let callController = CXCallController()
  private var uuidToCallMeta: [UUID: [String: Any]] = [:]
  private var callIdToUuid: [String: UUID] = [:]

  override init() {
    super.init()
    configureCallKit()
  }

  /// Must be called early inside AppDelegate.didFinishLaunchingWithOptions so PushKit VoIP pushes
  /// and UNUserNotificationCenter callbacks work even when iOS wakes a killed app in the background
  /// before any UIWindowScene or FlutterEngine is attached.
  func bootstrapEarly() {
    UNUserNotificationCenter.current().delegate = self
    registerVoIPPushRegistry()
  }

  func register(with messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "com.laju/system_notifications", binaryMessenger: messenger)
    ch.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = ch

    bootstrapEarly()
    notifyFlutterOfCurrentTokens()
  }

  private func configureCallKit() {
    let config = CXProviderConfiguration()
    config.supportsVideo = true
    config.maximumCallsPerCallGroup = 1
    config.maximumCallGroups = 1
    config.supportedHandleTypes = [.generic]
    let provider = CXProvider(configuration: config)
    provider.setDelegate(self, queue: nil)
    self.callKitProvider = provider
  }

  private func registerVoIPPushRegistry() {
    guard voipRegistry == nil else { return }
    let registry = PKPushRegistry(queue: DispatchQueue.main)
    registry.delegate = self
    registry.desiredPushTypes = [.voIP]
    self.voipRegistry = registry
  }

  // MARK: - APNs Token Callbacks (forwarded from AppDelegate)

  func didRegisterForRemoteNotifications(deviceToken: Data) {
    let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
    apnsTokenHex = hex
    notifyFlutterOfCurrentTokens()
  }

  func handleOpenUrl(_ url: URL) -> Bool {
    if url.scheme == "laju" {
      if url.host == "conversation" {
        let convId = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !convId.isEmpty {
          dispatchOpenChat(conversationId: convId)
          return true
        }
      } else if url.host == "u" || url.host == "contact" {
        let username = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !username.isEmpty {
          pendingLaunchPayload = ["type": "contact", "username": username]
          return true
        }
      }
    } else if url.host == "laju.chat" {
      let comps = url.pathComponents.filter { $0 != "/" }
      if comps.count >= 2 && (comps[0] == "u" || comps[0] == "contact") {
        pendingLaunchPayload = ["type": "contact", "username": comps[1]]
        return true
      }
    }
    return false
  }

  private func notifyFlutterOfCurrentTokens() {
    guard let ch = channel else { return }
    if apnsTokenHex != nil || voipTokenHex != nil {
      DispatchQueue.main.async { [weak self] in
        guard let self = self else { return }
        ch.invokeMethod("onPushTokenUpdated", arguments: [
          "apnsToken": self.apnsTokenHex ?? "",
          "voipToken": self.voipTokenHex ?? ""
        ])
      }
    }
  }

  private func dispatchOpenChat(conversationId: String) {
    pendingLaunchPayload = ["type": "chat", "id": conversationId]
    DispatchQueue.main.async { [weak self] in
      self?.channel?.invokeMethod("onOpenChat", arguments: ["conversationId": conversationId])
    }
  }

  // MARK: - MethodChannel Handler

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "hasNotificationPermission":
      UNUserNotificationCenter.current().getNotificationSettings { settings in
        let granted = settings.authorizationStatus == .authorized
          || settings.authorizationStatus == .provisional
          || settings.authorizationStatus == .ephemeral
        DispatchQueue.main.async { result(granted) }
      }

    case "requestNotificationPermission":
      UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound]) { granted, _ in
        if granted {
          DispatchQueue.main.async {
            UIApplication.shared.registerForRemoteNotifications()
          }
        }
        DispatchQueue.main.async { result(granted) }
      }

    case "getApnsTokens":
      DispatchQueue.main.async {
        UIApplication.shared.registerForRemoteNotifications()
      }
      result([
        "apnsToken": apnsTokenHex ?? "",
        "voipToken": voipTokenHex ?? ""
      ])

    case "startBackgroundService":
      // On iOS, APNs + PushKit handle background delivery natively; register remote notifications.
      DispatchQueue.main.async {
        UIApplication.shared.registerForRemoteNotifications()
      }
      result(true)

    case "stopBackgroundService":
      result(true)

    case "isIgnoringBatteryOptimizations", "requestIgnoreBatteryOptimizations":
      // Android-only concept; always true on iOS.
      result(true)

    case "setActiveConversation":
      let args = call.arguments as? [String: Any]
      activeConversationId = args?["conversationId"] as? String
      result(true)

    case "showMessageNotification":
      guard let args = call.arguments as? [String: Any] else {
        result(false)
        return
      }
      let convId = args["conversationId"] as? String ?? ""
      if !convId.isEmpty && convId == activeConversationId {
        result(true)
        return
      }
      let title = args["title"] as? String ?? "LAJU"
      let message = args["message"] as? String ?? "Pesan baru"
      let content = UNMutableNotificationContent()
      content.title = title
      content.body = message
      content.sound = .default
      content.userInfo = ["type": "chat", "conversationId": convId]
      let reqId = convId.isEmpty ? UUID().uuidString : "laju_msg_\(convId)"
      let req = UNNotificationRequest(identifier: reqId, content: content, trigger: nil)
      UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
      result(true)

    case "cancelMessageNotification":
      let args = call.arguments as? [String: Any]
      if let convId = args?["conversationId"] as? String, !convId.isEmpty {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["laju_msg_\(convId)"])
      }
      result(true)

    case "showCallNotification":
      guard let args = call.arguments as? [String: Any] else {
        result(false)
        return
      }
      let callId = args["callId"] as? String ?? ""
      let callerName = args["callerName"] as? String ?? "Panggilan Masuk"
      let isVideo = args["isVideo"] as? Bool ?? false
      let content = UNMutableNotificationContent()
      content.title = callerName
      content.body = isVideo ? "Panggilan Video Masuk" : "Panggilan Suara Masuk"
      content.sound = .default
      content.userInfo = [
        "type": "call",
        "callId": callId,
        "callerName": callerName,
        "isVideo": isVideo
      ]
      let req = UNNotificationRequest(identifier: "laju_call_9999", content: content, trigger: nil)
      UNUserNotificationCenter.current().add(req, withCompletionHandler: nil)
      result(true)

    case "cancelNotification":
      UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["laju_call_9999"])
      result(true)

    case "cancelAll":
      UNUserNotificationCenter.current().removeAllDeliveredNotifications()
      endAllCallKitCalls()
      result(true)

    case "markCallHandled":
      if let args = call.arguments as? [String: Any],
         let callId = args["callId"] as? String, !callId.isEmpty {
        handledCallIds.insert(callId)
        endCallKitCall(callId: callId)
      }
      result(true)

    case "setLockscreenActive":
      let args = call.arguments as? [String: Any]
      let active = args?["active"] as? Bool ?? false
      DispatchQueue.main.async {
        UIApplication.shared.isIdleTimerDisabled = active
      }
      result(true)

    case "getLaunchPayload":
      let payload = pendingLaunchPayload
      pendingLaunchPayload = nil
      result(payload)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - UNUserNotificationCenterDelegate

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let info = notification.request.content.userInfo
    if let convId = info["conversationId"] as? String, !convId.isEmpty {
      channel?.invokeMethod("onNewMessage", arguments: ["conversationId": convId])
      if convId == activeConversationId {
        completionHandler([])
        return
      }
    }
    completionHandler([.banner, .sound, .badge])
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let info = response.notification.request.content.userInfo
    if let callId = info["callId"] as? String, !callId.isEmpty {
      let payload: [String: Any] = [
        "type": "call",
        "callId": callId,
        "callerName": (info["callerName"] as? String) ?? "Panggilan",
        "isVideo": (info["isVideo"] as? Bool) ?? false,
        "isGroup": (info["isGroup"] as? Bool) ?? false,
        "groupName": (info["groupName"] as? String) ?? "",
        "conversationId": (info["conversationId"] as? String) ?? "",
        "fromSystemIntent": true,
        "action": "incoming_call"
      ]
      pendingLaunchPayload = payload
      channel?.invokeMethod("onCallAction", arguments: payload)
    } else if let convId = info["conversationId"] as? String, !convId.isEmpty {
      dispatchOpenChat(conversationId: convId)
    }
    completionHandler()
  }

  // MARK: - PKPushRegistryDelegate (VoIP PushKit -> Mandatory CallKit Report)

  func pushRegistry(
    _ registry: PKPushRegistry,
    didUpdate pushCredentials: PKPushCredentials,
    for type: PKPushType
  ) {
    guard type == .voIP else { return }
    let hex = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
    voipTokenHex = hex
    notifyFlutterOfCurrentTokens()
  }

  func pushRegistry(
    _ registry: PKPushRegistry,
    didInvalidatePushTokenFor type: PKPushType
  ) {
    if type == .voIP {
      voipTokenHex = nil
    }
  }

  func pushRegistry(
    _ registry: PKPushRegistry,
    didReceiveIncomingPushWith payload: PKPushPayload,
    for type: PKPushType,
    completion: @escaping () -> Void
  ) {
    guard type == .voIP else {
      completion()
      return
    }
    let dict = payload.dictionaryPayload
    let callId = (dict["callId"] as? String) ?? UUID().uuidString
    let callerName = (dict["callerName"] as? String) ?? "Panggilan LAJU"
    let isVideo = (dict["isVideo"] as? Bool) ?? false
    let isGroup = (dict["isGroup"] as? Bool) ?? false
    let groupName = (dict["groupName"] as? String) ?? ""
    let conversationId = (dict["conversationId"] as? String) ?? ""

    let uuid = UUID()
    callIdToUuid[callId] = uuid
    uuidToCallMeta[uuid] = [
      "callId": callId,
      "callerName": callerName,
      "isVideo": isVideo,
      "isGroup": isGroup,
      "groupName": groupName,
      "conversationId": conversationId
    ]

    let update = CXCallUpdate()
    update.remoteHandle = CXHandle(type: .generic, value: callerName)
    update.localizedCallerName = callerName
    update.hasVideo = isVideo
    update.supportsHolding = false
    update.supportsGrouping = false
    update.supportsUngrouping = false

    // Apple iOS 13+ strictly requires calling reportNewIncomingCall synchronously inside VoIP push handler
    callKitProvider?.reportNewIncomingCall(with: uuid, update: update) { _ in
      completion()
    }
  }

  // MARK: - CXProviderDelegate (CallKit)

  func providerDidReset(_ provider: CXProvider) {
    uuidToCallMeta.removeAll()
    callIdToUuid.removeAll()
  }

  func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
    if var meta = uuidToCallMeta[action.callUUID] {
      meta["action"] = "answer"
      meta["type"] = "call"
      pendingLaunchPayload = meta
      DispatchQueue.main.async { [weak self] in
        self?.channel?.invokeMethod("onCallAction", arguments: meta)
      }
    }
    action.fulfill()
  }

  func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
    try? audioSession.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetooth, .allowBluetoothA2DP])
    try? audioSession.setActive(true)
  }

  func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
    try? audioSession.setActive(false, options: .notifyOthersOnDeactivation)
  }

  func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
    if var meta = uuidToCallMeta.removeValue(forKey: action.callUUID) {
      if let cid = meta["callId"] as? String {
        callIdToUuid.removeValue(forKey: cid)
      }
      meta["action"] = "decline"
      meta["type"] = "call"
      DispatchQueue.main.async { [weak self] in
        self?.channel?.invokeMethod("onCallAction", arguments: meta)
      }
    }
    action.fulfill()
  }

  private func endCallKitCall(callId: String) {
    guard let uuid = callIdToUuid.removeValue(forKey: callId) else { return }
    uuidToCallMeta.removeValue(forKey: uuid)
    callKitProvider?.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded)
    let endAction = CXEndCallAction(call: uuid)
    let tx = CXTransaction(action: endAction)
    callController.request(tx) { _ in }
  }

  private func endAllCallKitCalls() {
    let uuids = Array(uuidToCallMeta.keys)
    uuidToCallMeta.removeAll()
    callIdToUuid.removeAll()
    for uuid in uuids {
      callKitProvider?.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded)
      let tx = CXTransaction(action: CXEndCallAction(call: uuid))
      callController.request(tx) { _ in }
    }
  }
}
