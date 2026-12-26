import Foundation

package struct Shot: Identifiable, Equatable, Sendable {
  package let id: String
  package let files: [URL]
  package var preview: URL { files[0] }
  package var name: String { preview.deletingPathExtension().lastPathComponent }
  package var format: String {
    let raw = files.contains { $0.pathExtension.lowercased() == "raf" }
    if !raw { return "jpeg" }
    return files.count > 1 ? "raw + jpeg" : "raw"
  }
}

package enum Library {
  // Older exports use this marker too. Skip them when scanning their parent folder.
  static let marker = ".stillroom-export"

  package static func localID(_ url: URL) -> String {
    let base = url.deletingPathExtension()
    return base.deletingLastPathComponent().appendingPathComponent(
      base.lastPathComponent.lowercased()
    ).path
  }

  package static func scan(_ root: URL) throws -> [Shot] {
    let fm = FileManager.default
    var readError: Error?
    let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .isDirectoryKey]
    guard
      let walker = fm.enumerator(
        at: root, includingPropertiesForKeys: Array(keys),
        options: [.skipsHiddenFiles, .skipsPackageDescendants],
        errorHandler: { _, error in
          readError = error
          return false
        })
    else { throw CocoaError(.fileReadNoPermission) }
    var groups: [String: [String: [URL]]] = [:]
    for case let url as URL in walker {
      try Task.checkCancellation()
      let props = try url.resourceValues(forKeys: keys)
      if props.isSymbolicLink == true { continue }
      if props.isDirectory == true {
        if fm.fileExists(atPath: url.appendingPathComponent(marker).path) {
          walker.skipDescendants()
        }
        continue
      }
      let ext = url.pathExtension.lowercased()
      guard props.isRegularFile == true, ["jpg", "jpeg", "raf"].contains(ext) else { continue }
      let key = localID(url)
      groups[key, default: [:]][ext == "raf" ? "raw" : "jpeg", default: []].append(url)
    }
    if let readError { throw readError }
    return paired(groups)
  }

  static func paired(_ groups: [String: [String: [URL]]]) -> [Shot] {
    var shots: [Shot] = []
    for (key, group) in groups {
      let j = (group["jpeg"] ?? []).sorted { $0.path < $1.path }
      let r = (group["raw"] ?? []).sorted { $0.path < $1.path }
      for index in 0..<max(j.count, r.count) {
        let files = [j, r].compactMap { index < $0.count ? $0[index] : nil }
        shots.append(Shot(id: index == 0 ? key : files[0].path + "\u{0}extra", files: files))
      }
    }
    return shots.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
  }

  package enum Format: String, CaseIterable {
    case both = "all originals", jpeg = "jpeg only", raw = "raw only"
    package func files(_ shots: [Shot]) -> [URL] {
      shots.flatMap(\.files).filter {
        self == .both || ($0.pathExtension.lowercased() == "raf") == (self == .raw)
      }
    }
  }

  // A fresh directory per export keeps same-named frames in separate shoots intact.
  package static func export(
    _ files: [URL], from root: URL, to destination: URL,
    progress: (Int) -> Void
  ) throws -> URL {
    let fm = FileManager.default
    guard !files.isEmpty else { throw CocoaError(.fileNoSuchFile) }
    let folder = try outputFolder(in: destination)
    let prefix = root.standardizedFileURL.pathComponents
    for (index, file) in files.enumerated() {
      let path = file.standardizedFileURL.pathComponents
      guard file.isFileURL, path.starts(with: prefix), path.count > prefix.count,
        try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
      else { throw CocoaError(.fileReadUnknown) }
      let target = path.dropFirst(prefix.count).reduce(folder) { $0.appendingPathComponent($1) }
      try fm.createDirectory(
        at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
      try fm.copyItem(at: file, to: target)
      progress(index + 1)
    }
    return folder
  }

  package static func outputFolder(in destination: URL) throws -> URL {
    let fm = FileManager.default
    var folder = destination.appendingPathComponent("essa picks")
    var n = 1
    while fm.fileExists(atPath: folder.path) {
      n += 1
      folder = destination.appendingPathComponent("essa picks \(n)")
    }
    try fm.createDirectory(at: folder, withIntermediateDirectories: false)
    try Data().write(to: folder.appendingPathComponent(marker))
    return folder
  }
}
