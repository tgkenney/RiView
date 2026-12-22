import AVFoundation
import CoreImage
import CoreMedia
import ReplayKit
import UIKit

/// Screen recording on iOS: the counterpart of Android's ScreenCapture.kt.
///
/// ReplayKit mirrors the screen; each video frame is cropped to the camera area the Dart side
/// sends, scaled and encoded to H.264 by an AVAssetWriter into short segment files (each a fresh
/// writer, so every segment starts on a keyframe). While no clip is running only the last
/// [bufferMs] is kept; a clip is the segments from that far back to the stop, joined into one mp4
/// without re-encoding (AVAssetReader -> AVAssetWriter passthrough, as joinSegments in Kotlin).
/// A clip stops by itself at 5:00. While the camera view is covered the clip shows the last
/// frame dimmed with a "Recording paused" card.
final class ScreenRecorder {
  static let maxClipUs: Int64 = 5 * 60 * 1_000_000
  static let segmentUs: Int64 = 10 * 1_000_000
  static let maxWidth = 1280
  static let bitRate = 4_000_000
  static let frameRate = 30
  static let keepAliveMs = 200

  var onClipSaved: ((String, Int64, Int64, Int64) -> Void)?
  var onClipFailed: ((String) -> Void)?
  var onCaptureEnded: (() -> Void)?

  private let queue = DispatchQueue(label: "org.dragonpilot.opview.screenrecorder")
  private let joinQueue = DispatchQueue(label: "org.dragonpilot.opview.screenrecorder.join", qos: .utility)
  private let ciContext = CIContext(options: [.cacheIntermediates: false])

  private let clipsDir: URL
  private let segDir: URL

  // -- all below: touched on `queue` only --

  private var capturing = false
  private var bufferUs: Int64 = 60_000 * 1000
  /// the camera area in physical pixels inside the app's window
  private var crop: CGRect = .zero
  /// the app's window in physical pixels, to map [crop] onto ReplayKit's frame
  private var windowPixels: CGSize = .zero
  private var outW = 0
  private var outH = 0

  private var epoch: CFTimeInterval = 0
  private var timer: DispatchSourceTimer?
  private var lastAppendWall: CFTimeInterval = 0
  private var starting = false
  private var generation = 0

  private var paused = false
  private var pausedReason = ""
  private var lastFrame: CVPixelBuffer?
  private var pausedFrame: CVPixelBuffer?

  // the segment files
  private var current: Segment?
  private var closed: [Closed] = []
  private var held = Set<URL>()  // being joined into a clip: not to be pruned
  private var counter = 0
  private var latestUs: Int64 = -1  // the newest frame written; clip times are all in it
  private var clipFromUs: Int64 = -1  // first frame time of the running clip, or -1
  private var clipTapUs: Int64 = 0
  private var startAtNextFrame = false
  private var stopRequested = false

  init() {
    let fm = FileManager.default
    let support = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? fm.urls(for: .documentDirectory, in: .userDomainMask)[0]
    clipsDir = support.appendingPathComponent("clips", isDirectory: true)
    segDir = fm.temporaryDirectory.appendingPathComponent("rec_segments", isDirectory: true)
    try? fm.createDirectory(at: clipsDir, withIntermediateDirectories: true)
    try? fm.createDirectory(at: segDir, withIntermediateDirectories: true)
    var dir = clipsDir
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? dir.setResourceValues(values)
  }

  /// the folder clips are saved in (created if needed)
  func clipDirectory() -> String {
    try? FileManager.default.createDirectory(at: clipsDir, withIntermediateDirectories: true)
    return clipsDir.path
  }

  var isCapturing: Bool { queue.sync { capturing } }

  // -- what the app tells it (called on the main thread) --

  /// keep [bufferMs] ready, recording [crop] (physical pixels in the app's window, which is
  /// [windowPixels] big). False when ReplayKit refused or is not available
  func start(bufferMs: Int64, crop: CGRect, windowPixels: CGSize, completion: @escaping (Bool) -> Void) {
    let gen: Int = queue.sync {
      self.bufferUs = bufferMs * 1000
      self.crop = crop
      self.windowPixels = windowPixels
      if capturing {
        pruneLocked()
        return -1
      }
      resetLocked()
      outW = 0
      outH = 0
      let w = max(2, crop.width), h = max(2, crop.height)
      let scale = min(1.0, Double(Self.maxWidth) / Double(w))
      outW = max(2, (Int(w * scale) / 2) * 2)
      outH = max(2, (Int(h * scale) / 2) * 2)
      starting = true
      return generation
    }
    if gen < 0 {
      completion(true)
      return
    }

    let recorder = RPScreenRecorder.shared()
    recorder.isMicrophoneEnabled = false
    recorder.startCapture(handler: { [weak self] sampleBuffer, sampleType, error in
      guard let self, sampleType == .video, error == nil else { return }
      let now = CACurrentMediaTime()
      // ReplayKit's buffer is only valid during the callback: handle it before returning
      self.queue.sync { self.handleVideoLocked(sampleBuffer, now: now) }
    }, completionHandler: { [weak self] error in
      guard let self else { return }
      self.queue.async {
        // stopped, or started again, while ReplayKit was starting: this one is stale
        guard self.generation == gen, self.starting else { return }
        self.starting = false
        if error != nil {
          self.resetLocked()
          DispatchQueue.main.async { completion(false) }
          return
        }
        self.capturing = true
        self.epoch = CACurrentMediaTime()
        self.lastAppendWall = 0
        self.startTimerLocked()
        DispatchQueue.main.async { completion(true) }
      }
    })
  }

  func stop() {
    let pending: Bool = queue.sync {
      let was = capturing || starting
      resetLocked()
      return was
    }
    if pending {
      DispatchQueue.main.async {
        RPScreenRecorder.shared().stopCapture { _ in }
      }
    }
  }

  func setBuffer(_ ms: Int64) {
    queue.async {
      self.bufferUs = ms * 1000
      self.pruneLocked()
    }
  }

  func setCrop(_ crop: CGRect, windowPixels: CGSize) {
    queue.async {
      self.crop = crop
      self.windowPixels = windowPixels
    }
  }

  /// cover the clip with the paused card, saying [reason] ("Gallery open"), or lift it
  func setPaused(_ value: Bool, reason: String) {
    queue.async {
      if value {
        if !self.paused || reason != self.pausedReason {
          self.pausedReason = reason
          self.pausedFrame = self.makePausedFrameLocked()
        }
        self.paused = true
      } else {
        self.paused = false
        self.pausedFrame = nil
      }
    }
  }

  /// start a clip with what is buffered; returns how much from before now it includes (ms)
  func startClip() -> Int64? {
    queue.sync {
      guard capturing else { return nil }
      return startClipLocked()
    }
  }

  func stopClip() {
    queue.async { self.stopClipLocked() }
  }

  // -- the capture --

  private func startTimerLocked() {
    timer?.cancel()
    let t = DispatchSource.makeTimerSource(queue: queue)
    t.schedule(deadline: .now() + .milliseconds(Self.keepAliveMs), repeating: .milliseconds(Self.keepAliveMs), leeway: .milliseconds(20))
    t.setEventHandler { [weak self] in self?.tickLocked() }
    timer = t
    t.resume()
  }

  private func nowUs(_ now: CFTimeInterval) -> Int64 {
    Int64(max(0, (now - epoch) * 1_000_000))
  }

  /// ReplayKit video frame, on `queue`
  private func handleVideoLocked(_ sampleBuffer: CMSampleBuffer, now: CFTimeInterval) {
    guard capturing, !paused else { return }
    guard let source = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
    guard let out = renderLocked(source) else { return }
    lastFrame = out
    appendFrameLocked(out, nowUs: nowUs(now))
  }

  /// every 200 ms: while paused the paused card keeps the timeline going; on a still screen the
  /// last frame is written again, so the clip's length follows the wall clock and segments rotate
  private func tickLocked() {
    guard capturing else { return }
    let now = CACurrentMediaTime()
    if paused {
      guard let template = pausedFrame, let copy = copyOfLocked(template) else { return }
      appendFrameLocked(copy, nowUs: nowUs(now))
      return
    }
    if now - lastAppendWall >= Double(Self.keepAliveMs) / 1000.0, let last = lastFrame, let copy = copyOfLocked(last) {
      appendFrameLocked(copy, nowUs: nowUs(now))
    }
  }

  /// crop the ReplayKit frame to the camera area, scaled to the output size
  private func renderLocked(_ source: CVPixelBuffer) -> CVPixelBuffer? {
    let srcW = CVPixelBufferGetWidth(source), srcH = CVPixelBufferGetHeight(source)
    guard srcW > 0, srcH > 0, outW > 0, outH > 0, windowPixels.width > 0, windowPixels.height > 0 else { return nil }
    let sx = CGFloat(srcW) / windowPixels.width
    let sy = CGFloat(srcH) / windowPixels.height
    var x = crop.minX * sx, y = crop.minY * sy, w = crop.width * sx, h = crop.height * sy
    x = min(max(0, x), CGFloat(srcW) - 2)
    y = min(max(0, y), CGFloat(srcH) - 2)
    w = min(max(2, w), CGFloat(srcW) - x)
    h = min(max(2, h), CGFloat(srcH) - y)
    // CIImage's origin is bottom-left
    let ciCrop = CGRect(x: x, y: CGFloat(srcH) - y - h, width: w, height: h)
    let image = CIImage(cvPixelBuffer: source)
      .cropped(to: ciCrop)
      .transformed(by: CGAffineTransform(translationX: -ciCrop.minX, y: -ciCrop.minY))
      .transformed(by: CGAffineTransform(scaleX: CGFloat(outW) / w, y: CGFloat(outH) / h))
    guard let out = makeBufferLocked(usePool: true) else { return nil }
    ciContext.render(image, to: out, bounds: CGRect(x: 0, y: 0, width: outW, height: outH), colorSpace: CGColorSpaceCreateDeviceRGB())
    return out
  }

  private func bufferAttributes() -> [String: Any] {
    [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey as String: outW,
      kCVPixelBufferHeightKey as String: outH,
      kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
    ]
  }

  private func makeBufferLocked(usePool: Bool) -> CVPixelBuffer? {
    var pb: CVPixelBuffer?
    if usePool, let pool = current?.adaptor.pixelBufferPool {
      CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pb)
    }
    if pb == nil {
      CVPixelBufferCreate(kCFAllocatorDefault, outW, outH, kCVPixelFormatType_32BGRA, bufferAttributes() as CFDictionary, &pb)
    }
    return pb
  }

  private func copyOfLocked(_ source: CVPixelBuffer) -> CVPixelBuffer? {
    guard let dst = makeBufferLocked(usePool: true) else { return nil }
    CVPixelBufferLockBaseAddress(source, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
    CVPixelBufferLockBaseAddress(dst, [])
    defer { CVPixelBufferUnlockBaseAddress(dst, []) }
    guard let s = CVPixelBufferGetBaseAddress(source), let d = CVPixelBufferGetBaseAddress(dst) else { return nil }
    let srcRow = CVPixelBufferGetBytesPerRow(source), dstRow = CVPixelBufferGetBytesPerRow(dst)
    let rowBytes = min(srcRow, dstRow)
    let h = min(CVPixelBufferGetHeight(source), CVPixelBufferGetHeight(dst))
    for y in 0..<h {
      memcpy(d + y * dstRow, s + y * srcRow, rowBytes)
    }
    return dst
  }

  /// the paused frame: the last camera frame dimmed, with the "Recording paused" card in the middle
  private func makePausedFrameLocked() -> CVPixelBuffer? {
    guard outW > 0, outH > 0, let out = makeBufferLocked(usePool: false) else { return nil }
    CVPixelBufferLockBaseAddress(out, [])
    defer { CVPixelBufferUnlockBaseAddress(out, []) }
    guard let base = CVPixelBufferGetBaseAddress(out) else { return nil }
    let w = outW, h = outH
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    guard let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(out),
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { return nil }
    ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    if let last = lastFrame, let image = cgImage(from: last) {
      ctx.saveGState()
      ctx.setAlpha(0.35)
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      ctx.restoreGState()
    }
    // the card, in UIKit's top-left coordinates
    ctx.saveGState()
    ctx.translateBy(x: 0, y: CGFloat(h))
    ctx.scaleBy(x: 1, y: -1)
    UIGraphicsPushContext(ctx)
    let cw = max(CGFloat(200), CGFloat(w) * 0.5)
    let ch = cw * 0.24
    let card = CGRect(x: (CGFloat(w) - cw) / 2, y: (CGFloat(h) - ch) / 2, width: cw, height: ch)
    UIColor(white: 20.0 / 255.0, alpha: 217.0 / 255.0).setFill()
    UIBezierPath(roundedRect: card, cornerRadius: ch * 0.18).fill()
    let bar = ch * 0.09
    let top = card.minY + ch * 0.3
    let barH = ch - 2 * ch * 0.3
    let left = card.minX + ch * 0.32
    UIColor.white.setFill()
    UIBezierPath(roundedRect: CGRect(x: left, y: top, width: bar, height: barH), cornerRadius: bar / 4).fill()
    UIBezierPath(roundedRect: CGRect(x: left + bar * 2.2, y: top, width: bar, height: barH), cornerRadius: bar / 4).fill()
    let textX = left + bar * 3.2 + ch * 0.22
    let textW = card.maxX - textX - ch * 0.1
    let titleStyle = NSMutableParagraphStyle()
    titleStyle.lineBreakMode = .byClipping
    ("Recording paused" as NSString).draw(in: CGRect(x: textX, y: card.minY + ch * 0.26, width: textW, height: ch * 0.34), withAttributes: [
      .font: UIFont.boldSystemFont(ofSize: ch * 0.3),
      .foregroundColor: UIColor.white,
      .paragraphStyle: titleStyle,
    ])
    let timeFormatter = DateFormatter()
    timeFormatter.locale = Locale(identifier: "en_US_POSIX")
    timeFormatter.dateFormat = "h:mm a"
    let time = timeFormatter.string(from: Date())
    let sub = pausedReason.isEmpty ? time : "\(pausedReason) · \(time)"
    (sub as NSString).draw(in: CGRect(x: textX, y: card.minY + ch * 0.62, width: textW, height: ch * 0.24), withAttributes: [
      .font: UIFont.systemFont(ofSize: ch * 0.16),
      .foregroundColor: UIColor(white: 191.0 / 255.0, alpha: 1),
      .paragraphStyle: titleStyle,
    ])
    UIGraphicsPopContext()
    ctx.restoreGState()
    return out
  }

  private func cgImage(from pb: CVPixelBuffer) -> CGImage? {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
    guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    guard let ctx = CGContext(data: base, width: w, height: h, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(pb),
                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: info) else { return nil }
    return ctx.makeImage()
  }

  // -- segments and clips --

  private func appendFrameLocked(_ buffer: CVPixelBuffer, nowUs: Int64) {
    let t: Int64 = latestUs < 0 ? max(0, nowUs) : max(nowUs, latestUs + 1000)
    if startAtNextFrame {
      clipFromUs = t
      clipTapUs = t
      startAtNextFrame = false
    }
    if clipFromUs >= 0 && t - clipFromUs >= Self.maxClipUs { stopRequested = true }
    let boundary = current == nil || t - (current?.firstUs ?? t) >= Self.segmentUs || (stopRequested && clipFromUs >= 0)
    if boundary {
      closeCurrentLocked()
      if stopRequested && clipFromUs >= 0 { finishClipLocked() }
      current = openSegmentLocked(firstUs: t)
    }
    guard let seg = current else { return }
    if !seg.input.isReadyForMoreMediaData {
      if seg.samples == 0 { abandonSegmentLocked(seg) }
      return
    }
    let rel = CMTime(value: t - seg.firstUs, timescale: 1_000_000)
    if seg.adaptor.append(buffer, withPresentationTime: rel) {
      seg.lastUs = t
      seg.samples += 1
      latestUs = t
      lastAppendWall = CACurrentMediaTime()
    } else {
      let message = seg.writer.error?.localizedDescription ?? "the encoder stopped"
      if seg.samples == 0 { abandonSegmentLocked(seg) }
      onClipFailed?("Could not record the screen: \(message)")
    }
  }

  private func abandonSegmentLocked(_ seg: Segment) {
    if current === seg { current = nil }
    if seg.writer.status == .writing || seg.writer.status == .unknown { seg.writer.cancelWriting() }
    try? FileManager.default.removeItem(at: seg.url)
  }

  private func openSegmentLocked(firstUs: Int64) -> Segment? {
    guard outW > 0, outH > 0 else { return nil }
    let url = segDir.appendingPathComponent("seg_\(counter).mp4")
    counter += 1
    try? FileManager.default.removeItem(at: url)
    guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else { return nil }
    let compression: [String: Any] = [
      AVVideoAverageBitRateKey: Self.bitRate,
      AVVideoExpectedSourceFrameRateKey: Self.frameRate,
      AVVideoMaxKeyFrameIntervalKey: Self.frameRate * 2,
      AVVideoMaxKeyFrameIntervalDurationKey: 2,
      AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
      AVVideoAllowFrameReorderingKey: false,
    ]
    let settings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: outW,
      AVVideoHeightKey: outH,
      AVVideoCompressionPropertiesKey: compression,
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.expectsMediaDataInRealTime = true
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: bufferAttributes())
    guard writer.canAdd(input) else { return nil }
    writer.add(input)
    guard writer.startWriting() else { return nil }
    writer.startSession(atSourceTime: .zero)
    return Segment(url: url, writer: writer, input: input, adaptor: adaptor, firstUs: firstUs, lastUs: firstUs)
  }

  private func closeCurrentLocked() {
    guard let seg = current else { return }
    current = nil
    seg.input.markAsFinished()
    if seg.writer.status == .writing {
      let sem = DispatchSemaphore(value: 0)
      seg.writer.finishWriting { sem.signal() }
      sem.wait()
    }
    if seg.samples > 0 && seg.writer.status == .completed {
      closed.append(Closed(url: seg.url, firstUs: seg.firstUs, lastUs: seg.lastUs))
    } else {
      if seg.writer.status == .writing { seg.writer.cancelWriting() }
      try? FileManager.default.removeItem(at: seg.url)
    }
    pruneLocked()
  }

  /// keep the segments a clip could still need: all of them during a clip, else enough to cover the buffer
  private func pruneLocked() {
    if clipFromUs >= 0 { return }
    guard let newest = closed.last?.lastUs else { return }
    if bufferUs <= 0 {
      closed.removeAll { c in
        if held.contains(c.url) { return false }
        try? FileManager.default.removeItem(at: c.url)
        return true
      }
      return
    }
    let keepFrom = newest - bufferUs
    while closed.count > 1 && closed[1].firstUs <= keepFrom {
      let old = closed.removeFirst()
      if !held.contains(old.url) { try? FileManager.default.removeItem(at: old.url) }
    }
  }

  private func startClipLocked() -> Int64 {
    if clipFromUs >= 0 { return max(0, clipTapUs - clipFromUs) / 1000 }
    stopRequested = false
    if latestUs < 0 {
      // nothing encoded yet (the capture has just started): the clip starts with the first frame
      clipFromUs = 0
      clipTapUs = 0
      startAtNextFrame = true
      return 0
    }
    let nowUs = latestUs
    if bufferUs <= 0 {
      // no buffer: the clip starts from now; finish the running segment so earlier frames stay out
      closeCurrentLocked()
    }
    let first = closed.first?.firstUs ?? current?.firstUs ?? nowUs
    clipFromUs = min(max(first, nowUs - bufferUs), nowUs)
    clipTapUs = nowUs
    return max(0, clipTapUs - clipFromUs) / 1000
  }

  private func stopClipLocked() {
    guard clipFromUs >= 0 else { return }
    closeCurrentLocked()
    finishClipLocked()
  }

  /// the segments since the clip began: join them into one mp4 on the join queue
  private func finishClipLocked() {
    guard clipFromUs >= 0 else { return }
    let parts = closed.filter { $0.lastUs >= clipFromUs }
    held.formUnion(parts.map { $0.url })
    let first = parts.first?.firstUs ?? clipFromUs
    let startWallMs = Int64((Date().timeIntervalSince1970 * 1000).rounded()) - max(0, latestUs - first) / 1000
    let urls = parts.map { $0.url }
    let starts = parts.map { $0.firstUs }
    let bufferedUs = max(0, clipTapUs - first)
    clipFromUs = -1
    stopRequested = false
    if urls.isEmpty {
      onClipFailed?("Could not save the clip: no video")
      return
    }
    let dir = clipsDir
    joinQueue.async { [weak self] in
      let out = dir.appendingPathComponent("\(startWallMs).mp4")
      do {
        let durationUs = try joinSegments(parts: urls, startsUs: starts, out: out)
        writeThumbnail(video: out, to: dir.appendingPathComponent("\(startWallMs).jpg"))
        self?.onClipSaved?(out.path, startWallMs, durationUs / 1000, bufferedUs / 1000)
      } catch {
        self?.onClipFailed?("Could not save the clip: \(error.localizedDescription)")
      }
      self?.queue.async { self?.releaseHeldLocked(urls) }
    }
  }

  private func releaseHeldLocked(_ urls: [URL]) {
    held.subtract(urls)
    let inBuffer = Set(closed.map { $0.url })
    for url in urls where !inBuffer.contains(url) {
      try? FileManager.default.removeItem(at: url)
    }
    pruneLocked()
  }

  /// stop and let go of everything (stop, or a failed capture start)
  private func resetLocked() {
    timer?.cancel()
    timer = nil
    capturing = false
    starting = false
    generation += 1
    clipFromUs = -1
    startAtNextFrame = false
    stopRequested = false
    closeCurrentLocked()
    closed.removeAll { !held.contains($0.url) }
    // every segment file not being joined into a clip right now goes (left over from a crash too)
    if let files = try? FileManager.default.contentsOfDirectory(at: segDir, includingPropertiesForKeys: nil) {
      for f in files where !held.contains(f) { try? FileManager.default.removeItem(at: f) }
    }
    if held.isEmpty { counter = 0 }
    paused = false
    pausedReason = ""
    lastFrame = nil
    pausedFrame = nil
    latestUs = -1
    lastAppendWall = 0
  }
}

/// a segment file being written
private final class Segment {
  let url: URL
  let writer: AVAssetWriter
  let input: AVAssetWriterInput
  let adaptor: AVAssetWriterInputPixelBufferAdaptor
  let firstUs: Int64
  var lastUs: Int64
  var samples = 0

  init(url: URL, writer: AVAssetWriter, input: AVAssetWriterInput, adaptor: AVAssetWriterInputPixelBufferAdaptor, firstUs: Int64, lastUs: Int64) {
    self.url = url
    self.writer = writer
    self.input = input
    self.adaptor = adaptor
    self.firstUs = firstUs
    self.lastUs = lastUs
  }
}

/// a finished segment file
private struct Closed {
  let url: URL
  let firstUs: Int64
  let lastUs: Int64
}
