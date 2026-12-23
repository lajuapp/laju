import AVFoundation
import AudioToolbox
import Flutter
import UIKit

/// Handles `com.laju/voice_note`, `com.laju/sound`, and `com.laju/call_audio` on iOS.
final class LajuAudioVoiceBridge: NSObject, AVAudioPlayerDelegate, AVAudioRecorderDelegate {
  static let shared = LajuAudioVoiceBridge()

  private var voiceChannel: FlutterMethodChannel?
  private var soundChannel: FlutterMethodChannel?
  private var callAudioChannel: FlutterMethodChannel?

  private var audioRecorder: AVAudioRecorder?
  private var recordingUrl: URL?
  private var recordingStartMs: Int64 = 0

  private var audioPlayer: AVAudioPlayer?
  private var playingPath: String?
  private var toneTimer: Timer?

  func register(with messenger: FlutterBinaryMessenger) {
    let vCh = FlutterMethodChannel(name: "com.laju/voice_note", binaryMessenger: messenger)
    vCh.setMethodCallHandler { [weak self] call, result in
      self?.handleVoiceNote(call, result: result)
    }
    self.voiceChannel = vCh

    let sCh = FlutterMethodChannel(name: "com.laju/sound", binaryMessenger: messenger)
    sCh.setMethodCallHandler { [weak self] call, result in
      self?.handleSound(call, result: result)
    }
    self.soundChannel = sCh

    let cCh = FlutterMethodChannel(name: "com.laju/call_audio", binaryMessenger: messenger)
    cCh.setMethodCallHandler { [weak self] call, result in
      self?.handleCallAudio(call, result: result)
    }
    self.callAudioChannel = cCh
  }

  // MARK: - Microphone Permission Helpers

  private func hasMicPermission() -> Bool {
    return AVAudioSession.sharedInstance().recordPermission == .granted
  }

  private func requestMicPermission(_ completion: @escaping (Bool) -> Void) {
    let session = AVAudioSession.sharedInstance()
    switch session.recordPermission {
    case .granted:
      completion(true)
    case .denied:
      completion(false)
    case .undetermined:
      session.requestRecordPermission { granted in
        DispatchQueue.main.async {
          completion(granted)
        }
      }
    @unknown default:
      completion(false)
    }
  }

  // MARK: - com.laju/voice_note

  private func handleVoiceNote(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "hasRecordPermission":
      result(hasMicPermission())

    case "requestRecordPermission":
      requestMicPermission { granted in result(granted) }

    case "startRecording":
      stopPlaybackInternal()
      guard hasMicPermission() else {
        requestMicPermission { [weak self] granted in
          if granted {
            self?.beginRecording(result: result)
          } else {
            result(nil)
          }
        }
        return
      }
      beginRecording(result: result)

    case "stopRecording":
      guard let recorder = audioRecorder, let url = recordingUrl else {
        result(nil)
        return
      }
      let durationMs = max(
        Int(recorder.currentTime * 1000.0),
        Int(Int64(Date().timeIntervalSince1970 * 1000) - recordingStartMs)
      )
      recorder.stop()
      audioRecorder = nil
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)

      let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
      let fileSize = (attrs?[.size] as? NSNumber)?.intValue ?? 0
      recordingUrl = nil
      result([
        "path": url.path,
        "durationMs": durationMs,
        "fileSize": fileSize
      ])

    case "cancelRecording":
      audioRecorder?.stop()
      audioRecorder = nil
      if let url = recordingUrl {
        try? FileManager.default.removeItem(at: url)
      }
      recordingUrl = nil
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      result(true)

    case "playAudio":
      guard let args = call.arguments as? [String: Any],
            let filePath = args["filePath"] as? String else {
        result(nil)
        return
      }
      playAudioFile(filePath: filePath, result: result)

    case "pauseAudio":
      audioPlayer?.pause()
      let pos = Int((audioPlayer?.currentTime ?? 0) * 1000)
      let dur = Int((audioPlayer?.duration ?? 0) * 1000)
      result([
        "positionMs": pos,
        "durationMs": dur
      ])

    case "stopAudio":
      stopPlaybackInternal()
      result(true)

    case "seekAudio":
      if let args = call.arguments as? [String: Any],
         let posMs = args["positionMs"] as? NSNumber {
        audioPlayer?.currentTime = TimeInterval(posMs.doubleValue / 1000.0)
      }
      result(true)

    case "getAudioDuration":
      guard let args = call.arguments as? [String: Any],
            let filePath = args["filePath"] as? String else {
        result(0)
        return
      }
      let url = filePath.hasPrefix("http") ? URL(string: filePath) : URL(fileURLWithPath: filePath)
      guard let resolved = url else {
        result(0)
        return
      }
      let asset = AVURLAsset(url: resolved)
      let seconds = CMTimeGetSeconds(asset.duration)
      let ms = seconds.isFinite && seconds > 0 ? Int(seconds * 1000.0) : 0
      result(ms)

    case "getPlaybackStatus":
      let isPlaying = audioPlayer?.isPlaying ?? false
      let pos = Int((audioPlayer?.currentTime ?? 0) * 1000)
      let dur = Int((audioPlayer?.duration ?? 0) * 1000)
      result([
        "isPlaying": isPlaying,
        "positionMs": pos,
        "durationMs": dur,
        "filePath": playingPath ?? ""
      ])

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func beginRecording(result: @escaping FlutterResult) {
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
      try session.setActive(true)

      let filename = "laju_vn_\(Int(Date().timeIntervalSince1970 * 1000)).m4a"
      let dir = FileManager.default.temporaryDirectory
      let fileUrl = dir.appendingPathComponent(filename)

      let settings: [String: Any] = [
        AVFormatIDKey: Int(kAudioFormatMPEG4AAC),
        AVSampleRateKey: 44100.0,
        AVNumberOfChannelsKey: 1,
        AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        AVEncoderBitRateKey: 64000
      ]

      let recorder = try AVAudioRecorder(url: fileUrl, settings: settings)
      recorder.delegate = self
      recorder.prepareToRecord()
      if recorder.record() {
        self.audioRecorder = recorder
        self.recordingUrl = fileUrl
        self.recordingStartMs = Int64(Date().timeIntervalSince1970 * 1000)
        result(fileUrl.path)
      } else {
        result(nil)
      }
    } catch {
      result(nil)
    }
  }

  private func playAudioFile(filePath: String, result: @escaping FlutterResult) {
    // Resume if same file was paused
    if let player = audioPlayer, playingPath == filePath, !player.isPlaying {
      player.play()
      result([
        "positionMs": Int(player.currentTime * 1000),
        "durationMs": Int(player.duration * 1000)
      ])
      return
    }

    stopPlaybackInternal()
    if filePath.hasPrefix("http://") || filePath.hasPrefix("https://"),
       let remoteUrl = URL(string: filePath) {
      URLSession.shared.downloadTask(with: remoteUrl) { [weak self] tempUrl, _, _ in
        guard let self = self, let tempUrl = tempUrl else {
          DispatchQueue.main.async { result(nil) }
          return
        }
        let dest = FileManager.default.temporaryDirectory
          .appendingPathComponent("laju_vn_remote_\(abs(filePath.hashValue)).m4a")
        try? FileManager.default.removeItem(at: dest)
        do {
          try FileManager.default.copyItem(at: tempUrl, to: dest)
          DispatchQueue.main.async {
            self.startLocalAudioPlayer(fileUrl: dest, originalKey: filePath, result: result)
          }
        } catch {
          DispatchQueue.main.async { result(nil) }
        }
      }.resume()
      return
    }

    let fileUrl = URL(fileURLWithPath: filePath)
    guard FileManager.default.fileExists(atPath: fileUrl.path) else {
      result(nil)
      return
    }
    startLocalAudioPlayer(fileUrl: fileUrl, originalKey: filePath, result: result)
  }

  private func startLocalAudioPlayer(fileUrl: URL, originalKey: String, result: @escaping FlutterResult) {
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playback, mode: .default, options: [])
      try session.setActive(true)

      let player = try AVAudioPlayer(contentsOf: fileUrl)
      player.delegate = self
      player.prepareToPlay()
      player.play()

      self.audioPlayer = player
      self.playingPath = originalKey
      result([
        "positionMs": 0,
        "durationMs": Int(player.duration * 1000)
      ])
    } catch {
      result(nil)
    }
  }

  private func stopPlaybackInternal() {
    audioPlayer?.stop()
    audioPlayer = nil
    playingPath = nil
  }

  func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    DispatchQueue.main.async { [weak self] in
      self?.voiceChannel?.invokeMethod("onPlaybackCompleted", arguments: nil)
    }
  }

  // MARK: - com.laju/sound

  private func handleSound(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "playRingtone":
      // Standard iOS alert chime (respects hardware silent switch automatically)
      AudioServicesPlaySystemSound(1007)
      result(true)

    case "triggerVibrate":
      let args = call.arguments as? [String: Any]
      let mode = args?["mode"] as? String ?? "Default"
      DispatchQueue.main.async {
        switch mode {
        case "Pendek":
          let gen = UIImpactFeedbackGenerator(style: .medium)
          gen.impactOccurred()
        case "Panjang":
          AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
          }
        case "Mati":
          break
        default:
          AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
      }
      result(true)

    case "stopRingtone":
      stopToneInternal()
      result(true)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - com.laju/call_audio

  private func handleCallAudio(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "hasRecordPermission":
      result(hasMicPermission())

    case "requestRecordPermission":
      requestMicPermission { granted in result(granted) }

    case "setSpeaker":
      let args = call.arguments as? [String: Any]
      let speaker = args?["speaker"] as? Bool ?? false
      let session = AVAudioSession.sharedInstance()
      do {
        var opts: AVAudioSession.CategoryOptions = [.allowBluetooth, .allowBluetoothA2DP]
        if speaker {
          opts.insert(.defaultToSpeaker)
        }
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: opts)
        try session.setActive(true)
        try session.overrideOutputAudioPort(speaker ? .speaker : .none)
        result(true)
      } catch {
        result(false)
      }

    case "setMute":
      // WebRTC audio track handles actual microphone mute; return success for parity
      result(true)

    case "playCallTone":
      let args = call.arguments as? [String: Any]
      let type = (args?["type"] as? String ?? "").lowercased()
      stopToneInternal()
      if type == "ringing" || type == "ringback" {
        AudioServicesPlaySystemSound(1057)
        DispatchQueue.main.async { [weak self] in
          self?.toneTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { _ in
            AudioServicesPlaySystemSound(1057)
          }
        }
      } else if type == "ended" || type == "busy" {
        AudioServicesPlaySystemSound(1053)
      }
      result(true)

    case "stopCallAudio":
      stopToneInternal()
      let session = AVAudioSession.sharedInstance()
      try? session.overrideOutputAudioPort(.none)
      try? session.setActive(false, options: .notifyOthersOnDeactivation)
      result(true)

    case "updatePeerAddress":
      result(true)

    case "openAppSettings":
      DispatchQueue.main.async {
        if let url = URL(string: UIApplication.openSettingsURLString) {
          UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
        result(true)
      }

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func stopToneInternal() {
    toneTimer?.invalidate()
    toneTimer = nil
  }
}
