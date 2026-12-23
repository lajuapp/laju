import Flutter
import UIKit

/// Shared UIKit utility to find the active key window's top-most view controller under UIScene.
enum LajuPresenter {
  static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .filter { $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive }
    let keyWindow = scenes.flatMap { $0.windows }.first(where: { $0.isKeyWindow })
      ?? scenes.flatMap { $0.windows }.first
    var top = keyWindow?.rootViewController
    while let presented = top?.presentedViewController {
      top = presented
    }
    return top
  }

  static func present(_ vc: UIViewController, animated: Bool = true, onFailure: (() -> Void)? = nil) {
    DispatchQueue.main.async {
      guard let host = topViewController() else {
        onFailure?()
        return
      }
      if let popover = vc.popoverPresentationController {
        popover.sourceView = host.view
        popover.sourceRect = CGRect(x: host.view.bounds.midX, y: host.view.bounds.midY, width: 1, height: 1)
        popover.permittedArrowDirections = []
      }
      host.present(vc, animated: animated, completion: nil)
    }
  }
}

/// Handles `com.laju/device` MethodChannel on iOS with full parity to Android MainActivity.
final class LajuDeviceBridge: NSObject {
  static let shared = LajuDeviceBridge()
  private var channel: FlutterMethodChannel?

  func register(with messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "com.laju/device", binaryMessenger: messenger)
    ch.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = ch
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "openUrl":
      guard let args = call.arguments as? [String: Any],
            let urlString = args["url"] as? String,
            let url = URL(string: urlString) else {
        result(false)
        return
      }
      DispatchQueue.main.async {
        if UIApplication.shared.canOpenURL(url) {
          UIApplication.shared.open(url, options: [:]) { success in
            result(success)
          }
        } else {
          result(false)
        }
      }

    case "getAppVersion":
      let vName = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
      let vCodeStr = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
      let vCode = Int(vCodeStr) ?? 1
      result([
        "versionName": vName,
        "versionCode": vCode
      ])

    case "getHardwareDeviceId":
      let vendorId = UIDevice.current.identifierForVendor?.uuidString ?? ""
      result(vendorId)

    case "getDeviceModelName":
      result(Self.readableDeviceModel())

    case "getStorageStats":
      let homeUrl = URL(fileURLWithPath: NSHomeDirectory())
      do {
        let values = try homeUrl.resourceValues(forKeys: [
          .volumeTotalCapacityKey,
          .volumeAvailableCapacityForImportantUsageKey,
          .volumeAvailableCapacityKey
        ])
        let total = Int64(values.volumeTotalCapacity ?? 0)
        let free = values.volumeAvailableCapacityForImportantUsage
          ?? Int64(values.volumeAvailableCapacity ?? 0)
        result([
          "totalBytes": total,
          "freeBytes": free
        ])
      } catch {
        result(["totalBytes": Int64(0), "freeBytes": Int64(0)])
      }

    case "exportAccountReport":
      guard let args = call.arguments as? [String: Any],
            let content = args["content"] as? String else {
        result(nil)
        return
      }
      let fileName = (args["fileName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      let safeName = (fileName?.isEmpty == false ? fileName! : "laju_account_report.json")
      let targetUrl = FileManager.default.temporaryDirectory.appendingPathComponent(safeName)
      do {
        try content.write(to: targetUrl, atomically: true, encoding: .utf8)
        let activity = UIActivityViewController(activityItems: [targetUrl], applicationActivities: nil)
        LajuPresenter.present(activity)
        result(targetUrl.path)
      } catch {
        result(nil)
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  static func readableDeviceModel() -> String {
    var systemInfo = utsname()
    uname(&systemInfo)
    let machineMirror = Mirror(reflecting: systemInfo.machine)
    let identifier = machineMirror.children.reduce("") { acc, element in
      guard let value = element.value as? Int8, value != 0 else { return acc }
      return acc + String(UnicodeScalar(UInt8(value)))
    }
    if identifier.hasPrefix("iPhone") {
      return "Apple \(identifier)"
    } else if identifier.hasPrefix("iPad") {
      return "Apple \(identifier)"
    } else if identifier == "arm64" || identifier == "x86_64" {
      return "Apple \(UIDevice.current.model)"
    }
    return "Apple \(UIDevice.current.model)"
  }
}
