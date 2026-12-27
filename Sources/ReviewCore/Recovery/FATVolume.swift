import Foundation

// One filesystem, either at byte zero (a partition image), in an MBR, or
// in a GPT basic-data partition. All offsets below are absolute byte offsets.
struct FATVolume {
  enum Kind: String {
    case exfat = "exFAT"
    case fat32 = "FAT32"
    case fat16 = "FAT16"
    case fat12 = "FAT12"
  }

  let image: CardImage
  let kind: Kind
  let clusterBytes: Int
  let clusterCount: Int
  let root: Int
  let fixedRoot: Range<Int>?
  let activeTable: Int
  private let heap: Int
  private let fat: CardTable

  private static func isBoot(_ b: Data) -> Bool {
    guard b.le16(510) == 0xaa55 else { return false }
    if b[3..<11].elementsEqual("EXFAT   ".utf8) { return true }
    return (b[0] == 0xeb || b[0] == 0xe9)
      && [512, 1024, 2048, 4096].contains(b.le16(11))
      && b[13].nonzeroBitCount == 1 && b.le16(14) > 0 && (1...2).contains(b[16])
  }

  private static func partition(_ image: CardImage) throws -> Range<Int> {
    let sector = try image.read(0, 512)
    if isBoot(sector) { return 0..<image.size }
    guard sector.le16(510) == 0xaa55 else { throw RecoveryError.unsupported }
    var found: [Range<Int>] = []
    func add(start: Int, count: Int, unit: Int) throws {
      guard start > 0, count > 0, count <= image.size / unit,
        start <= image.size / unit - count
      else { throw RecoveryError.invalidImage }
      if isBoot(try image.read(start * unit, 512)) {
        found.append((start * unit)..<((start + count) * unit))
      }
    }
    let entries = (0..<4).map { 446 + $0 * 16 }
    if entries.contains(where: { sector[$0 + 4] == 0xee }) {
      // Limit reads to a bounded, primary partition array. Never mount the image.
      for unit in [512, 4096] where image.size >= unit + 512 {
        let gpt = try image.read(unit, 512)
        guard gpt.prefix(8).elementsEqual("EFI PART".utf8) else { continue }
        let n = gpt.le32(80)
        let stride = gpt.le32(84)
        guard let lba = gpt.le64(72), lba >= 2, lba < image.size / unit,
          (1...4096).contains(n), (128...1024).contains(stride)
        else { throw RecoveryError.invalidImage }
        let table = try image.read(lba * unit, n * stride)
        let basic: [UInt8] = [
          0xa2, 0xa0, 0xd0, 0xeb, 0xe5, 0xb9, 0x33, 0x44, 0x87, 0xc0, 0x68, 0xb6, 0xb7, 0x26, 0x99,
          0xc7,
        ]
        for j in 0..<n {
          let i = j * stride
          guard table[i..<(i + 16)].elementsEqual(basic) else { continue }
          guard let start = table.le64(i + 32), let last = table.le64(i + 40),
            start <= last, last < image.size / unit
          else { throw RecoveryError.invalidImage }
          try add(start: start, count: last - start + 1, unit: unit)
        }
        break
      }
    } else {
      for i in entries where [0x01, 0x04, 0x06, 0x07, 0x0b, 0x0c, 0x0e].contains(sector[i + 4]) {
        try add(start: sector.le32(i + 8), count: sector.le32(i + 12), unit: 512)
      }
    }
    guard let first = found.first else { throw RecoveryError.unsupported }
    guard found.count == 1 else { throw RecoveryError.unsupportedLayout }
    return first
  }

  init(_ image: CardImage) throws {
    self.image = image
    let region = try Self.partition(image)
    let start = region.lowerBound
    let b = try image.read(start, 512)
    let sector: Int
    let tableStart: Int
    let tableSectors: Int
    let tables: Int
    let heapSector: Int
    let sectors: Int
    if b[3..<11].elementsEqual("EXFAT   ".utf8) {
      kind = .exfat
      let shift = Int(b[108])
      let clusterShift = Int(b[109])
      guard (9...12).contains(shift), shift + clusterShift <= 25, let length = b.le64(72) else {
        throw RecoveryError.damaged
      }
      sector = 1 << shift
      sectors = length
      clusterBytes = sector << clusterShift
      clusterCount = b.le32(92)
      root = b.le32(96)
      fixedRoot = nil
      tables = Int(b[110])
      activeTable = b.le16(106) & 1
      tableStart = b.le32(80)
      tableSectors = b.le32(84)
      heapSector = b.le32(88)
      guard tableStart >= 24, clusterCount > 0, clusterCount <= 0xffff_fff5 else {
        throw RecoveryError.damaged
      }
    } else {
      sector = b.le16(11)
      let perCluster = Int(b[13])
      clusterBytes = sector * perCluster
      sectors = b.le16(19) == 0 ? b.le32(32) : b.le16(19)
      tables = Int(b[16])
      tableStart = b.le16(14)
      tableSectors = b.le16(22) == 0 ? b.le32(36) : b.le16(22)
      let rootBytes = b.le16(17) * 32
      let rootSector = tableStart + tables * tableSectors
      heapSector = rootSector + (rootBytes + sector - 1) / sector
      guard heapSector < sectors, sectors <= region.count / sector else {
        throw RecoveryError.invalidImage
      }
      clusterCount = (sectors - heapSector) / perCluster
      kind = clusterCount < 4085 ? .fat12 : clusterCount < 65525 ? .fat16 : .fat32
      if kind == .fat32 {
        guard rootBytes == 0, b.le16(22) == 0, clusterCount <= 0x0fff_fff5 else {
          throw RecoveryError.damaged
        }
        activeTable = b[40] & 0x80 == 0 ? 0 : Int(b[40] & 15)
        fixedRoot = nil
        root = b.le32(44)
      } else {
        guard rootBytes > 0, b.le16(22) > 0 else { throw RecoveryError.damaged }
        activeTable = 0
        let offset = start + rootSector * sector
        fixedRoot = offset..<(offset + rootBytes)
        root = 0
      }
    }
    guard (1...2).contains(tables), activeTable < tables, clusterCount > 0,
      tableStart + tables * tableSectors <= heapSector, heapSector < sectors,
      sectors <= region.count / sector,
      clusterCount <= (sectors - heapSector) / (clusterBytes / sector),
      fixedRoot != nil || (2...(clusterCount + 1)).contains(root)
    else { throw RecoveryError.invalidImage }
    let bits = kind == .fat12 ? 12 : kind == .fat16 ? 16 : 32
    guard tableSectors * sector * 8 >= (clusterCount + 2) * bits else {
      throw RecoveryError.damaged
    }
    heap = start + heapSector * sector
    fat = CardTable(
      image, offset: start + (tableStart + activeTable * tableSectors) * sector,
      count: tableSectors * sector)
  }

  func contains(_ c: Int) -> Bool { c >= 2 && c <= clusterCount + 1 }

  func offset(_ c: Int) -> Int { heap + (c - 2) * clusterBytes }

  // End markers have one common representation. Zero means that the chain
  // has been erased, which on old FAT cards is normal for deleted files.
  func next(_ c: Int) throws -> Int {
    guard contains(c) else { throw RecoveryError.damaged }
    let value: Int
    let end: Int
    switch kind {
    case .fat12:
      let pair = try fat.value(at: c + c / 2, width: 2)
      value = c.isMultiple(of: 2) ? pair & 0xfff : pair >> 4
      end = 0xff8
    case .fat16:
      value = try fat.value(at: c * 2, width: 2)
      end = 0xfff8
    case .fat32:
      value = try fat.value(at: c * 4, width: 4) & 0x0fff_ffff
      end = 0x0fff_fff8
    case .exfat:
      value = try fat.value(at: c * 4, width: 4)
      end = 0xffff_ffff
    }
    return value >= end ? -1 : value
  }
}
