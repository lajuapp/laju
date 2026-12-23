import AVFoundation
import Flutter
import UIKit

/// FlutterPlatformViewFactory providing native AVPlayer video playback for `com.laju/native_video_view` on iOS.
final class LajuVideoPlayerFactory: NSObject, FlutterPlatformViewFactory {
  private let messenger: FlutterBinaryMessenger

  init(messenger: FlutterBinaryMessenger) {
    self.messenger = messenger
    super.init()
  }

  func createArgsCodec() -> FlutterMessageCodec & NSObjectProtocol {
    return FlutterStandardMessageCodec.sharedInstance()
  }

  func create(
    withFrame frame: CGRect,
    viewIdentifier viewId: Int64,
    arguments args: Any?
  ) -> FlutterPlatformView {
    return LajuNativeVideoPlatformView(
      frame: frame,
      viewId: viewId,
      args: args as? [String: Any],
      messenger: messenger
    )
  }
}

private final class LajuPlayerContainerView: UIView {
  let playerLayer = AVPlayerLayer()

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .black
    playerLayer.videoGravity = .resizeAspect
    layer.addSublayer(playerLayer)
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    playerLayer.frame = bounds
  }
}

private final class LajuNativeVideoPlatformView: NSObject, FlutterPlatformView {
  private let containerView: LajuPlayerContainerView
  private let channel: FlutterMethodChannel
  private var player: AVPlayer?
  private var statusObservation: NSKeyValueObservation?
  private var endObserver: NSObjectProtocol?

  private var autoPlay: Bool
  private var loop: Bool
  private var muted: Bool

  init(frame: CGRect, viewId: Int64, args: [String: Any]?, messenger: FlutterBinaryMessenger) {
    self.containerView = LajuPlayerContainerView(frame: frame)
    self.channel = FlutterMethodChannel(
      name: "com.laju/native_video_view_\(viewId)",
      binaryMessenger: messenger
    )
    self.autoPlay = args?["autoPlay"] as? Bool ?? true
    self.loop = args?["loop"] as? Bool ?? false
    self.muted = args?["muted"] as? Bool ?? false

    super.init()

    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }

    if let urlStr = args?["url"] as? String, !urlStr.isEmpty {
      let token = args?["token"] as? String
      loadSource(urlString: urlStr, token: token)
    }
  }

  deinit {
    cleanupPlayer()
    channel.setMethodCallHandler(nil)
  }

  func view() -> UIView {
    return containerView
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "play":
      player?.play()
      result(true)

    case "pause":
      player?.pause()
      result(true)

    case "seekTo":
      if let args = call.arguments as? [String: Any],
         let posMs = (args["positionMs"] as? NSNumber)?.doubleValue {
        let target = CMTime(seconds: posMs / 1000.0, preferredTimescale: 600)
        player?.seek(to: target)
      }
      result(true)

    case "setMuted":
      if let args = call.arguments as? [String: Any],
         let m = args["muted"] as? Bool {
        self.muted = m
        player?.isMuted = m
      }
      result(true)

    case "setSource":
      if let args = call.arguments as? [String: Any],
         let urlStr = args["url"] as? String, !urlStr.isEmpty {
        let token = args["token"] as? String
        loadSource(urlString: urlStr, token: token)
      }
      result(true)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func cleanupPlayer() {
    statusObservation?.invalidate()
    statusObservation = nil
    if let obs = endObserver {
      NotificationCenter.default.removeObserver(obs)
      endObserver = nil
    }
    player?.pause()
    player = nil
    containerView.playerLayer.player = nil
  }

  private func loadSource(urlString: String, token: String?) {
    cleanupPlayer()

    let asset: AVURLAsset
    if urlString.hasPrefix("http://") || urlString.hasPrefix("https://"),
       let remoteUrl = URL(string: urlString) {
      var options: [String: Any] = [:]
      if let tok = token, !tok.isEmpty {
        options["AVURLAssetHTTPHeaderFieldsKey"] = ["Authorization": "Bearer \(tok)"]
      }
      asset = AVURLAsset(url: remoteUrl, options: options)
    } else {
      let cleanPath = urlString.hasPrefix("file://")
        ? (URL(string: urlString)?.path ?? urlString)
        : urlString
      asset = AVURLAsset(url: URL(fileURLWithPath: cleanPath))
    }

    let item = AVPlayerItem(asset: asset)
    let avPlayer = AVPlayer(playerItem: item)
    avPlayer.isMuted = muted
    if !muted {
      try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback, options: [.mixWithOthers])
      try? AVAudioSession.sharedInstance().setActive(true)
    }
    self.player = avPlayer
    containerView.playerLayer.player = avPlayer

    statusObservation = item.observe(\.status, options: [.new]) { [weak self] observedItem, _ in
      guard let self = self else { return }
      DispatchQueue.main.async {
        switch observedItem.status {
        case .readyToPlay:
          let secs = CMTimeGetSeconds(observedItem.duration)
          let durationMs = secs.isFinite && secs > 0 ? Int(secs * 1000.0) : 0
          self.channel.invokeMethod("onPrepared", arguments: ["durationMs": durationMs])
          if self.autoPlay {
            self.player?.play()
          }
        case .failed:
          let msg = observedItem.error?.localizedDescription ?? "Failed to play video"
          self.channel.invokeMethod("onError", arguments: msg)
        default:
          break
        }
      }
    }

    endObserver = NotificationCenter.default.addObserver(
      forName: .AVPlayerItemDidPlayToEndTime,
      object: item,
      queue: .main
    ) { [weak self] _ in
      guard let self = self else { return }
      if self.loop {
        self.player?.seek(to: .zero)
        self.player?.play()
      } else {
        self.channel.invokeMethod("onCompleted", arguments: nil)
      }
    }
  }
}
