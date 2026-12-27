import CryptoKit
import XCTest

@testable import ReviewCore

final class RecoveryTests: XCTestCase {
  private var folder: URL!
  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: folder)
  }

  private func store(_ bytes: Data) throws -> URL {
    let url = folder.appendingPathComponent(UUID().uuidString + ".dd")
    try bytes.write(to: url)
    return url
  }
  private func scan(_ bytes: Data) throws -> RecoveryLibrary {
    try .scan(store(bytes))
  }

  private var pair: ExFAT {
    var card = ExFAT()
    card.add(0, name: "PIC0001.JPG", contents: .jpeg(), clusters: [5, 6])
    card.add(1, name: "PIC0001.RAF", contents: .raf, clusters: [12, 7], chain: true)
    return card
  }

  func testExFATPartitionsPairsPreviewsAndSelectedExport() throws {
    var card = pair
    card.add(2, name: "LIVE.JPG", contents: .jpeg(), clusters: [8, 9], deleted: false)
    card.add(3, name: "._PIC0001.JPG", contents: Data(count: 50), clusters: [10])
    for data in [card.data, card.data.partitioned(), card.data.partitioned(gpt: true)] {
      let library = try scan(data)
      XCTAssertEqual(library.fileSystem, "exFAT")
      XCTAssertEqual(library.fileCount, 2)
      XCTAssertEqual(library.shots.map(\.name), ["PIC0001"])
      XCTAssertEqual(library.skipped, 0)
      let urls = library.shots.flatMap(\.files)
      XCTAssertEqual(urls.map(\.pathExtension), ["JPG", "RAF"])
      XCTAssertTrue(urls.allSatisfy { !$0.isFileURL })
      XCTAssertEqual(library.byteCount(urls), 1780)
      XCTAssertEqual(try library.previewData(for: urls[0]), .jpeg())
      XCTAssertEqual(try library.previewData(for: urls[1]), .jpeg(100))
      var progress = [Int]()
      let (first, files) = try library.recover(Library.Format.raw.files(library.shots), to: folder)
      {
        progress.append($0)
      }
      XCTAssertEqual(progress, [1])
      XCTAssertEqual(files.count, 1)
      XCTAssertEqual(try Data(contentsOf: first.appendingPathComponent("DCIM/PIC0001.RAF")), .raf)
      let (second, all) = try library.recover(urls, to: folder) { _ in }
      XCTAssertNotEqual(first, second)
      XCTAssertEqual(try Data(contentsOf: XCTUnwrap(all[urls[0]])), .jpeg())
      XCTAssertEqual(try Library.scan(second).map(\.format), ["raw + jpeg"])
      XCTAssertEqual(try Data(contentsOf: library.backup), data)
      XCTAssertEqual(try RecoveryLibrary.scan(library.backup).shots, library.shots)
    }
  }

  func testNamedRecoveryKeepsPrivatePermissionsAndNeverMerges() throws {
    let library = try scan(pair.data)
    let urls = library.shots.flatMap(\.files)
    let output = ExportFolder("Road trip")
    let (first, _) = try library.recover(urls, to: folder, output: output) { _ in }
    let (second, _) = try library.recover(urls, to: folder, output: output) { _ in }
    XCTAssertEqual(first.lastPathComponent, "Road trip")
    XCTAssertEqual(second.lastPathComponent, "Road trip 2")
    for result in [first, second] {
      let attrs = try FileManager.default.attributesOfItem(atPath: result.path)
      XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o700)
      XCTAssertEqual(try Data(contentsOf: result.appendingPathComponent("DCIM/PIC0001.RAF")), .raf)
    }
    XCTAssertThrowsError(
      try library.recover(urls, to: folder, output: ExportFolder("../other")) { _ in })
  }

  func testOlderCardsWithMissingFirstCharacterAndContiguousData() throws {
    for bits in [12, 16, 32] {
      let card = ClassicFAT(bits)
      let library = try scan(card.data)
      XCTAssertEqual(library.fileSystem, "FAT\(bits)")
      XCTAssertEqual(library.shots.map(\.name), ["_SCF0001"])
      XCTAssertEqual(try library.previewData(for: XCTUnwrap(library.shots.first?.preview)), .jpeg())
    }
  }

  func testFATLongNameAndReusedCluster() throws {
    var card = ClassicFAT(16)
    let i = card.root
    card.data.put(card.data.subdata(in: i..<i + 32), at: i + 32)
    card.data.put(Data(count: 32), at: i)
    card.data[i] = 0xe5
    card.data[i + 11] = 0x0f
    var sum: UInt8 = 0
    for b in "DSCF0001JPG".utf8 { sum = (sum >> 1 | sum << 7) &+ b }
    card.data[i + 13] = sum
    for (pos, ch) in zip([1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30], "São café.jpg".utf16) {
      card.data.put(Int(ch), at: i + pos, width: 2)
    }
    XCTAssertEqual(try scan(card.data).shots.map(\.name), ["São café"])
    card.data.put(0xffff, at: 512 + 6 * 2, width: 2)
    XCTAssertEqual(try scan(card.data).fileCount, 0)
    var fat12 = ClassicFAT(12)
    fat12.data.put(0xfff0, at: 512 + 7, width: 2)
    XCTAssertEqual(try scan(fat12.data).fileCount, 0)
  }

  func testSkippedWhenOverwrittenReusedOrAmbiguous() throws {
    var card = pair
    card.allocate(6)
    card.add(2, name: "OLD.JPG", contents: .jpeg(), clusters: [15, 16])
    card.add(3, name: "OTHER.JPG", contents: .jpeg(), clusters: [15, 16])
    card.add(4, name: "BROKEN.JPG", contents: Data(count: 512), clusters: [20])
    let result = try scan(card.data)
    XCTAssertEqual(result.skipped, 4)
    XCTAssertEqual(result.shots.map(\.format), ["raw"])
    card.link(12, to: 12)
    XCTAssertEqual(try scan(card.data).fileCount, 0)
  }

  func testNestedDeletedDirectoryAndUnicodeFilenames() throws {
    var card = ExFAT()
    var child = Data(count: 512)
    let name = "an old café #1, 100%.jpeg"
    child.put(ExFAT.record(name, cluster: 7, size: 300, deleted: false), at: 0)
    card.add(0, name: "TRIP", contents: child, clusters: [6], directory: true)
    card.data.put(.jpeg(300), at: ExFAT.root + 5 * 512)
    let library = try scan(card.data)
    let url = try XCTUnwrap(library.shots.first?.preview)
    let (root, _) = try library.recover([url], to: folder) { _ in }
    XCTAssertEqual(
      try Data(contentsOf: root.appendingPathComponent("DCIM/TRIP/" + name)), .jpeg(300))
    card.allocate(6)
    XCTAssertEqual(try scan(card.data).fileCount, 0)
  }

  func testRepeatedNamesAreSeparateShotsAndNeverOverwrite() throws {
    var card = ExFAT()
    for slot in 0..<3 {
      card.add(
        slot, name: "SAME.JPG", contents: .jpeg(300, fill: UInt8(slot + 1)),
        clusters: [slot + 6])
    }
    let library = try scan(card.data)
    XCTAssertEqual(Set(library.shots.map(\.id)).count, 3)
    let files = library.shots.flatMap(\.files)
    let (_, saved) = try library.recover(files, to: folder) { _ in }
    XCTAssertEqual(
      Set(saved.values.map(\.lastPathComponent)), ["SAME.JPG", "SAME 2.JPG", "SAME 3.JPG"])
    for url in files {
      XCTAssertEqual(try Data(contentsOf: XCTUnwrap(saved[url])), try library.previewData(for: url))
    }
    XCTAssertThrowsError(try library.recover([files[0], files[0]], to: folder) { _ in })
    XCTAssertThrowsError(try library.recover([folder], to: folder) { _ in })
    XCTAssertThrowsError(try library.recover([], to: folder) { _ in })
  }

  func testUntrustedNamesChecksumsAndFileBounds() throws {
    var card = ExFAT()
    card.add(0, name: "../secret.jpg", contents: .jpeg(300), clusters: [5])
    card.add(1, name: "bad:name.jpg", contents: .jpeg(300), clusters: [6])
    card.add(2, name: "BAD.JPG", contents: .jpeg(300), clusters: [7])
    card.data[ExFAT.dcim + 2 * 96 + 2] ^= 1
    card.data.put(ExFAT.record("HUGE.JPG", cluster: 65, size: .max), at: ExFAT.dcim + 288)
    card.data.put(ExFAT.record("OUT.JPG", cluster: 66, size: 100), at: ExFAT.dcim + 384)
    let library = try scan(card.data)
    XCTAssertTrue(library.shots.isEmpty)
    XCTAssertEqual(library.skipped, 5)
    var raw = pair
    raw.data.put(0xffff_ffff, at: ExFAT.root + 10 * 512 + 104, bigEndian: true)
    XCTAssertEqual(try scan(raw.data).shots.map(\.format), ["jpeg"])
  }

  func testTruncatedInvalidOrCyclicVolumesFailSafely() throws {
    let data = pair.data
    for bad in [Data(), Data([1, 2]), Data(count: 512), Data(data.dropLast())] {
      XCTAssertThrowsError(try scan(bad))
    }
    var bad = pair
    bad.link(2, to: 2)
    XCTAssertThrowsError(try scan(bad.data))
    var missing = data
    missing[ExFAT.root] = 1
    XCTAssertThrowsError(try scan(missing))
    for i in [108, 109, 110] {
      var malformed = data
      malformed[i] = 0xff
      XCTAssertThrowsError(try scan(malformed))
    }
    var gpt = data.partitioned(gpt: true)
    gpt.put(Int.max, at: 512 + 72, width: 8)
    XCTAssertThrowsError(try scan(gpt))
    var mbr = data.partitioned()
    mbr.put(0xffff_ffff, at: 458)
    XCTAssertThrowsError(try scan(mbr))
    var multiple = data.partitioned()
    multiple[466] = 0x0c
    multiple.put(8 + data.count / 512, at: 470)
    multiple.put(data.count / 512, at: 474)
    XCTAssertThrowsError(try scan(multiple + data)) {
      XCTAssertEqual($0 as? RecoveryError, .unsupportedLayout)
    }
  }

  func testChangedImageIsRejectedAndReplacedPathCannotRedirectReads() throws {
    let library = try scan(pair.data)
    let first = try XCTUnwrap(library.shots.first?.preview)
    let moved = folder.appendingPathComponent("moved.dd")
    try FileManager.default.moveItem(at: library.backup, to: moved)
    try Data(count: 1024).write(to: library.backup)
    XCTAssertEqual(try library.previewData(for: first), .jpeg())
    let handle = try FileHandle(forWritingTo: moved)
    try handle.truncate(atOffset: 100)
    try handle.close()
    XCTAssertThrowsError(try library.previewData(for: first)) {
      XCTAssertEqual($0 as? RecoveryError, .changed)
    }
    XCTAssertThrowsError(try library.recover([first], to: folder) { _ in })
    let link = folder.appendingPathComponent("link.dd")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: moved)
    XCTAssertThrowsError(try RecoveryLibrary.scan(link))
  }
}
