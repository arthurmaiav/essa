import ImageIO
import ReviewCore
import SwiftUI

// Keep the current frame independent of thumbnail traffic. Cancel queued work
// when a cell leaves the screen, and bound decoded memory by byte cost.
private actor Decoder {
  static let small = Decoder(megabytes: 60)
  static let large = Decoder(megabytes: 200)
  private let cache = NSCache<NSString, CGImage>()
  init(megabytes: Int) { cache.totalCostLimit = megabytes * 1024 * 1024 }

  func image(_ shot: Shot, pixels: Int, generation: Int, recovery: RecoveryLibrary?) -> CGImage? {
    guard !Task.isCancelled else { return nil }
    let key = "\(generation)/\(pixels)/\(shot.id)" as NSString
    if let hit = cache.object(forKey: key) { return hit }
    for file in shot.files {
      let frame: CGImage? = autoreleasepool {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        let source: CGImageSource?
        if let recovery {
          guard let bytes = try? recovery.previewData(for: file), !Task.isCancelled else {
            return nil
          }
          source = CGImageSourceCreateWithData(bytes as CFData, options)
        } else {
          guard file.isFileURL else { return nil }
          source = CGImageSourceCreateWithURL(file as CFURL, options)
        }
        guard let source else { return nil }
        let raw = recovery == nil && file.pathExtension.lowercased() == "raf"
        let thumbnail: [CFString: Any] = [
          raw
            ? kCGImageSourceCreateThumbnailFromImageIfAbsent
            : kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: pixels,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail as CFDictionary)
      }
      if let frame {
        cache.setObject(frame, forKey: key, cost: frame.bytesPerRow * frame.height)
        return frame
      }
    }
    return nil
  }
}

struct Photo: View {
  let shot: Shot
  let generation: Int
  let pixels: Int
  var fill = true
  var next: Shot?
  var camera: Camera?
  var recovery: RecoveryLibrary?
  var scanning = false
  @State private var frame: CGImage?
  @State private var failed = false

  var body: some View {
    GeometryReader { proxy in
      ZStack {
        if let frame {
          Image(decorative: frame, scale: 1)
            .resizable().aspectRatio(contentMode: fill ? .fill : .fit)
        } else if failed {
          Image(systemName: "photo.badge.exclamationmark").foregroundStyle(.secondary)
          if !fill { Text("preview unavailable · \(shot.name.lowercased())").offset(y: 32) }
        } else {
          ProgressView().controlSize(.small)
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
      .clipped()
    }
    .task(
      id: "\(generation)/\(shot.id)/\(pixels)/\(scanning)",
      priority: fill ? .utility : .userInitiated
    ) {
      failed = false
      frame = nil
      if !shot.preview.isFileURL && recovery == nil {
        // Use a warm filmstrip preview immediately while fetching the larger frame.
        if !fill {
          frame =
            camera?.cachedPreview(shot, large: true) ?? camera?.cachedPreview(shot, large: false)
        }
        let preview = await camera?.preview(shot, large: !fill)
        guard !Task.isCancelled else { return }
        frame = preview ?? frame
        // Some devices defer requests until enumeration finishes. The changed
        // scan state restarts this task and retries any uncached requests.
        failed = frame == nil && !scanning
        return
      }
      let result = await (fill ? Decoder.small : Decoder.large).image(
        shot, pixels: pixels, generation: generation, recovery: recovery)
      guard !Task.isCancelled else { return }
      frame = result
      failed = result == nil
      if let next, !fill, pixels == 2400 {
        // Give rapid arrow navigation priority over speculative decoding.
        try? await Task.sleep(for: .milliseconds(65))
        guard !Task.isCancelled else { return }
        _ = await Decoder.large.image(
          next, pixels: pixels, generation: generation, recovery: recovery)
      }
    }
  }
}
