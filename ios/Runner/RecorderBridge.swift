import Flutter
import UIKit

/// The recorder channel (org.dragonpilot.opview/recorder) on iOS: the methods MainActivity
/// answers on Android (RecorderService.kt, ScreenCapture.kt, ClipExporter.kt gather them there).
/// Screen recording is ReplayKit (ScreenRecorder.swift); Export's overlay is ClipExportSession.swift;
/// the videos land in Photos (PhotoLibrary.swift).
final class RecorderBridge {
  private let channel: FlutterMethodChannel
  private let recorder = ScreenRecorder()
  private let exporter = ClipExportSession()
  private let photos = PhotoLibrary()

  init(messenger: FlutterBinaryMessenger) {
    channel = FlutterMethodChannel(name: "org.dragonpilot.opview/recorder", binaryMessenger: messenger)
    recorder.onClipSaved = { [weak self] path, startMs, durationMs, bufferedMs in
      DispatchQueue.main.async {
        self?.channel.invokeMethod("clipSaved", arguments: [
          "path": path, "startMs": startMs, "durationMs": durationMs, "bufferedMs": bufferedMs,
        ])
      }
    }
    recorder.onClipFailed = { [weak self] message in
      DispatchQueue.main.async { self?.channel.invokeMethod("clipFailed", arguments: message) }
    }
    recorder.onCaptureEnded = { [weak self] in
      DispatchQueue.main.async { self?.channel.invokeMethod("captureEnded", arguments: nil) }
    }
    channel.setMethodCallHandler { [weak self] call, result in
      self?.handle(call, result)
    }
  }

  private func intArg(_ args: [String: Any], _ key: String, _ fallback: Int = 0) -> Int {
    (args[key] as? NSNumber)?.intValue ?? fallback
  }

  private func rectArg(_ args: [String: Any]) -> CGRect {
    CGRect(x: intArg(args, "x"), y: intArg(args, "y"), width: max(2, intArg(args, "w")), height: max(2, intArg(args, "h")))
  }

  /// the app's window in physical pixels: what the crop rects are measured in
  private static func windowPixels() -> CGSize {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
    guard let window else { return UIScreen.main.bounds.size.applying(CGAffineTransform(scaleX: UIScreen.main.scale, y: UIScreen.main.scale)) }
    let scale = window.screen.scale
    return CGSize(width: window.bounds.width * scale, height: window.bounds.height * scale)
  }

  private static func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
    var vc = window?.rootViewController
    while let presented = vc?.presentedViewController { vc = presented }
    return vc
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "start":
      // only the screen is recorded on iOS; "stream" (the camera track) is Android's
      guard (args["mode"] as? String ?? "screen") == "screen" else {
        result(false)
        return
      }
      let bufferMs = Int64(intArg(args, "bufferMs", 60000))
      recorder.start(bufferMs: bufferMs, crop: rectArg(args), windowPixels: Self.windowPixels()) { ok in
        DispatchQueue.main.async { result(ok) }
      }
    case "stop":
      recorder.stop()
      result(nil)
    case "setTrack":
      result(nil)
    case "isCapturing":
      result(recorder.isCapturing)
    case "setBuffer":
      recorder.setBuffer(Int64(intArg(args, "bufferMs", 60000)))
      result(nil)
    case "setCrop":
      recorder.setCrop(rectArg(args), windowPixels: Self.windowPixels())
      result(nil)
    case "setPaused":
      let paused = (args["paused"] as? Bool) ?? (call.arguments as? Bool) ?? false
      recorder.setPaused(paused, reason: args["reason"] as? String ?? "")
      result(nil)
    case "startClip":
      if let ms = recorder.startClip() {
        result(NSNumber(value: ms))
      } else {
        result(nil)
      }
    case "stopClip":
      recorder.stopClip()
      result(nil)
    case "clipDir":
      result(recorder.clipDirectory())
    case "saveToVideos":
      let path = args["path"] as? String ?? ""
      let name = args["name"] as? String ?? (path as NSString).lastPathComponent
      photos.save(fileURL: URL(fileURLWithPath: path), name: name) { res in
        DispatchQueue.main.async {
          switch res {
          case .success(let id): result(id)
          case .failure(let error): result(FlutterError(code: "save", message: error.localizedDescription, details: nil))
          }
        }
      }
    case "exportBegin":
      let video = URL(fileURLWithPath: args["video"] as? String ?? "")
      let w = intArg(args, "width", 1280), h = intArg(args, "height", 720), fps = intArg(args, "fps", 20)
      exporter.begin(video: video, outW: w, outH: h, fps: fps) { res in
        DispatchQueue.main.async {
          switch res {
          case .success: result(true)
          case .failure(let error): result(FlutterError(code: "export", message: error.localizedDescription, details: nil))
          }
        }
      }
    case "exportFrame":
      let tUs = Int64(intArg(args, "tUs"))
      let rect = rectArg(args)
      let rgba = (args["rgba"] as? FlutterStandardTypedData)?.data
      let ow = intArg(args, "ow"), oh = intArg(args, "oh")
      exporter.frame(tUs: tUs, rect: rect, rgba: rgba, ow: ow, oh: oh) { res in
        DispatchQueue.main.async {
          switch res {
          case .success: result(true)
          case .failure(let error): result(FlutterError(code: "export", message: error.localizedDescription, details: nil))
          }
        }
      }
    case "exportEnd":
      let name = args["name"] as? String ?? "RiView.mp4"
      let cancel = args["cancel"] as? Bool ?? false
      exporter.end(cancel: cancel) { [weak self] res in
        guard let self else { return }
        switch res {
        case .failure(let error):
          DispatchQueue.main.async { result(FlutterError(code: "export", message: error.localizedDescription, details: nil)) }
        case .success(let url):
          guard let url else {
            DispatchQueue.main.async { result(nil) }
            return
          }
          // the export mp4 stays in the caches so Share can hand it over afterwards
          self.photos.save(fileURL: url, name: name) { saved in
            DispatchQueue.main.async {
              switch saved {
              case .success(let id): result(id)
              case .failure(let error): result(FlutterError(code: "export", message: error.localizedDescription, details: nil))
              }
            }
          }
        }
      }
    case "videosExist":
      let uris = (call.arguments as? [Any])?.map { $0 as? String ?? "" } ?? []
      DispatchQueue.global(qos: .userInitiated).async {
        let there = self.photos.exists(uris)
        DispatchQueue.main.async { result(there) }
      }
    case "shareVideo":
      let uri = call.arguments as? String ?? ""
      let presenter = Self.topViewController()
      photos.share(uri: uri, presenter: presenter) { ok in
        DispatchQueue.main.async {
          if ok {
            result(true)
          } else {
            result(FlutterError(code: "share", message: "Could not share the video", details: nil))
          }
        }
      }
    case "openVideo":
      photos.open { ok in
        DispatchQueue.main.async {
          if ok {
            result(true)
          } else {
            result(FlutterError(code: "open", message: "Could not open Photos", details: nil))
          }
        }
      }
    default:
      result(FlutterMethodNotImplemented)
    }
  }
}
