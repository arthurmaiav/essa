import Foundation

struct RecoveryFile: Sendable {
  let path: [String]
  let size: Int
  let modified: Date?
  let ranges: [Range<Int>]
  let raw: Bool

  // A file may span any number of runs, including a backwards jump.
  func read(_ wanted: Range<Int>, from image: CardImage) throws -> Data {
    guard wanted.lowerBound >= 0, wanted.upperBound <= size else { throw RecoveryError.invalidFile }
    var data = Data()
    var offset = 0
    for run in ranges {
      let start = max(offset, wanted.lowerBound)
      let end = min(offset + run.count, wanted.upperBound)
      if start < end {
        let part = try image.read(run.lowerBound + (start - offset), end - start)
        if part.count == wanted.count { return part }
        data.append(part)
      }
      offset += run.count
      if offset >= wanted.upperBound { break }
    }
    guard data.count == wanted.count else { throw RecoveryError.invalidFile }
    return data
  }

  func previewRange(in image: CardImage) throws -> Range<Int>? {
    if !raw { return 0..<size }
    let header = try read(0..<92, from: image)
    guard let r = RAFPreview.range(header, size: Int64(size)) else { return nil }
    return Int(r.lowerBound)..<Int(r.upperBound)
  }

  func looksComplete(in image: CardImage) throws -> Bool {
    guard size >= (raw ? 108 : 4) else { return false }
    if raw {
      let header = try read(0..<108, from: image)
      func big(_ i: Int) -> Int { header[i..<(i + 4)].reduce(0) { $0 << 8 | Int($1) } }
      let previewEnd = big(84) + big(88)
      guard header.starts(with: "FUJIFILMCCD-RAW ".utf8), big(84) >= 108, big(88) > 2,
        previewEnd <= big(92), big(92) + big(96) <= big(100),
        big(104) > 0, big(100) + big(104) <= size
      else { return false }
      return try read(big(84)..<(big(84) + 3), from: image).elementsEqual([0xff, 0xd8, 0xff])
    }
    guard try read(0..<3, from: image).elementsEqual([0xff, 0xd8, 0xff]) else { return false }
    let tail = try read(max(0, size - 512)..<size, from: image)
    return tail.range(of: Data([0xff, 0xd9]), options: .backwards) != nil
  }
}

// Only indexed, unallocated files with a plausible header and length are
// offered for recovery. URLs are opaque handles, never filesystem paths.
package struct RecoveryLibrary: Sendable {
  let image: CardImage
  let files: [URL: RecoveryFile]
  package let shots: [Shot]
  package let skipped: Int
  package let fileSystem: String
  package var sourceKey: String { image.identity }
  package var backup: URL { image.url }
  package var fileCount: Int { files.count }

  package static func scan(_ url: URL, progress: (Int) -> Void = { _ in }) throws -> Self {
    let image = try CardImage(url)
    let scan = try RecoveryScan(image)
    let found = try scan.findFiles(progress: progress)
    try image.checkUnchanged()
    var files = [URL: RecoveryFile]()
    var groups = [String: [String: [URL]]]()
    for record in found {
      try Task.checkCancellation()
      var components = URLComponents()
      components.scheme = "essa-recovery"
      components.host = "backup"
      components.path = "/" + record.path.joined(separator: "/")
      components.query = "offset=\(record.ranges[0].lowerBound)"
      guard let url = components.url else { throw RecoveryError.invalidFile }
      files[url] = record
      let key = url.deletingPathExtension().path.lowercased()
      groups[key, default: [:]][record.raw ? "raw" : "jpeg", default: []].append(url)
    }
    // Two deletions can leave several records with the very same filename.
    // Offset and backup identity keep their votes and preview caches separate.
    let shots = Library.paired(groups).map { shot in
      Shot(id: image.identity + ":" + shot.preview.absoluteString, files: shot.files)
    }
    return Self(
      image: image, files: files, shots: shots,
      skipped: scan.skipped, fileSystem: scan.volume.kind.rawValue)
  }

  package func byteCount(_ urls: [URL]) -> Int {
    urls.reduce(0) { $0 + (files[$1]?.size ?? 0) }
  }

  package func previewData(for url: URL) throws -> Data {
    try image.checkUnchanged()
    guard let file = files[url], let range = try file.previewRange(in: image) else {
      throw RecoveryError.invalidFile
    }
    return try file.read(range, from: image)
  }
}
