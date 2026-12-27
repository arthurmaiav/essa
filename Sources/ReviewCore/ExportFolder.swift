import Darwin
import Foundation

// The name is a single child of the directory chosen in the Mac folder picker.
package struct ExportFolder: Equatable, Sendable {
  package static let picks = Self("essa picks")
  package static let recovered = Self("essa recovered")

  package let name: String

  package init(_ draft: String) {
    name =
      draft.trimmingCharacters(in: .whitespacesAndNewlines)
      .precomposedStringWithCanonicalMapping
  }

  package var problem: String? {
    if name.isEmpty { return "enter a folder name." }
    if name.hasPrefix(".") { return "choose a name that doesn’t start with a dot." }
    if name.contains("/") || name.contains(":") || name.contains("\\") {
      return "use a name without slashes, backslashes or colons."
    }
    if name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
      || name.rangeOfCharacter(from: .newlines) != nil
    {
      return "keep the folder name on one line without control characters."
    }
    // Reserve room for a space and up to five digits on a name collision.
    if name.utf8.count > 249 { return "choose a shorter folder name." }
    return nil
  }

  func create(in parent: URL, permissions: mode_t) throws -> URL {
    guard parent.isFileURL, problem == nil else { throw CocoaError(.fileWriteInvalidFileName) }
    // Create atomically. An existing folder, file or link is always left alone.
    for number in 1...10_000 {
      try Task.checkCancellation()
      let child = number == 1 ? name : "\(name) \(number)"
      let url = parent.appendingPathComponent(child, isDirectory: true)
      if mkdir(url.path, permissions) == 0 { return url }
      guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    throw CocoaError(.fileWriteFileExists)
  }
}
