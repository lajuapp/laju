import CoreLocation
import Flutter
import LocalAuthentication
import MapKit
import UIKit

/// Handles `com.laju/biometric` (Face ID / Touch ID / Passcode) and `com.laju/location` (CoreLocation) on iOS.
final class LajuBiometricLocationBridge: NSObject, CLLocationManagerDelegate {
  static let shared = LajuBiometricLocationBridge()

  private var biometricChannel: FlutterMethodChannel?
  private var locationChannel: FlutterMethodChannel?

  private lazy var locationManager: CLLocationManager = {
    let lm = CLLocationManager()
    lm.delegate = self
    lm.desiredAccuracy = kCLLocationAccuracyBest
    return lm
  }()

  private var pendingPermissionResult: FlutterResult?
  private var pendingLocationResult: FlutterResult?
  private var locationTimeoutTimer: Timer?

  func register(with messenger: FlutterBinaryMessenger) {
    let bioCh = FlutterMethodChannel(name: "com.laju/biometric", binaryMessenger: messenger)
    bioCh.setMethodCallHandler { [weak self] call, result in
      self?.handleBiometric(call, result: result)
    }
    self.biometricChannel = bioCh

    let locCh = FlutterMethodChannel(name: "com.laju/location", binaryMessenger: messenger)
    locCh.setMethodCallHandler { [weak self] call, result in
      self?.handleLocation(call, result: result)
    }
    self.locationChannel = locCh
  }

  // MARK: - com.laju/biometric

  private func handleBiometric(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "canAuthenticate":
      let context = LAContext()
      var bioError: NSError?
      let canBio = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &bioError)
      var deviceError: NSError?
      let canDevice = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &deviceError)

      let hasFace = canBio && context.biometryType == .faceID
      let hasTouch = canBio && context.biometryType == .touchID
      var types: [String] = []
      if hasFace { types.append("FACE") }
      if hasTouch { types.append("FINGERPRINT") }

      let label: String
      if hasFace {
        label = "Face ID"
      } else if hasTouch {
        label = "Touch ID"
      } else if canDevice {
        label = "Kode Sandi Perangkat"
      } else {
        label = "Biometrik Tidak Tersedia"
      }

      result([
        "canAuthenticate": canBio || canDevice,
        "status": (canBio || canDevice) ? "AVAILABLE" : "UNAVAILABLE",
        "hasFingerprint": hasTouch,
        "hasFace": hasFace,
        "hasIris": false,
        "biometricTypes": types,
        "deviceModel": LajuDeviceBridge.readableDeviceModel(),
        "biometricLabel": label
      ])

    case "authenticate":
      let args = call.arguments as? [String: Any]
      let title = args?["title"] as? String ?? "Autentikasi Biometrik"
      let subtitle = args?["subtitle"] as? String
      let allowDeviceCredential = args?["allowDeviceCredential"] as? Bool ?? true
      let negativeButtonText = args?["negativeButtonText"] as? String

      let context = LAContext()
      if let cancelTitle = negativeButtonText, !cancelTitle.isEmpty {
        context.localizedCancelTitle = cancelTitle
      }
      let policy: LAPolicy = allowDeviceCredential
        ? .deviceOwnerAuthentication
        : .deviceOwnerAuthenticationWithBiometrics
      let reason = subtitle?.isEmpty == false ? subtitle! : title

      context.evaluatePolicy(policy, localizedReason: reason) { success, error in
        DispatchQueue.main.async {
          result([
            "success": success,
            "error": error?.localizedDescription ?? ""
          ])
        }
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - com.laju/location

  private func handleLocation(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "hasLocationPermission":
      let status = currentAuthStatus()
      result(status == .authorizedWhenInUse || status == .authorizedAlways)

    case "requestLocationPermission":
      let status = currentAuthStatus()
      if status == .authorizedWhenInUse || status == .authorizedAlways {
        result(true)
        return
      }
      if status == .denied || status == .restricted {
        result(false)
        return
      }
      pendingPermissionResult = result
      DispatchQueue.main.async { [weak self] in
        self?.locationManager.requestWhenInUseAuthorization()
      }

    case "getCurrentLocation":
      let status = currentAuthStatus()
      guard status == .authorizedWhenInUse || status == .authorizedAlways else {
        result(nil)
        return
      }
      // Return recent cached location immediately if <= 15s old
      if let cached = locationManager.location,
         abs(cached.timestamp.timeIntervalSinceNow) < 15.0 {
        finishLocation(cached, result: result)
        return
      }
      pendingLocationResult = result
      DispatchQueue.main.async { [weak self] in
        guard let self = self else { return }
        self.locationTimeoutTimer?.invalidate()
        self.locationTimeoutTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: false) { [weak self] _ in
          guard let self = self, let cb = self.pendingLocationResult else { return }
          self.pendingLocationResult = nil
          if let fallback = self.locationManager.location {
            self.finishLocation(fallback, result: cb)
          } else {
            cb(nil)
          }
        }
        self.locationManager.requestLocation()
      }

    case "openMap":
      guard let args = call.arguments as? [String: Any],
            let lat = (args["latitude"] as? NSNumber)?.doubleValue,
            let lng = (args["longitude"] as? NSNumber)?.doubleValue else {
        result(false)
        return
      }
      let label = args["label"] as? String ?? "Lokasi"
      DispatchQueue.main.async {
        let coord = CLLocationCoordinate2D(latitude: lat, longitude: lng)
        let placemark = MKPlacemark(coordinate: coord)
        let mapItem = MKMapItem(placemark: placemark)
        mapItem.name = label
        mapItem.openInMaps(launchOptions: [
          MKLaunchOptionsMapCenterKey: NSValue(mkCoordinate: coord)
        ])
        result(true)
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func currentAuthStatus() -> CLAuthorizationStatus {
    return locationManager.authorizationStatus
  }

  private func finishLocation(_ loc: CLLocation, result: @escaping FlutterResult) {
    let lat = loc.coordinate.latitude
    let lng = loc.coordinate.longitude
    let acc = max(0.0, loc.horizontalAccuracy)
    result([
      "latitude": lat,
      "longitude": lng,
      "accuracy": acc,
      "name": "Lokasi Terkini",
      "address": String(format: "%.6f, %.6f", lat, lng)
    ])
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    guard let cb = pendingPermissionResult else { return }
    let status = manager.authorizationStatus
    if status == .notDetermined { return }
    pendingPermissionResult = nil
    cb(status == .authorizedWhenInUse || status == .authorizedAlways)
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    locationTimeoutTimer?.invalidate()
    locationTimeoutTimer = nil
    guard let cb = pendingLocationResult else { return }
    pendingLocationResult = nil
    if let latest = locations.last {
      finishLocation(latest, result: cb)
    } else {
      cb(nil)
    }
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    locationTimeoutTimer?.invalidate()
    locationTimeoutTimer = nil
    guard let cb = pendingLocationResult else { return }
    pendingLocationResult = nil
    if let fallback = manager.location {
      finishLocation(fallback, result: cb)
    } else {
      cb(nil)
    }
  }
}
