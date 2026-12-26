import Foundation

// Remote URLs are opaque identifiers. Never pass them to the filesystem or a URL loader.
package struct CameraIndex {
  package let sourceKey: String
  package private(set) var paths: [URL: [String]] = [:]
  private var groups: [String: [String: [URL]]] = [:]
  private var changed: Set<String> = []
  private var signatures: [URL: String] = [:]

  package init(device: String) {
    sourceKey = "camera:" + Data(device.utf8).base64EncodedString()
  }

  package mutating func add(
    folders: [String], name: String, bytes: Int64, date: Date?, handle: UInt32
  ) -> URL? {
    let parts = folders + [name]
    guard
      parts.allSatisfy({
        !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\0")
      })
    else { return nil }
    var components = URLComponents()
    components.scheme = "stillroom-camera"
    components.host = "card"
    components.path = "/" + parts.joined(separator: "/")
    components.query = "object=\(handle)"
    guard let url = components.url, paths[url] == nil else { return nil }
    let ext = url.pathExtension.lowercased()
    guard ["jpg", "jpeg", "raf"].contains(ext) else { return nil }
    let stem = url.deletingPathExtension().lastPathComponent.lowercased()
    let key = (folders + [stem]).joined(separator: "/")
    groups[key, default: [:]][ext == "raf" ? "raw" : "jpeg", default: []].append(url)
    changed.insert(key)
    paths[url] = parts
    signatures[url] = "\(bytes)-\(date?.timeIntervalSince1970 ?? 0)"
    return url
  }

  package var shots: [Shot] { makeShots(groups) }

  // Re-pair only the filename stems touched by this batch, including any
  // previously published JPEG that has just acquired a RAF companion.
  package mutating func takeChanges() -> [Shot] {
    let updated = Dictionary(
      uniqueKeysWithValues: changed.compactMap { key in
        groups[key].map { (key, $0) }
      })
    changed.removeAll(keepingCapacity: true)
    return makeShots(updated)
  }

  private func makeShots(_ entries: [String: [String: [URL]]]) -> [Shot] {
    Library.paired(entries).map { entry in
      // Handles can change on every USB session. Include size and time to avoid
      // inheriting decisions after a card is cleared and numbering restarts.
      let identity = entry.files.map { $0.path + ":" + (signatures[$0] ?? "") }.joined(
        separator: "\0")
      return Shot(id: sourceKey + ":" + identity, files: entry.files)
    }
  }
}

package enum RAFPreview {
  // The RAF header identifies an embedded, camera-rendered JPEG. A malformed
  // offset must never turn a preview request into a full RAW transfer.
  package static func range(_ header: Data, size: Int64) -> Range<Int64>? {
    guard header.count >= 92, header.starts(with: "FUJIFILMCCD-RAW ".utf8) else { return nil }
    let bytes = Array(header.prefix(92))
    let offset = bytes[84..<88].reduce(Int64(0)) { ($0 << 8) | Int64($1) }
    let length = bytes[88..<92].reduce(Int64(0)) { ($0 << 8) | Int64($1) }
    guard offset >= 92, length > 0, length <= 12 * 1024 * 1024, offset + length < size else {
      return nil
    }
    return offset..<(offset + length)
  }
}
