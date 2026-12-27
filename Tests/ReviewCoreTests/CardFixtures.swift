import Foundation

// Small byte-for-byte filesystem fixtures. No disk devices, mounts or
// original camera files are used by the tests.
extension Data {
  mutating func put(_ value: Int, at i: Int, width: Int = 4, bigEndian: Bool = false) {
    for k in 0..<width {
      self[i + (bigEndian ? width - 1 - k : k)] = UInt8(truncatingIfNeeded: value >> (k * 8))
    }
  }

  mutating func put(_ bytes: Data, at i: Int) {
    replaceSubrange(i..<(i + bytes.count), with: bytes)
  }

  static func jpeg(_ count: Int = 800, fill: UInt8 = 1) -> Data {
    Data([0xff, 0xd8, 0xff, 0xe0]) + Data(repeating: fill, count: count - 6) + Data([0xff, 0xd9])
  }

  static var raf: Data {
    var bytes = Data(count: 980)
    bytes.put(Data("FUJIFILMCCD-RAW ".utf8), at: 0)
    for (i, value) in [128, 100, 228, 20, 248, 732].enumerated() {
      bytes.put(value, at: 84 + i * 4, bigEndian: true)
    }
    bytes.put(.jpeg(100), at: 128)
    return bytes
  }

  func partitioned(gpt: Bool = false) -> Data {
    var header = Data(count: 8 * 512)
    header.put(0xaa55, at: 510, width: 2)
    header[450] = gpt ? 0xee : 0x07
    header.put(gpt ? 1 : 8, at: 454)
    header.put(count / 512 + (gpt ? 7 : 0), at: 458)
    if gpt {
      header.put(Data("EFI PART".utf8), at: 512)
      header.put(2, at: 512 + 72)
      header.put(4, at: 512 + 80)
      header.put(128, at: 512 + 84)
      header.put(
        Data([
          0xa2, 0xa0, 0xd0, 0xeb, 0xe5, 0xb9, 0x33, 0x44, 0x87, 0xc0, 0x68, 0xb6, 0xb7, 0x26, 0x99,
          0xc7,
        ]), at: 1024)
      header.put(8, at: 1024 + 32)
      header.put(7 + count / 512, at: 1024 + 40)
    }
    return header + self
  }
}

struct ExFAT {
  var data = Data(count: (25 + 64) * 512)
  static let fat = 24 * 512
  static let root = 25 * 512
  static let bitmap = root + 512
  static let dcim = root + 1024

  init() {
    data.put(Data("EXFAT   ".utf8), at: 3)
    data.put(89, at: 72)
    data.put(24, at: 80)
    data.put(1, at: 84)
    data.put(25, at: 88)
    data.put(64, at: 92)
    data.put(2, at: 96)
    data[108] = 9
    data[110] = 1
    data.put(0xaa55, at: 510, width: 2)
    for c in 2...4 { link(c, to: 0xffff_ffff) }
    data[Self.root] = 0x81
    data.put(3, at: Self.root + 20)
    data.put(8, at: Self.root + 24)
    data[Self.bitmap] = 0b111
    data.put(
      Self.record("DCIM", cluster: 4, size: 512, deleted: false, directory: true),
      at: Self.root + 32)
  }

  mutating func link(_ from: Int, to: Int) {
    data.put(to, at: Self.fat + 4 * from)
  }

  mutating func allocate(_ cluster: Int) {
    data[Self.bitmap + (cluster - 2) / 8] |= 1 << ((cluster - 2) % 8)
  }

  mutating func add(
    _ slot: Int, name: String, contents: Data, clusters: [Int],
    deleted: Bool = true, directory: Bool = false, chain: Bool = false
  ) {
    precondition((contents.count + 511) / 512 == clusters.count)
    let entry = Self.record(
      name, cluster: clusters[0], size: contents.count, deleted: deleted,
      directory: directory, chain: chain)
    data.put(entry, at: Self.dcim + slot * 96)
    for (i, cluster) in clusters.enumerated() {
      let start = i * 512
      data.put(
        contents.subdata(in: start..<min(start + 512, contents.count)),
        at: Self.root + (cluster - 2) * 512)
      if !deleted { allocate(cluster) }
      if chain { link(cluster, to: i + 1 < clusters.count ? clusters[i + 1] : 0xffff_ffff) }
    }
  }

  static func record(
    _ name: String, cluster: Int, size: Int, deleted: Bool = true,
    directory: Bool = false, chain: Bool = false
  ) -> Data {
    let names = (name.utf16.count + 14) / 15
    var result = Data(count: (2 + names) * 32)
    result[0] = 0x85
    result[1] = UInt8(names + 1)
    result[4] = directory ? 0x10 : 0x20
    result[32] = 0xc0
    result[33] = chain ? 1 : 3
    result[35] = UInt8(name.utf16.count)
    result.put(size, at: 40, width: 8)
    result.put(cluster, at: 52)
    result.put(size, at: 56, width: 8)
    for (i, unit) in name.utf16.enumerated() {
      let start = 64 + (i / 15) * 32
      result[start] = 0xc1
      result.put(Int(unit), at: start + 2 + (i % 15) * 2, width: 2)
    }
    var sum = 0
    for i in result.indices where !(2...3).contains(i) {
      sum = ((sum / 2) + (sum % 2) * 32768 + Int(result[i])) % 65536
    }
    result.put(sum, at: 2, width: 2)
    if deleted {
      for i in stride(from: 0, to: result.count, by: 32) { result[i] &= 0x7f }
    }
    return result
  }
}

struct ClassicFAT {
  var data: Data
  let root: Int
  let heap: Int
  init(_ bits: Int) {
    let clusters = bits == 32 ? 65530 : bits == 16 ? 5000 : 200
    let table = (bits * (clusters + 2) + 4095) / 4096
    let reserved = bits == 32 ? 32 : 1
    root = (reserved + table) * 512
    heap = root + (bits == 32 ? 0 : 512)
    data = Data(count: heap + clusters * 512)
    data[0] = 0xeb
    data.put(512, at: 11, width: 2)
    data[13] = 1
    data.put(reserved, at: 14, width: 2)
    data[16] = 1
    if bits == 32 {
      data.put(data.count / 512, at: 32)
      data.put(table, at: 36)
      data.put(2, at: 44)
      data.put(0x0fff_ffff, at: reserved * 512 + 8)
    } else {
      data.put(16, at: 17, width: 2)
      data.put(data.count / 512, at: 19, width: 2)
      data.put(table, at: 22, width: 2)
    }
    data.put(0xaa55, at: 510, width: 2)
    data.put(Data("DSCF0001JPG".utf8), at: root)
    data[root] = 0xe5
    data[root + 11] = 0x20
    data.put(5, at: root + 26, width: 2)
    data.put(800, at: root + 28)
    data.put(.jpeg(), at: heap + 3 * 512)
  }
}
