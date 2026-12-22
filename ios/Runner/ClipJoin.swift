import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation

struct RecorderError: LocalizedError {
  let message: String
  init(_ message: String) { self.message = message }
  var errorDescription: String? { message }
}

/// copy the samples of [parts] one after the other into [out]; returns the length (µs).
/// Every segment file starts at zero and on a keyframe (its own writer), so each part is placed at
/// [startsUs] from the first part. Samples are copied as they are, never re-encoded or dropped.
func joinSegments(parts: [URL], startsUs: [Int64], out: URL) throws -> Int64 {
  guard !parts.isEmpty else { throw RecorderError("no video") }
  try? FileManager.default.removeItem(at: out)
  let writer = try AVAssetWriter(outputURL: out, fileType: .mp4)
  var formatHint: CMFormatDescription?
  for part in parts {
    let asset = AVURLAsset(url: part)
    if let track = asset.tracks(withMediaType: .video).first, let fmt = track.formatDescriptions.first {
      formatHint = fmt as! CMFormatDescription
      break
    }
  }
  let input = AVAssetWriterInput(mediaType: .video, outputSettings: nil, sourceFormatHint: formatHint)
  input.expectsMediaDataInRealTime = false
  guard writer.canAdd(input) else { throw RecorderError("cannot write the clip") }
  writer.add(input)
  guard writer.startWriting() else { throw writer.error ?? RecorderError("cannot write the clip") }
  writer.startSession(atSourceTime: .zero)

  var endUs: Int64 = 0
  var frameUs: Int64 = 33_333
  var wrote = false
  for (i, part) in parts.enumerated() {
    let asset = AVURLAsset(url: part)
    guard let track = asset.tracks(withMediaType: .video).first else { continue }
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
    output.alwaysCopiesSampleData = false
    guard reader.canAdd(output) else { continue }
    reader.add(output)
    guard reader.startReading() else { throw reader.error ?? RecorderError("cannot read a segment") }
    var offsetUs: Int64 = i == 0 ? 0 : (startsUs[i] - startsUs[0])
    if i > 0 && offsetUs <= endUs { offsetUs = endUs + frameUs }
    var partFirst: Int64 = -1
    var prev: Int64 = -1
    while let sample = output.copyNextSampleBuffer() {
      let pts = CMSampleBufferGetPresentationTimeStamp(sample)
      // the reader also hands over empty buffers (format description, end of track): no sample in them
      guard pts.isValid, CMSampleBufferGetNumSamples(sample) > 0, CMSampleBufferGetTotalSampleSize(sample) > 0 else { continue }
      let t = Int64((CMTimeGetSeconds(pts) * 1_000_000).rounded())
      if partFirst < 0 { partFirst = t }
      if prev >= 0 && t > prev { frameUs = min(t - prev, 200_000) }
      prev = t
      let at = offsetUs + (t - partFirst)
      var tries = 0
      while !input.isReadyForMoreMediaData && writer.status == .writing && tries < 2000 {
        Thread.sleep(forTimeInterval: 0.002)
        tries += 1
      }
      if writer.status != .writing { break }
      if let retimed = retimeSample(sample, ptsUs: at), input.append(retimed) {
        wrote = true
        endUs = max(endUs, at)
      }
    }
    reader.cancelReading()
  }
  input.markAsFinished()
  if writer.status == .writing {
    let sem = DispatchSemaphore(value: 0)
    writer.finishWriting { sem.signal() }
    sem.wait()
  }
  guard wrote, writer.status == .completed else {
    throw writer.error ?? RecorderError("no video")
  }
  return endUs
}

private func retimeSample(_ sample: CMSampleBuffer, ptsUs: Int64) -> CMSampleBuffer? {
  var timing = CMSampleTimingInfo(
    duration: CMSampleBufferGetDuration(sample),
    presentationTimeStamp: CMTime(value: ptsUs, timescale: 1_000_000),
    decodeTimeStamp: .invalid)
  var out: CMSampleBuffer?
  let status = CMSampleBufferCreateCopyWithNewTiming(allocator: kCFAllocatorDefault, sampleBuffer: sample, sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &out)
  return status == noErr ? out : nil
}

/// a frame from 1 s in (or the first) as the Gallery's thumbnail; missing is fine
func writeThumbnail(video: URL, to out: URL) {
  let asset = AVURLAsset(url: video)
  let generator = AVAssetImageGenerator(asset: asset)
  generator.appliesPreferredTrackTransform = true
  var image: CGImage?
  if let img = try? generator.copyCGImage(at: CMTime(seconds: 1, preferredTimescale: 600), actualTime: nil) {
    image = img
  } else if let img = try? generator.copyCGImage(at: .zero, actualTime: nil) {
    image = img
  }
  guard let cg = image else { return }
  let w = 480
  let h = max(1, Int((CGFloat(cg.height) * CGFloat(w) / CGFloat(max(1, cg.width))).rounded()))
  guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
  ctx.interpolationQuality = .high
  ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
  guard let scaled = ctx.makeImage(),
        let dest = CGImageDestinationCreateWithURL(out as CFURL, "public.jpeg" as CFString, 1, nil) else { return }
  CGImageDestinationAddImage(dest, scaled, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
  CGImageDestinationFinalize(dest)
}
