import CryptoKit
import Darwin
import Foundation

package struct BackupProgress: Sendable {
  package let verifying: Bool
  package let bytes: Int
  package let total: Int
  package var fraction: Double { Double(bytes) / Double(total) }
}

// A backup is always a new, private folder. The card descriptor is supplied
// by the Mac card picker only after it has verified and unmounted the device.
package enum CardBackup {
  package static func create(
    reading source: FileHandle, size: Int, in destination: URL,
    progress: (BackupProgress) -> Void
  ) throws -> URL {
    let fd = source.fileDescriptor
    guard size > 0, size.isMultiple(of: 512), fcntl(fd, F_GETFL) & O_ACCMODE == O_RDONLY else {
      throw RecoveryError.invalidImage
    }
    let folder = try RecoveryWriter.folder("essa card backup", in: destination, bytes: size)
    let target = folder.appendingPathComponent("SD card.dd")
    let checksum: String
    do {
      checksum = try RecoveryWriter.write(target, size: size, readOnly: true) { _, count in
        var data = Data(count: count)
        try data.withUnsafeMutableBytes { buffer in
          guard let start = buffer.baseAddress else { throw RecoveryError.invalidImage }
          var offset = 0
          while offset < count {
            try Task.checkCancellation()
            let n = Darwin.read(fd, start + offset, count - offset)
            if n < 0 && errno == EINTR { continue }
            guard n > 0, n.isMultiple(of: 512) else { throw RecoveryError.invalidImage }
            offset += n
          }
        }
        return data
      } progress: {
        progress($0)
      }
    } catch {
      // Only an empty directory we just created can be removed by rmdir.
      _ = rmdir(folder.path)
      throw error
    }
    let manifest = folder.appendingPathComponent("SD card.sha256")
    do {
      try Data("\(checksum)  \(target.lastPathComponent)\n".utf8).write(
        to: manifest, options: .withoutOverwriting)
    } catch {
      // The card image is already complete. Keep it available for scanning.
      throw RecoveryError.manifest(target)
    }
    return target
  }
}

extension RecoveryLibrary {
  package func recover(
    _ selected: [URL], to destination: URL, progress: (Int) -> Void
  ) throws -> (URL, [URL: URL]) {
    try image.checkUnchanged()
    try Task.checkCancellation()
    guard !selected.isEmpty, Set(selected).count == selected.count,
      selected.allSatisfy({ files[$0] != nil })
    else { throw RecoveryError.invalidFile }
    let folder = try RecoveryWriter.folder(
      "essa recovered", in: destination, bytes: byteCount(selected))
    var copies = [URL: URL]()
    for (i, url) in selected.enumerated() {
      try Task.checkCancellation()
      try image.checkUnchanged()
      guard let file = files[url], let name = file.path.last,
        file.path.allSatisfy(RecoveryEntry.valid)
      else { throw RecoveryError.invalidFile }
      var parent = folder
      for part in file.path.dropLast() {
        parent = parent.appendingPathComponent(part, isDirectory: true)
        if mkdir(parent.path, 0o700) != 0 {
          var s = stat()
          guard errno == EEXIST, lstat(parent.path, &s) == 0, s.st_mode & S_IFMT == S_IFDIR
          else { throw RecoveryError.destination }
        }
      }
      let target = RecoveryWriter.unusedFile(name, in: parent)
      _ = try RecoveryWriter.write(target, size: file.size, readOnly: false) { offset, count in
        let bytes = try file.read(offset..<(offset + count), from: image)
        try image.checkUnchanged()
        return bytes
      } progress: { _ in
      }
      if let date = file.modified {
        try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: target.path)
      }
      copies[url] = target
      progress(i + 1)
    }
    return (folder, copies)
  }
}

private enum RecoveryWriter {
  static func folder(_ name: String, in destination: URL, bytes: Int) throws -> URL {
    try Task.checkCancellation()
    guard destination.isFileURL else { throw RecoveryError.destination }
    let dir = destination.resolvingSymlinksInPath()
    let info = try dir.resourceValues(forKeys: [
      .volumeAvailableCapacityKey, .volumeIsLocalKey, .volumeIsRemovableKey,
    ])
    guard info.volumeIsLocal == true, info.volumeIsRemovable == false else {
      throw RecoveryError.destination
    }
    if let capacity = info.volumeAvailableCapacity, capacity < bytes {
      throw RecoveryError.noSpace(bytes)
    }
    for n in 1...10000 {
      let url = dir.appendingPathComponent(n == 1 ? name : "\(name) \(n)", isDirectory: true)
      if mkdir(url.path, 0o700) == 0 { return url }
      guard errno == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
    throw RecoveryError.destination
  }

  static func unusedFile(_ name: String, in folder: URL) -> URL {
    let original = folder.appendingPathComponent(name)
    var target = original
    var n = 2
    while FileManager.default.fileExists(atPath: target.path) {
      let stem = original.deletingPathExtension().lastPathComponent
      target = folder.appendingPathComponent("\(stem) \(n).\(original.pathExtension)")
      n += 1
    }
    return target
  }

  // A partial file is never presented as a complete photo or usable card
  // image. Cancellation keeps previously verified files and no partial one.
  static func write(
    _ target: URL, size: Int, readOnly: Bool,
    read: (_ offset: Int, _ count: Int) throws -> Data,
    progress: (BackupProgress) -> Void
  ) throws -> String {
    let temp = target.deletingLastPathComponent().appendingPathComponent(".\(UUID()).partial")
    let fd = open(temp.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let output = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    defer {
      try? output.close()
      _ = unlink(temp.path)
    }
    func digest(verifying: Bool, block: (Int, Int) throws -> Data) throws -> SHA256.Digest {
      var hash = SHA256()
      var offset = 0
      var last = Date.distantPast
      while offset < size {
        try Task.checkCancellation()
        let count = min(4 << 20, size - offset)
        let data = try block(offset, count)
        guard data.count == count else { throw RecoveryError.verification }
        hash.update(data: data)
        offset += count
        if offset == size || Date().timeIntervalSince(last) > 0.15 {
          last = Date()
          progress(BackupProgress(verifying: verifying, bytes: offset, total: size))
        }
      }
      return hash.finalize()
    }
    let source = try digest(verifying: false) { offset, count in
      let data = try read(offset, count)
      try output.write(contentsOf: data)
      return data
    }
    try output.synchronize()
    if readOnly && fchmod(fd, 0o400) != 0 { throw RecoveryError.destination }
    try output.close()
    let saved = try CardImage(temp)
    guard saved.size == size, try digest(verifying: true, block: saved.read) == source else {
      throw RecoveryError.verification
    }
    try Task.checkCancellation()
    guard renamex_np(temp.path, target.path, UInt32(RENAME_EXCL)) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    return source.hex
  }
}
