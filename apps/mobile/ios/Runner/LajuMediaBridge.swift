import AVFoundation
import ContactsUI
import Flutter
import Photos
import PhotosUI
import UIKit
import UniformTypeIdentifiers

/// Handles `com.laju/camera` MethodChannel on iOS (gallery, camera, video, documents, audio, contacts, compression, share).
final class LajuMediaBridge: NSObject,
  PHPickerViewControllerDelegate,
  UIImagePickerControllerDelegate,
  UINavigationControllerDelegate,
  UIDocumentPickerDelegate,
  CNContactPickerDelegate
{
  static let shared = LajuMediaBridge()

  private var channel: FlutterMethodChannel?
  private var pendingResult: FlutterResult?
  private var pickerMode: PickerMode = .none

  private enum PickerMode {
    case none
    case photoGallery
    case videoGallery
    case photoCamera
    case videoCamera
    case document
    case audio
    case contact
  }

  func register(with messenger: FlutterBinaryMessenger) {
    let ch = FlutterMethodChannel(name: "com.laju/camera", binaryMessenger: messenger)
    ch.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result: result)
    }
    self.channel = ch
  }

  private func finishPending(_ value: Any?) {
    let cb = pendingResult
    pendingResult = nil
    pickerMode = .none
    DispatchQueue.main.async {
      cb?(value)
    }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "hasCameraPermission":
      result(AVCaptureDevice.authorizationStatus(for: .video) == .authorized)

    case "requestCameraPermission":
      let status = AVCaptureDevice.authorizationStatus(for: .video)
      if status == .authorized {
        result(true)
      } else if status == .notDetermined {
        AVCaptureDevice.requestAccess(for: .video) { granted in
          DispatchQueue.main.async { result(granted) }
        }
      } else {
        result(false)
      }

    case "hasMediaPermission", "hasStoragePermission":
      let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
      result(status == .authorized || status == .limited)

    case "requestMediaPermission", "requestStoragePermission":
      PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
        DispatchQueue.main.async {
          result(status == .authorized || status == .limited)
        }
      }

    case "openAppSettings":
      DispatchQueue.main.async {
        if let url = URL(string: UIApplication.openSettingsURLString) {
          UIApplication.shared.open(url, options: [:], completionHandler: nil)
        }
        result(true)
      }

    case "openGallery":
      presentPhotoPicker(mode: .photoGallery, filter: .images, result: result)

    case "openVideoGallery":
      presentPhotoPicker(mode: .videoGallery, filter: .videos, result: result)

    case "openSystemCamera":
      presentCameraPicker(mode: .photoCamera, isVideo: false, result: result)

    case "openVideoCamera":
      presentCameraPicker(mode: .videoCamera, isVideo: true, result: result)

    case "openDocument":
      presentDocumentPicker(mode: .document, types: [.item], result: result)

    case "openAudio":
      presentDocumentPicker(mode: .audio, types: [.audio], result: result)

    case "openContact":
      finishPending(nil)
      pendingResult = result
      pickerMode = .contact
      DispatchQueue.main.async { [weak self] in
        guard let self = self else { return }
        let picker = CNContactPickerViewController()
        picker.delegate = self
        LajuPresenter.present(picker) { [weak self] in
          self?.finishPending(nil)
        }
      }

    case "getRecentMedia":
      let args = call.arguments as? [String: Any]
      let limit = (args?["limit"] as? NSNumber)?.intValue ?? 60
      fetchRecentMedia(limit: limit, result: result)

    case "resolveMediaAsset":
      guard let args = call.arguments as? [String: Any],
            let assetId = args["id"] as? String, !assetId.isEmpty else {
        result(nil)
        return
      }
      resolveAssetToFile(localIdentifier: assetId, result: result)

    case "savePermanentAvatar":
      guard let args = call.arguments as? [String: Any],
            let sourcePath = args["path"] as? String else {
        result(nil)
        return
      }
      result(copyToPermanentAvatar(sourcePath: sourcePath))

    case "compressImage":
      guard let args = call.arguments as? [String: Any],
            let sourcePath = args["path"] as? String else {
        result(nil)
        return
      }
      let maxDim = CGFloat((args["maxDimension"] as? NSNumber)?.doubleValue ?? 1280.0)
      let quality = CGFloat((args["quality"] as? NSNumber)?.doubleValue ?? 82.0) / 100.0
      DispatchQueue.global(qos: .userInitiated).async {
        let out = self.compressImageFile(path: sourcePath, maxDimension: maxDim, quality: quality)
        DispatchQueue.main.async { result(out) }
      }

    case "saveImageToGallery":
      guard let args = call.arguments as? [String: Any],
            let typedData = args["imageBytes"] as? FlutterStandardTypedData else {
        result(false)
        return
      }
      saveImageBytesToPhotos(data: typedData.data, result: result)

    case "shareContent":
      guard let args = call.arguments as? [String: Any] else {
        result(false)
        return
      }
      var items: [Any] = []
      if let text = args["text"] as? String, !text.isEmpty {
        items.append(text)
      }
      if let typedData = args["imageBytes"] as? FlutterStandardTypedData,
         let img = UIImage(data: typedData.data) {
        items.append(img)
      }
      if let filePath = args["filePath"] as? String, !filePath.isEmpty,
         FileManager.default.fileExists(atPath: filePath) {
        items.append(URL(fileURLWithPath: filePath))
      }
      guard !items.isEmpty else {
        result(false)
        return
      }
      let activity = UIActivityViewController(activityItems: items, applicationActivities: nil)
      LajuPresenter.present(activity)
      result(true)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - Presenters

  private func presentPhotoPicker(mode: PickerMode, filter: PHPickerFilter, result: @escaping FlutterResult) {
    finishPending(nil)
    pendingResult = result
    pickerMode = mode
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      var config = PHPickerConfiguration(photoLibrary: .shared())
      config.selectionLimit = 1
      config.filter = filter
      let picker = PHPickerViewController(configuration: config)
      picker.delegate = self
      LajuPresenter.present(picker) { [weak self] in
        self?.finishPending(nil)
      }
    }
  }

  private func presentCameraPicker(mode: PickerMode, isVideo: Bool, result: @escaping FlutterResult) {
    guard UIImagePickerController.isSourceTypeAvailable(.camera) else {
      result(nil)
      return
    }
    finishPending(nil)
    pendingResult = result
    pickerMode = mode
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      let picker = UIImagePickerController()
      picker.sourceType = .camera
      picker.delegate = self
      if isVideo {
        picker.mediaTypes = [UTType.movie.identifier]
        picker.videoMaximumDuration = 60.0
        picker.videoQuality = .typeMedium
      } else {
        picker.mediaTypes = [UTType.image.identifier]
      }
      LajuPresenter.present(picker) { [weak self] in
        self?.finishPending(nil)
      }
    }
  }

  private func presentDocumentPicker(mode: PickerMode, types: [UTType], result: @escaping FlutterResult) {
    finishPending(nil)
    pendingResult = result
    pickerMode = mode
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      let picker = UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: true)
      picker.delegate = self
      picker.allowsMultipleSelection = false
      LajuPresenter.present(picker) { [weak self] in
        self?.finishPending(nil)
      }
    }
  }

  // MARK: - PHPickerViewControllerDelegate

  func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
    picker.dismiss(animated: true, completion: nil)
    guard let first = results.first else {
      finishPending(nil)
      return
    }
    let provider = first.itemProvider
    let currentMode = pickerMode

    if currentMode == .photoGallery {
      if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
        provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { [weak self] url, _ in
          guard let self = self, let src = url else {
            self?.finishPending(nil)
            return
          }
          let ext = src.pathExtension.isEmpty ? "jpg" : src.pathExtension
          let dest = self.tempFile(prefix: "laju_img", ext: ext)
          do {
            try FileManager.default.copyItem(at: src, to: dest)
            self.finishPending(dest.path)
          } catch {
            self.finishPending(nil)
          }
        }
      } else {
        finishPending(nil)
      }
    } else if currentMode == .videoGallery {
      if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
        provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { [weak self] url, _ in
          guard let self = self, let src = url else {
            self?.finishPending(nil)
            return
          }
          let ext = src.pathExtension.isEmpty ? "mp4" : src.pathExtension
          let dest = self.tempFile(prefix: "laju_vid", ext: ext)
          do {
            try FileManager.default.copyItem(at: src, to: dest)
            self.finishPending(self.buildVideoResultMap(videoUrl: dest))
          } catch {
            self.finishPending(nil)
          }
        }
      } else {
        finishPending(nil)
      }
    } else {
      finishPending(nil)
    }
  }

  // MARK: - UIImagePickerControllerDelegate

  func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
    picker.dismiss(animated: true, completion: nil)
    finishPending(nil)
  }

  func imagePickerController(
    _ picker: UIImagePickerController,
    didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
  ) {
    picker.dismiss(animated: true, completion: nil)
    if pickerMode == .videoCamera, let mediaUrl = info[.mediaURL] as? URL {
      let dest = tempFile(prefix: "laju_cam_vid", ext: mediaUrl.pathExtension.isEmpty ? "mov" : mediaUrl.pathExtension)
      do {
        try FileManager.default.copyItem(at: mediaUrl, to: dest)
        finishPending(buildVideoResultMap(videoUrl: dest))
      } catch {
        finishPending(nil)
      }
      return
    }

    if let image = info[.originalImage] as? UIImage,
       let data = image.jpegData(compressionQuality: 0.9) {
      let dest = tempFile(prefix: "laju_cam_img", ext: "jpg")
      do {
        try data.write(to: dest)
        finishPending(dest.path)
      } catch {
        finishPending(nil)
      }
      return
    }
    finishPending(nil)
  }

  // MARK: - UIDocumentPickerDelegate

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    finishPending(nil)
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
    guard let src = urls.first else {
      finishPending(nil)
      return
    }
    let name = src.lastPathComponent
    let dest = tempFile(prefix: "laju_doc", ext: src.pathExtension.isEmpty ? "bin" : src.pathExtension)
    do {
      try FileManager.default.copyItem(at: src, to: dest)
      let attrs = try? FileManager.default.attributesOfItem(atPath: dest.path)
      let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
      finishPending([
        "path": dest.path,
        "name": name,
        "size": size
      ])
    } catch {
      finishPending(nil)
    }
  }

  // MARK: - CNContactPickerDelegate

  func contactPickerDidCancel(_ picker: CNContactPickerViewController) {
    finishPending(nil)
  }

  func contactPicker(_ picker: CNContactPickerViewController, didSelect contact: CNContact) {
    let fullName = [contact.givenName, contact.familyName]
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: " ")
    let phone = contact.phoneNumbers.first?.value.stringValue ?? ""
    finishPending([
      "name": fullName.isEmpty ? "Kontak" : fullName,
      "phone": phone
    ])
  }

  // MARK: - Helpers

  private func tempFile(prefix: String, ext: String) -> URL {
    let ts = Int(Date().timeIntervalSince1970 * 1000)
    let rand = Int.random(in: 1000...9999)
    return FileManager.default.temporaryDirectory
      .appendingPathComponent("\(prefix)_\(ts)_\(rand).\(ext)")
  }

  private func buildVideoResultMap(videoUrl: URL) -> [String: Any] {
    let asset = AVURLAsset(url: videoUrl)
    let seconds = CMTimeGetSeconds(asset.duration)
    let durationMs = seconds.isFinite && seconds > 0 ? Int(seconds * 1000.0) : 0
    if durationMs > 62_000 {
      return ["error": "DURATION_EXCEEDED", "durationMs": durationMs]
    }

    let attrs = try? FileManager.default.attributesOfItem(atPath: videoUrl.path)
    let fileSize = (attrs?[.size] as? NSNumber)?.intValue ?? 0

    var thumbPath = ""
    let generator = AVAssetImageGenerator(asset: asset)
    generator.appliesPreferredTrackTransform = true
    generator.maximumSize = CGSize(width: 512, height: 512)
    if let cgImage = try? generator.copyCGImage(at: CMTime(seconds: 0.2, preferredTimescale: 600), actualTime: nil),
       let thumbData = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.78) {
      let thumbUrl = tempFile(prefix: "laju_vthumb", ext: "jpg")
      if (try? thumbData.write(to: thumbUrl)) != nil {
        thumbPath = thumbUrl.path
      }
    }

    return [
      "path": videoUrl.path,
      "durationMs": durationMs,
      "fileSize": fileSize,
      "thumbnailPath": thumbPath
    ]
  }

  private func copyToPermanentAvatar(sourcePath: String) -> String? {
    let srcUrl = URL(fileURLWithPath: sourcePath)
    guard FileManager.default.fileExists(atPath: srcUrl.path),
          let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
      return nil
    }
    let avatarsDir = docs.appendingPathComponent("avatars", isDirectory: true)
    try? FileManager.default.createDirectory(at: avatarsDir, withIntermediateDirectories: true)
    let ext = srcUrl.pathExtension.isEmpty ? "jpg" : srcUrl.pathExtension
    let dest = avatarsDir.appendingPathComponent("avatar_\(Int(Date().timeIntervalSince1970 * 1000)).\(ext)")
    do {
      try FileManager.default.copyItem(at: srcUrl, to: dest)
      return dest.path
    } catch {
      return nil
    }
  }

  private func compressImageFile(path: String, maxDimension: CGFloat, quality: CGFloat) -> String? {
    guard let image = UIImage(contentsOfFile: path) else { return nil }
    let origSize = image.size
    let maxSide = max(origSize.width, origSize.height)
    let scale = maxSide > maxDimension ? (maxDimension / maxSide) : 1.0
    let targetSize = CGSize(width: origSize.width * scale, height: origSize.height * scale)

    let format = UIGraphicsImageRendererFormat()
    format.scale = 1.0
    let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
    let resized = renderer.image { _ in
      image.draw(in: CGRect(origin: .zero, size: targetSize))
    }
    guard let jpeg = resized.jpegData(compressionQuality: quality) else { return nil }
    let dest = tempFile(prefix: "laju_cmp", ext: "jpg")
    do {
      try jpeg.write(to: dest)
      return dest.path
    } catch {
      return nil
    }
  }

  private func saveImageBytesToPhotos(data: Data, result: @escaping FlutterResult) {
    guard let image = UIImage(data: data) else {
      result(false)
      return
    }
    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      guard status == .authorized || status == .limited else {
        DispatchQueue.main.async { result(false) }
        return
      }
      PHPhotoLibrary.shared().performChanges({
        PHAssetChangeRequest.creationRequestForAsset(from: image)
      }) { success, _ in
        DispatchQueue.main.async { result(success) }
      }
    }
  }

  private func fetchRecentMedia(limit: Int, result: @escaping FlutterResult) {
    DispatchQueue.global(qos: .userInitiated).async {
      let options = PHFetchOptions()
      options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
      options.fetchLimit = min(max(limit, 1), 40)
      let assets = PHAsset.fetchAssets(with: options)
      let manager = PHImageManager.default()
      let imgOpts = PHImageRequestOptions()
      imgOpts.isSynchronous = true
      imgOpts.deliveryMode = .fastFormat
      imgOpts.resizeMode = .fast

      var items: [[String: Any]] = []
      let thumbDir = FileManager.default.temporaryDirectory.appendingPathComponent("laju_recent_thumbs", isDirectory: true)
      try? FileManager.default.createDirectory(at: thumbDir, withIntermediateDirectories: true)

      assets.enumerateObjects { asset, _, _ in
        if asset.mediaType != .image && asset.mediaType != .video { return }
        let safeId = asset.localIdentifier.replacingOccurrences(of: "/", with: "_")
        let thumbUrl = thumbDir.appendingPathComponent("\(safeId).jpg")
        if !FileManager.default.fileExists(atPath: thumbUrl.path) {
          manager.requestImage(
            for: asset,
            targetSize: CGSize(width: 320, height: 320),
            contentMode: .aspectFill,
            options: imgOpts
          ) { img, _ in
            if let data = img?.jpegData(compressionQuality: 0.72) {
              try? data.write(to: thumbUrl)
            }
          }
        }
        guard FileManager.default.fileExists(atPath: thumbUrl.path) else { return }
        items.append([
          "id": asset.localIdentifier,
          "path": thumbUrl.path,
          "thumbnailPath": thumbUrl.path,
          "isVideo": asset.mediaType == .video,
          "durationMs": Int(asset.duration * 1000.0),
          "dateAdded": Int(asset.creationDate?.timeIntervalSince1970 ?? 0)
        ])
      }

      DispatchQueue.main.async {
        result(items)
      }
    }
  }

  private func resolveAssetToFile(localIdentifier: String, result: @escaping FlutterResult) {
    let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [localIdentifier], options: nil)
    guard let asset = fetch.firstObject else {
      result(nil)
      return
    }
    if asset.mediaType == .video {
      let opts = PHVideoRequestOptions()
      opts.isNetworkAccessAllowed = true
      opts.deliveryMode = .highQualityFormat
      PHImageManager.default().requestAVAsset(forVideo: asset, options: opts) { [weak self] avAsset, _, _ in
        guard let self = self else {
          DispatchQueue.main.async { result(nil) }
          return
        }
        if let urlAsset = avAsset as? AVURLAsset {
          let ext = urlAsset.url.pathExtension.isEmpty ? "mov" : urlAsset.url.pathExtension
          let dest = self.tempFile(prefix: "laju_status_vid", ext: ext)
          do {
            try FileManager.default.copyItem(at: urlAsset.url, to: dest)
            DispatchQueue.main.async { result(dest.path) }
            return
          } catch {}
        }
        if let avAsset = avAsset,
           let exporter = AVAssetExportSession(asset: avAsset, presetName: AVAssetExportPresetMediumQuality) {
          let dest = self.tempFile(prefix: "laju_status_vid", ext: "mp4")
          exporter.outputURL = dest
          exporter.outputFileType = .mp4
          exporter.exportAsynchronously {
            DispatchQueue.main.async {
              result(exporter.status == .completed ? dest.path : nil)
            }
          }
        } else {
          DispatchQueue.main.async { result(nil) }
        }
      }
    } else {
      let opts = PHImageRequestOptions()
      opts.isNetworkAccessAllowed = true
      opts.deliveryMode = .highQualityFormat
      PHImageManager.default().requestImageDataAndOrientation(for: asset, options: opts) { [weak self] data, _, _, _ in
        guard let self = self, let rawData = data else {
          DispatchQueue.main.async { result(nil) }
          return
        }
        let dest = self.tempFile(prefix: "laju_status_img", ext: "jpg")
        let finalData = UIImage(data: rawData)?.jpegData(compressionQuality: 0.9) ?? rawData
        do {
          try finalData.write(to: dest)
          DispatchQueue.main.async { result(dest.path) }
        } catch {
          DispatchQueue.main.async { result(nil) }
        }
      }
    }
  }
}
