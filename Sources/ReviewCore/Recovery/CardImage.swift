import CryptoKit
import Darwin
import Foundation

package enum RecoveryError: LocalizedError, Equatable {
  case unsupported, invalidImage, changed, damaged, tooLarge
  case noSpace(Int)
  case verification, invalidFile
  case unsupportedLayout, destination
  case manifest(URL)

  package var errorDescription: String? {
    switch self {
    case .unsupported:
      return
        "choose a raw card backup with an exfat or fat filesystem. compressed and encrypted images can’t be scanned."
    case .invalidImage:
      return "choose a complete, uncompressed card image. essa can’t read this file as a card."
    case .changed:
      return "the backup changed during recovery. reopen it to scan again."
    case .damaged:
      return
        "the card’s directory is incomplete or damaged. keep the backup for another recovery tool."
    case .tooLarge:
      return "this card’s directory is too large to scan safely."
    case .noSpace(let bytes):
      return
        "choose a disk with at least \(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)) free."
    case .verification:
      return "the saved data didn’t match the source. check the destination disk and try again."
    case .invalidFile:
      return "one of the selected photos is incomplete or no longer available."
    case .unsupportedLayout:
      return "use a backup of a single photo partition or a card with one supported partition."
    case .destination:
      return
        "choose a folder on your mac or a local fixed drive. essa won’t save recovery files on removable media."
    case .manifest:
      return "the backup passed verification, but essa couldn’t save the separate checksum file."
    }
  }
}

// Immutable descriptor, shared by the scanner, independent preview queues and export.
// pread never changes a shared file position, and a replaced path cannot redirect reads.
final class CardImage: @unchecked Sendable {
  let url: URL
  let size: Int
  let identity: String
  private let handle: FileHandle
  private let original: stat

  init(_ url: URL) throws {
    guard url.isFileURL else { throw RecoveryError.invalidImage }
    let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    var s = stat()
    guard fstat(fd, &s) == 0, s.st_mode & S_IFMT == S_IFREG, s.st_size > 0 else {
      throw RecoveryError.invalidImage
    }
    self.url = url
    handle = file
    original = s
    size = Int(s.st_size)
    let key = "\(s.st_dev)/\(s.st_ino)/\(size)/\(s.st_mtimespec.tv_sec)/\(s.st_mtimespec.tv_nsec)"
    identity = "recovery:" + SHA256.hash(data: Data(key.utf8)).hex
  }

  func checkUnchanged() throws {
    var s = stat()
    guard fstat(handle.fileDescriptor, &s) == 0, s.st_size == original.st_size,
      s.st_mtimespec.tv_sec == original.st_mtimespec.tv_sec,
      s.st_mtimespec.tv_nsec == original.st_mtimespec.tv_nsec
    else { throw RecoveryError.changed }
  }

  func read(_ offset: Int, _ count: Int) throws -> Data {
    try Task.checkCancellation()
    guard offset >= 0, count >= 0, count <= size, offset <= size - count else {
      throw RecoveryError.invalidImage
    }
    var bytes = Data(count: count)
    try bytes.withUnsafeMutableBytes { buffer in
      guard let start = buffer.baseAddress else { return }
      var done = 0
      while done < count {
        let n = pread(handle.fileDescriptor, start + done, count - done, off_t(offset + done))
        if n < 0 && errno == EINTR { continue }
        guard n > 0 else { throw RecoveryError.invalidImage }
        done += n
      }
    }
    return bytes
  }
}

extension Digest {
  var hex: String { map { String(format: "%02x", $0) }.joined() }
}

// Only called on complete sectors, table pages or directory entries of known length.
extension Data {
  func le16(_ i: Int) -> Int { Int(self[i]) | Int(self[i + 1]) << 8 }
  func le32(_ i: Int) -> Int { le16(i) | le16(i + 2) << 16 }
  func le64(_ i: Int) -> Int? {
    let high = le32(i + 4)
    return high <= Int.max >> 32 ? le32(i) | high << 32 : nil
  }
}

// Read only the allocation table pages we touch. The table for a large card
// can be hundreds of megabytes even when there are only a few deleted files.
final class CardTable {
  let offset: Int
  let count: Int
  private let image: CardImage
  private var page = Data()
  private var base = -1

  init(_ image: CardImage, offset: Int, count: Int) {
    self.image = image
    self.offset = offset
    self.count = count
  }

  func value(at index: Int, width: Int) throws -> Int {
    guard index >= 0, index <= count - width else { throw RecoveryError.damaged }
    if base < 0 || index < base || index - base > page.count - width {
      base = index / 65536 * 65536
      // One extra byte for a FAT12 entry crossing a page boundary.
      page = try image.read(offset + base, min(65537, count - base))
    }
    let i = index - base
    if width == 1 { return Int(page[i]) }
    return width == 2 ? page.le16(i) : page.le32(i)
  }
}

struct RecoveryEntry {
  let name: String
  let deleted: Bool
  let directory: Bool
  let cluster: Int
  let length: Int
  let contiguous: Bool
  let date: Date?

  static func valid(_ name: String) -> Bool {
    !name.isEmpty && !name.hasPrefix(".") && !name.hasSuffix(".") && !name.hasSuffix(" ")
      && name.utf8.count <= 240 && name.rangeOfCharacter(from: .controlCharacters) == nil
      && !name.contains("/") && !name.contains(":") && !name.contains("\\")
  }

  static func date(_ data: Data, at i: Int) -> Date? {
    let t = data.le32(i)
    guard t != 0 else { return nil }
    let parts = DateComponents(
      year: 1980 + (t >> 25), month: (t >> 21) & 15, day: (t >> 16) & 31,
      hour: (t >> 11) & 31, minute: (t >> 5) & 63, second: (t & 31) * 2)
    let calendar = Calendar(identifier: .gregorian)
    return parts.isValidDate(in: calendar) ? calendar.date(from: parts) : nil
  }
}
