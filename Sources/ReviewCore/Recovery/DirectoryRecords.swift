import Foundation

enum DirectoryRecords {
  static func entries(_ bytes: Data, kind: FATVolume.Kind, skipped: inout Int) throws
    -> [RecoveryEntry]
  {
    var result = [RecoveryEntry]()
    var longName: [Int] = []
    for i in stride(from: 0, through: bytes.count - 32, by: 32) {
      if i % 65536 == 0 { try Task.checkCancellation() }
      let type = bytes[i]
      if type == 0 { break }
      if kind == .exfat {
        guard type & 0x7f == 5 else { continue }
        if let file = exfat(bytes, at: i) {
          // macOS can leave one AppleDouble metadata entry per photo.
          // They are neither recoverable photos nor failed recoveries.
          if file.name.hasPrefix("._") { continue }
          if RecoveryEntry.valid(file.name) {
            result.append(file)
          } else if file.deleted {
            skipped += 1
          }
        } else if type == 5 {
          skipped += 1
        }
      } else if bytes[i + 11] == 0x0f {
        if longName.count == 20 { longName.removeAll() }
        longName.append(i)
      } else {
        defer { longName.removeAll(keepingCapacity: true) }
        guard bytes[i + 11] & 0xc8 == 0, type != 0x2e else { continue }
        let directory = bytes[i + 11] & 0x10 != 0
        guard let name = fatName(bytes, at: i, longName: longName),
          RecoveryEntry.valid(name)
        else { continue }
        let high = kind == .fat32 ? bytes.le16(i + 20) & 0xfff : 0
        result.append(
          RecoveryEntry(
            name: name, deleted: type == 0xe5, directory: directory,
            cluster: high << 16 | bytes.le16(i + 26), length: bytes.le32(i + 28),
            contiguous: false, date: RecoveryEntry.date(bytes, at: i + 22)))
      }
      if result.count > 100_000 { throw RecoveryError.tooLarge }
    }
    return result
  }

  private static func exfat(_ b: Data, at i: Int) -> RecoveryEntry? {
    let count = Int(b[i + 1]) + 1
    guard (3...19).contains(count), i + count * 32 <= b.count,
      b[i + 32] & 0x7f == 0x40, b[i + 33] & 1 == 1
    else { return nil }
    let length = Int(b[i + 35])
    guard length > 0, length <= (count - 2) * 15 else { return nil }
    // Deletion normally clears the in-use bits but preserves the original
    // checksum. Restore the bits only in the calculation, never on the card.
    var sum: UInt16 = 0
    for j in 0..<(count * 32) where j != 2 && j != 3 {
      let byte = b[i + j] | (j.isMultiple(of: 32) ? 0x80 : 0)
      sum = ((sum >> 1) | (sum << 15)) &+ UInt16(byte)
    }
    guard Int(sum) == b.le16(i + 2), let size = b.le64(i + 56),
      b.le64(i + 40) == size
    else { return nil }
    var utf16 = Data()
    for j in 0..<((length + 14) / 15) {
      let k = i + 64 + j * 32
      guard b[k] & 0x7f == 0x41 else { return nil }
      utf16.append(b[(k + 2)..<(k + 32)])
    }
    guard let name = String(data: utf16.prefix(length * 2), encoding: .utf16LittleEndian)
    else { return nil }
    return RecoveryEntry(
      name: name, deleted: b[i] == 5, directory: b[i + 4] & 16 != 0,
      cluster: b.le32(i + 52), length: size, contiguous: b[i + 33] & 2 != 0,
      date: RecoveryEntry.date(b, at: i + 12))
  }

  private static func fatName(_ b: Data, at i: Int, longName: [Int]) -> String? {
    let deleted = b[i] == 0xe5
    if let first = longName.first {
      let checksum = b[first + 13]
      var units = [UInt16]()
      for (index, start) in longName.reversed().enumerated() {
        let sequence = (index + 1) | (start == first ? 0x40 : 0)
        guard b[start] == (deleted ? 0xe5 : UInt8(sequence)),
          b[start + 13] == checksum, b[start + 12] == 0, b.le16(start + 26) == 0
        else { return nil }
        for offset in [1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30] {
          units.append(UInt16(b.le16(start + offset)))
        }
      }
      // A long name belongs to the following 8.3 entry. Work backwards
      // through its checksum because FAT overwrites the initial on delete.
      var initial = checksum
      for j in (1...10).reversed() {
        let rotated = initial &- b[i + j]
        initial = (rotated << 1) | (rotated >> 7)
      }
      guard deleted || initial == b[i] else { return nil }
      let name = units.prefix { $0 != 0 && $0 != 0xffff }
      return String(decoding: name, as: UTF16.self)
    }
    func part(_ start: Int, _ n: Int) -> String {
      var raw = Array(b[start..<(start + n)])
      if start == i && deleted { raw[0] = 0x5f }
      while raw.last == 32 { raw.removeLast() }
      return String(decoding: raw.map { (32...126).contains($0) ? $0 : 0x5f }, as: UTF8.self)
    }
    let stem = part(i, 8)
    let ext = part(i + 8, 3)
    guard !stem.isEmpty else { return nil }
    return ext.isEmpty ? stem : stem + "." + ext
  }
}
