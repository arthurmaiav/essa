import Foundation

final class RecoveryScan {
  let volume: FATVolume
  private(set) var skipped = 0
  private var visited = Set<Int>()
  private var bitmap = Data()
  private var directoryBudget = 128 << 20
  private var clusterBudget = 32_000_000
  private var runBudget = 500_000

  init(_ image: CardImage) throws {
    volume = try FATVolume(image)
  }

  private func free(_ c: Int) throws -> Bool {
    if volume.kind != .exfat { return try volume.next(c) == 0 }
    let bit = c - 2
    guard bit >= 0, bit / 8 < bitmap.count else { throw RecoveryError.damaged }
    return bitmap[bit / 8] & (1 << (bit % 8)) == 0
  }

  // Active directories use the FAT, or a contiguous extent on exFAT. A
  // deleted FAT directory with its chain cleared only gives us one cluster.
  private func directory(_ first: Int, size: Int, contiguous: Bool, deleted: Bool) throws -> Data {
    var result = Data()
    var c = first
    guard size <= directoryBudget else { throw RecoveryError.tooLarge }
    repeat {
      guard volume.contains(c) else { throw RecoveryError.damaged }
      if deleted, try !free(c) { throw RecoveryError.damaged }
      guard visited.insert(c).inserted else { throw RecoveryError.damaged }
      let count = size > 0 ? min(size - result.count, volume.clusterBytes) : volume.clusterBytes
      guard count <= directoryBudget, result.count + count <= 32 << 20 else {
        throw RecoveryError.tooLarge
      }
      directoryBudget -= count
      result.append(try volume.image.read(volume.offset(c), count))
      if result.count == size { break }
      c = contiguous ? c + 1 : try volume.next(c)
      if deleted && c == 0 { break }
    } while c != -1
    guard size == 0 || result.count == size else { throw RecoveryError.damaged }
    return result
  }

  private func readBitmap(_ root: Data) throws {
    for i in stride(from: 0, through: root.count - 32, by: 32) {
      if root[i] == 0 { break }
      guard root[i] == 0x81, Int(root[i + 1] & 1) == volume.activeTable else { continue }
      let required = (volume.clusterCount + 7) / 8
      guard let size = root.le64(i + 24), size >= required else { throw RecoveryError.damaged }
      bitmap = try directory(root.le32(i + 20), size: required, contiguous: false, deleted: false)
      return
    }
    throw RecoveryError.damaged
  }

  private func file(_ entry: RecoveryEntry, path: [String], raw: Bool) throws -> RecoveryFile? {
    guard entry.length > 0, entry.length <= (raw ? 512 : 128) << 20 else { return nil }
    var runs = [Range<Int>]()
    var remaining = entry.length
    var c = entry.cluster
    while remaining > 0 {
      if clusterBudget % 1024 == 0 { try Task.checkCancellation() }
      guard clusterBudget > 0, runBudget > 0 else { throw RecoveryError.tooLarge }
      clusterBudget -= 1
      guard volume.contains(c), !visited.contains(c), try free(c) else { return nil }
      let start = volume.offset(c)
      let count = min(remaining, volume.clusterBytes)
      if let last = runs.last, last.upperBound == start {
        runs[runs.count - 1] = last.lowerBound..<(start + count)
      } else {
        runBudget -= 1
        runs.append(start..<(start + count))
      }
      remaining -= count
      if remaining > 0 {
        // Older FAT clears the allocation links on delete. Only try an
        // uninterrupted span of free clusters. Never skip past a live file.
        c = entry.contiguous || volume.kind != .exfat ? c + 1 : try volume.next(c)
      }
    }
    let file = RecoveryFile(
      path: path + [entry.name], size: entry.length, modified: entry.date,
      ranges: runs, raw: raw)
    return try file.looksComplete(in: volume.image) ? file : nil
  }

  func findFiles(progress: (Int) -> Void) throws -> [RecoveryFile] {
    let root: Data
    if let range = volume.fixedRoot {
      root = try volume.image.read(range.lowerBound, range.count)
    } else {
      root = try directory(volume.root, size: 0, contiguous: false, deleted: false)
    }
    if volume.kind == .exfat { try readBitmap(root) }
    var candidates = [(RecoveryEntry, [String], Bool)]()
    func visit(_ directoryData: Data, path: [String], deleted: Bool) throws {
      guard path.count <= 16 else { throw RecoveryError.tooLarge }
      let entries = try DirectoryRecords.entries(
        directoryData, kind: volume.kind, skipped: &skipped)
      for entry in entries {
        try Task.checkCancellation()
        let erased = deleted || entry.deleted
        if entry.directory {
          if entry.name.hasPrefix(".") || entry.name.lowercased() == "system volume information" {
            continue
          }
          if volume.kind == .exfat && entry.length == 0 { continue }
          do {
            let data = try directory(
              entry.cluster, size: entry.length, contiguous: entry.contiguous,
              deleted: erased)
            try visit(data, path: path + [entry.name], deleted: erased)
          } catch RecoveryError.damaged {
            // A recycled subdirectory must not hide other camera folders.
            skipped += 1
          }
        } else if erased {
          let ext = (entry.name as NSString).pathExtension.lowercased()
          if ["jpg", "jpeg", "raf"].contains(ext) {
            guard candidates.count < 100_000 else { throw RecoveryError.tooLarge }
            candidates.append((entry, path, ext == "raf"))
          }
        }
      }
    }
    try visit(root, path: [], deleted: false)

    var found = [RecoveryFile]()
    for (idx, candidate) in candidates.enumerated() {
      try Task.checkCancellation()
      if idx.isMultiple(of: 32) { progress(found.count) }
      if let file = try file(candidate.0, path: candidate.1, raw: candidate.2) {
        found.append(file)
      } else {
        skipped += 1
      }
    }
    // A cyclic chain or two deleted records claiming the same bytes are
    // ambiguous. Do not offer either as an intact original.
    let runs = found.enumerated().flatMap { i, file in file.ranges.map { ($0, i) } }
      .sorted { $0.0.lowerBound < $1.0.lowerBound }
    var end = -1
    var owner = 0
    var conflicts = Set<Int>()
    for (run, i) in runs {
      if run.lowerBound < end {
        conflicts.insert(owner)
        conflicts.insert(i)
      }
      if run.upperBound > end {
        end = run.upperBound
        owner = i
      }
    }
    skipped += conflicts.count
    return found.enumerated().compactMap { conflicts.contains($0.offset) ? nil : $0.element }
  }
}
