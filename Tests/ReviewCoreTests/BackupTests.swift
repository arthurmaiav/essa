import CryptoKit
import XCTest

@testable import ReviewCore

final class BackupTests: XCTestCase {
  private var folder: URL!
  private var source: URL!
  override func setUpWithError() throws {
    folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    source = folder.appendingPathComponent("source")
  }
  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: folder)
  }

  func testCopyAndVerifyWholeCardAcrossBlocksWithoutClobbering() throws {
    var card = ExFAT()
    card.add(0, name: "A.JPG", contents: .jpeg(), clusters: [5, 6])
    // Include unreferenced space past the partition in both the copy and hash.
    let contents = card.data.partitioned() + Data(repeating: 73, count: 5 << 20)
    try contents.write(to: source)
    let other = folder.appendingPathComponent("essa card backup")
    try Data([0xab]).write(to: other)
    let handle = try FileHandle(forReadingFrom: source)
    defer { try? handle.close() }
    var phases = [BackupProgress]()
    let url = try CardBackup.create(reading: handle, size: contents.count, in: folder) {
      phases.append($0)
    }
    XCTAssertEqual(url.deletingLastPathComponent().lastPathComponent, "essa card backup 2")
    XCTAssertEqual(try Data(contentsOf: other), Data([0xab]))
    XCTAssertEqual(try Data(contentsOf: url), contents)
    XCTAssertEqual(try Data(contentsOf: source), contents)
    XCTAssertEqual(try RecoveryLibrary.scan(url).fileCount, 1)
    XCTAssertEqual(phases.filter { !$0.verifying }.last?.fraction, 1)
    XCTAssertTrue(try XCTUnwrap(phases.last).verifying)
    XCTAssertEqual(phases.last?.fraction, 1)
    let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
    XCTAssertEqual(attrs[.posixPermissions] as? Int, 0o400)
    let checksum = url.deletingPathExtension().appendingPathExtension("sha256")
    XCTAssertEqual(
      try String(contentsOf: checksum, encoding: .utf8),
      SHA256.hash(data: contents).hex + "  SD card.dd\n")
  }

  func testChecksumFileConflictKeepsVerifiedBackupAvailable() throws {
    let contents = ExFAT().data
    try contents.write(to: source)
    let handle = try FileHandle(forReadingFrom: source)
    defer { try? handle.close() }
    let manifest = folder.appendingPathComponent("essa card backup/SD card.sha256")
    do {
      _ = try CardBackup.create(reading: handle, size: contents.count, in: folder) { progress in
        if progress.verifying {
          XCTAssertTrue(FileManager.default.createFile(atPath: manifest.path, contents: Data([9])))
        }
      }
      XCTFail("expected checksum conflict")
    } catch RecoveryError.manifest(let saved) {
      XCTAssertEqual(try Data(contentsOf: saved), contents)
      XCTAssertEqual(try Data(contentsOf: manifest), Data([9]))
      XCTAssertEqual(try RecoveryLibrary.scan(saved).fileSystem, "exFAT")
    }
  }

  func testRejectWritableOrTruncatedInputAndRemovePartialOutput() throws {
    try Data(count: 1024).write(to: source)
    let writable = try FileHandle(forUpdating: source)
    let read = try FileHandle(forReadingFrom: source)
    defer {
      try? writable.close()
      try? read.close()
    }
    XCTAssertThrowsError(try CardBackup.create(reading: writable, size: 1024, in: folder) { _ in })
    XCTAssertThrowsError(try CardBackup.create(reading: read, size: 513, in: folder) { _ in })
    XCTAssertThrowsError(try CardBackup.create(reading: read, size: 2048, in: folder) { _ in })
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["source"])
    XCTAssertEqual(try Data(contentsOf: source), Data(count: 1024))
  }

  func testCancellationDuringVerificationDiscardsOnlyPartialBackup() async throws {
    let size = 6 << 20
    try Data(count: size).write(to: source)
    let handle = try FileHandle(forReadingFrom: source)
    defer { try? handle.close() }
    let destination = try XCTUnwrap(folder)
    let copy = Task.detached {
      try CardBackup.create(reading: handle, size: size, in: destination) { step in
        if step.verifying { withUnsafeCurrentTask { $0?.cancel() } }
      }
    }
    do {
      _ = try await copy.value
      XCTFail("expected cancellation")
    } catch is CancellationError {}
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["source"])
  }

  func testCancellationAfterFirstPhotoKeepsOnlyVerifiedOutput() async throws {
    var card = ExFAT()
    for n in 0...1 {
      card.add(n, name: "PHOTO\(n).JPG", contents: .jpeg(400), clusters: [n + 6])
    }
    try card.data.write(to: source)
    let library = try RecoveryLibrary.scan(source)
    let destination = try XCTUnwrap(folder)
    let copy = Task.detached {
      try library.recover(library.shots.flatMap(\.files), to: destination) { _ in
        withUnsafeCurrentTask { $0?.cancel() }
      }
    }
    do {
      _ = try await copy.value
      XCTFail("expected cancellation")
    } catch is CancellationError {}
    let output = destination.appendingPathComponent("essa recovered/DCIM")
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: output.path), ["PHOTO0.JPG"])
    XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("PHOTO0.JPG")), .jpeg(400))
    XCTAssertEqual(try Data(contentsOf: source), card.data)
  }
}
