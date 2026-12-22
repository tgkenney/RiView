import Foundation
import Photos
import UIKit

/// Export's destination on iOS: the Photos library, in place of Android's Videos › RiView.
/// A saved video is named by its Photos local identifier (Dart keeps it in the clip's sidecar);
/// "still there" asks Photos, Share hands the file to the share sheet, Open opens Photos.
final class PhotoLibrary {
  /// Photos local identifiers -> the video file they were saved from, for Share
  private var files: [String: URL] = [:]
  private let lock = NSLock()
  private let queue = DispatchQueue(label: "org.dragonpilot.opview.photos")

  private static func failure(_ message: String) -> Error { RecorderError(message) }

  /// add the video at [fileURL] to Photos as [name]; its local identifier
  func save(fileURL: URL, name: String, completion: @escaping (Result<String, Error>) -> Void) {
    guard FileManager.default.fileExists(atPath: fileURL.path) else {
      completion(.failure(Self.failure("the video is missing")))
      return
    }
    PHPhotoLibrary.requestAuthorization(for: .addOnly) { status in
      guard status == .authorized || status == .limited else {
        completion(.failure(Self.failure("Photos access is needed to save clips. Allow it in Settings > Privacy & Security > Photos")))
        return
      }
      var identifier: String?
      PHPhotoLibrary.shared().performChanges({
        let request = PHAssetCreationRequest.forAsset()
        let options = PHAssetResourceCreationOptions()
        options.originalFilename = name
        request.addResource(with: .video, fileURL: fileURL, options: options)
        identifier = request.placeholderForCreatedAsset?.localIdentifier
      }, completionHandler: { ok, error in
        if ok, let id = identifier {
          self.lock.lock()
          self.files[id] = fileURL
          self.lock.unlock()
          completion(.success(id))
        } else {
          completion(.failure(error ?? Self.failure("Photos refused the video")))
        }
      })
    }
  }

  /// for each identifier from save: whether it is still in Photos. Reading Photos needs full
  /// access; with RiView's add-only permission there is no way to ask (and asking would prompt
  /// for the whole library), so they all count as there: "can't tell, keep them"
  func exists(_ uris: [String]) -> [Bool] {
    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    guard status == .authorized || status == .limited else {
      return uris.map { _ in true }
    }
    let assets = PHAsset.fetchAssets(withLocalIdentifiers: uris, options: nil)
    var found = Set<String>()
    assets.enumerateObjects { asset, _, _ in found.insert(asset.localIdentifier) }
    return uris.map { found.contains($0) }
  }

  /// the exported video as a file to share: the one saved from, or written out of Photos
  private func fileURL(for uri: String, completion: @escaping (URL?) -> Void) {
    lock.lock()
    let known = files[uri]
    lock.unlock()
    if let known, FileManager.default.fileExists(atPath: known.path) {
      completion(known)
      return
    }
    // after a relaunch the file is gone: read the video back out of Photos (needs read access)
    func extract() {
      let assets = PHAsset.fetchAssets(withLocalIdentifiers: [uri], options: nil)
      guard let asset = assets.firstObject,
            let resource = PHAssetResource.assetResources(for: asset).first(where: { $0.type == .video || $0.type == .fullSizeVideo }) else {
        completion(nil)
        return
      }
      let out = FileManager.default.temporaryDirectory.appendingPathComponent("share-\(UUID().uuidString).mp4")
      queue.async {
        PHAssetResourceManager.default().writeData(for: resource, toFile: out, options: nil) { error in
          DispatchQueue.main.async { completion(error == nil ? out : nil) }
        }
      }
    }
    let status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
    if status == .authorized || status == .limited {
      extract()
    } else if status == .notDetermined {
      // the user asked to share it: now is the time to ask for the library
      PHPhotoLibrary.requestAuthorization(for: .readWrite) { newStatus in
        DispatchQueue.main.async {
          if newStatus == .authorized || newStatus == .limited {
            extract()
          } else {
            completion(nil)
          }
        }
      }
    } else {
      completion(nil)
    }
  }

  /// the share sheet with the exported video, from [presenter]
  func share(uri: String, presenter: UIViewController?, completion: @escaping (Bool) -> Void) {
    fileURL(for: uri) { url in
      guard let url, let presenter else {
        completion(false)
        return
      }
      let sheet = UIActivityViewController(activityItems: [url], applicationActivities: nil)
      if let pop = sheet.popoverPresentationController {
        pop.sourceView = presenter.view
        pop.sourceRect = CGRect(x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 0, height: 0)
        pop.permittedArrowDirections = []
      }
      presenter.present(sheet, animated: true) { completion(true) }
    }
  }

  /// the Photos app (it has no public link to one asset; photos-redirect opens the app)
  func open(completion: @escaping (Bool) -> Void) {
    guard let url = URL(string: "photos-redirect://") else {
      completion(false)
      return
    }
    UIApplication.shared.open(url, options: [:]) { ok in completion(ok) }
  }
}
