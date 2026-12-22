import AVFoundation
import CoreGraphics
import Foundation

/// Export with the overlay drawn in: the counterpart of Android's ClipExporter.kt.
///
/// Dart drives it a frame at a time: for each output frame (20 a second) it draws the overlay
/// (clip_export.dart) and hands over the premultiplied RGBA pixels and where the camera image
/// goes. Here the clip is decoded with an AVAssetReader, the camera frame is drawn into
/// [rect], the overlay over it, and the result encoded to H.264 with an AVAssetWriter into an mp4
/// in the caches, which is then saved to Photos by PhotoLibrary.
final class ClipExportSession {
  private final class Job {
    let src: URL
    let out: URL
    let outW: Int
    let outH: Int
    let fps: Int
    let reader: AVAssetReader
    let output: AVAssetReaderTrackOutput
    let writer: AVAssetWriter
    let input: AVAssetWriterInput
    let adaptor: AVAssetWriterInputPixelBufferAdaptor

    var firstPtsUs: Int64 = -1
    var pendingBuffer: CVPixelBuffer?
    var pendingTimeUs: Int64 = 0
    var heldBuffer: CVPixelBuffer?
    var currentImage: CGImage?
    var readerDone = false
    var lastPtsUs: Int64 = -1
    var wroteFrames = false

    init(src: URL, out: URL, outW: Int, outH: Int, fps: Int) throws {
      self.src = src
      self.out = out
      self.outW = outW
      self.outH = outH
      self.fps = fps
      let asset = AVURLAsset(url: src)
      guard let track = asset.tracks(withMediaType: .video).first else {
        throw RecorderError("no video in \(src.lastPathComponent)")
      }
      reader = try AVAssetReader(asset: asset)
      output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
      output.alwaysCopiesSampleData = false
      guard reader.canAdd(output) else { throw RecorderError("cannot read the clip") }
      reader.add(output)
      guard reader.startReading() else { throw reader.error ?? RecorderError("cannot read the clip") }

      try? FileManager.default.removeItem(at: out)
      writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
      let compression: [String: Any] = [
        AVVideoAverageBitRateKey: outH > 720 ? 10_000_000 : 6_000_000,
        AVVideoExpectedSourceFrameRateKey: fps,
        AVVideoMaxKeyFrameIntervalKey: fps,
        AVVideoMaxKeyFrameIntervalDurationKey: 1,
        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        AVVideoAllowFrameReorderingKey: false,
      ]
      let settings: [String: Any] = [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: outW,
        AVVideoHeightKey: outH,
        AVVideoCompressionPropertiesKey: compression,
      ]
      input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
      input.expectsMediaDataInRealTime = false
      let attrs: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: outW,
        kCVPixelBufferHeightKey as String: outH,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
      ]
      adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
      guard writer.canAdd(input) else { throw RecorderError("cannot write the export") }
      writer.add(input)
      guard writer.startWriting() else { throw writer.error ?? RecorderError("cannot write the export") }
      writer.startSession(atSourceTime: .zero)
    }

    /// decode until the frame showing is the last one at or before [tUs] (half a frame of slack)
    func advance(to tUs: Int64) {
      let slack = 500_000 / Int64(fps)
      while true {
        if let pending = pendingBuffer {
          if currentImage != nil && pendingTimeUs > tUs + slack { return }
          show(pending)
          pendingBuffer = nil
          continue
        }
        if readerDone { return }
        guard let sample = output.copyNextSampleBuffer() else {
          readerDone = true
          return
        }
        let pts = CMSampleBufferGetPresentationTimeStamp(sample)
        guard pts.isValid, let pb = CMSampleBufferGetImageBuffer(sample) else { continue }
        let t = Int64((CMTimeGetSeconds(pts) * 1_000_000).rounded())
        if firstPtsUs < 0 { firstPtsUs = t }
        pendingBuffer = pb
        pendingTimeUs = t - firstPtsUs
      }
    }

    private func show(_ buffer: CVPixelBuffer) {
      heldBuffer = buffer
      currentImage = Self.cgImage(from: buffer)
    }

    static func cgImage(from pb: CVPixelBuffer) -> CGImage? {
      CVPixelBufferLockBaseAddress(pb, .readOnly)
      defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
      let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
      guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
      let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
      guard let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { return nil }
      return ctx.makeImage()
    }

    /// one output frame at [tUs] from the clip's start: the camera into [rect], [rgba] over it
    func frame(tUs: Int64, rect: CGRect, rgba: Data?, ow: Int, oh: Int) throws {
      advance(to: tUs)
      var tries = 0
      while !input.isReadyForMoreMediaData && writer.status == .writing && tries < 5000 {
        Thread.sleep(forTimeInterval: 0.002)
        tries += 1
      }
      guard writer.status == .writing else { throw writer.error ?? RecorderError("the encoder stopped") }
      var pb: CVPixelBuffer?
      if let pool = adaptor.pixelBufferPool {
        CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb)
      }
      if pb == nil {
        let attrs: [String: Any] = [
          kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
          kCVPixelBufferWidthKey as String: outW,
          kCVPixelBufferHeightKey as String: outH,
          kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ]
        CVPixelBufferCreate(kCFAllocatorDefault, outW, outH, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
      }
      guard let out = pb else { throw RecorderError("no frame buffer") }
      CVPixelBufferLockBaseAddress(out, [])
      defer { CVPixelBufferUnlockBaseAddress(out, []) }
      guard let base = CVPixelBufferGetBaseAddress(out) else { throw RecorderError("no frame buffer") }
      let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
      guard let ctx = CGContext(data: base, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(out),
                                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { throw RecorderError("no frame buffer") }
      ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
      ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
      if let image = currentImage, rect.width > 0, rect.height > 0 {
        // rect comes from the top left; Quartz's origin is bottom left
        ctx.draw(image, in: CGRect(x: rect.minX, y: CGFloat(outH) - rect.minY - rect.height, width: rect.width, height: rect.height))
      }
      if let rgba, ow > 0, oh > 0, rgba.count >= ow * oh * 4, let overlay = Self.overlayImage(rgba, ow, oh) {
        ctx.draw(overlay, in: CGRect(x: 0, y: 0, width: outW, height: outH))
      }
      let pts = max(tUs, lastPtsUs + 1000)
      if !adaptor.append(out, withPresentationTime: CMTime(value: pts, timescale: 1_000_000)) {
        throw writer.error ?? RecorderError("the encoder stopped")
      }
      wroteFrames = true
      lastPtsUs = pts
    }

    /// the overlay pixels (premultiplied RGBA, top row first) as an image
    static func overlayImage(_ rgba: Data, _ w: Int, _ h: Int) -> CGImage? {
      guard let provider = CGDataProvider(data: rgba as CFData) else { return nil }
      let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue)
      return CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info, provider: provider, decode: nil,
                     shouldInterpolate: false, intent: .defaultIntent)
    }

    func finish() throws {
      input.markAsFinished()
      if writer.status == .writing {
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
      }
      guard wroteFrames, writer.status == .completed else {
        throw writer.error ?? RecorderError("nothing was exported")
      }
    }

    func cancel() {
      reader.cancelReading()
      if writer.status == .writing { writer.cancelWriting() }
      try? FileManager.default.removeItem(at: out)
    }
  }

  private let queue = DispatchQueue(label: "org.dragonpilot.opview.clipexport")
  private var job: Job?

  func begin(video: URL, outW: Int, outH: Int, fps: Int, completion: @escaping (Result<Void, Error>) -> Void) {
    queue.async {
      self.job?.cancel()
      self.job = nil
      do {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("exports", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let out = dir.appendingPathComponent("\(UUID().uuidString).mp4")
        let j = try Job(src: video, out: out, outW: max(2, outW / 2 * 2), outH: max(2, outH / 2 * 2), fps: max(1, fps))
        self.job = j
        completion(.success(()))
      } catch {
        completion(.failure(error))
      }
    }
  }

  func frame(tUs: Int64, rect: CGRect, rgba: Data?, ow: Int, oh: Int, completion: @escaping (Result<Void, Error>) -> Void) {
    queue.async {
      guard let j = self.job else {
        completion(.failure(RecorderError("not exporting")))
        return
      }
      do {
        try j.frame(tUs: tUs, rect: rect, rgba: rgba, ow: ow, oh: oh)
        completion(.success(()))
      } catch {
        completion(.failure(error))
      }
    }
  }

  /// finish the export; the mp4 to save (kept for Share), or nil when cancelled
  func end(cancel: Bool, completion: @escaping (Result<URL?, Error>) -> Void) {
    queue.async {
      guard let j = self.job else {
        completion(.success(nil))
        return
      }
      self.job = nil
      if cancel {
        j.cancel()
        completion(.success(nil))
        return
      }
      do {
        try j.finish()
        completion(.success(j.out))
      } catch {
        completion(.failure(error))
      }
    }
  }
}
