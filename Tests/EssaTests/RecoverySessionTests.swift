import XCTest

@testable import Essa
@testable import ReviewCore

final class RecoverySessionTests: XCTestCase {
  func testReaderAcceptsOnlyWholeRemovableCardCandidates() {
    func eligible(
      _ disk: String, _ bus: String = "Secure Digital", removable: Bool = true,
      whole: Bool = true, internalDevice: Bool = true
    ) -> Bool {
      SDCard.eligible(
        name: disk, bus: bus, removable: removable, whole: whole, local: internalDevice)
    }
    XCTAssertTrue(eligible("disk8"))
    XCTAssertTrue(eligible("disk17", "USB", internalDevice: false))
    XCTAssertFalse(eligible("disk0", "Apple Fabric"))
    XCTAssertFalse(eligible("disk1", "PCI-Express"))
    XCTAssertFalse(eligible("disk4", "Disk Image", internalDevice: false))
    XCTAssertFalse(eligible("disk2", "USB"))
    XCTAssertFalse(eligible("disk2", "USB", removable: false, internalDevice: false))
    XCTAssertFalse(eligible("disk3", removable: false))
    XCTAssertFalse(eligible("disk7", whole: false))
    for name in ["disk", "/dev/disk1", "disk1s2", "disk0/../disk4", "rdisk1", "disk４", "disk2\n"] {
      XCTAssertFalse(eligible(name))
    }
  }

  @MainActor
  func testRecoverAllOrJustPicksAndReopenWithoutReplacingRecents() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appendingPathComponent("test.dd")
    try Data(count: 4096).write(to: file)
    let image = try CardImage(file)
    let shots = try ["A", "B", "C"].map { name in
      Shot(
        id: image.identity + name,
        files: [try XCTUnwrap(URL(string: "essa-recovery://backup/\(name).jpg"))])
    }
    let library = RecoveryLibrary(
      image: image, files: [:], shots: shots, skipped: 1, fileSystem: "exFAT")
    let storage = folder.appendingPathComponent("catalog.json")
    let session = Session(storage: storage)
    session.folder = folder
    session.review.load([], folder: folder)
    session.beginRecovery(file)
    XCTAssertTrue(session.modal)
    XCTAssertEqual(session.recoveryRequest?.backup, file)
    session.beginRecovery()
    XCTAssertEqual(session.recoveryRequest?.backup, file)
    session.reviewRecovery(library)
    XCTAssertNil(session.folder)
    XCTAssertFalse(session.usingCamera)
    XCTAssertTrue(session.grid)
    XCTAssertTrue(session.hasSource)
    XCTAssertFalse(session.modal)
    XCTAssertEqual(session.exportAction, "recover")
    session.requestExport()
    XCTAssertNil(session.exportRequest)
    session.requestExport(all: true)
    XCTAssertEqual(session.exportRequest?.scope, .all)
    XCTAssertEqual(session.exportRequest?.shots, shots)
    XCTAssertEqual(session.exportFolder, .recovered)
    XCTAssertFalse(session.done)
    session.exportFolderName = "a cancelled attempt"
    session.exportRequest = nil
    session.vote(.yes)
    session.vote(.no)
    session.requestExport()
    XCTAssertNotNil(session.exportRequest)
    XCTAssertEqual(session.exportFolder, .recovered)
    XCTAssertEqual(session.exportRequest?.scope, .keepers)
    XCTAssertTrue(session.done)
    XCTAssertEqual(session.exportRequest?.shots.map(\.name), ["A"])
    session.exportRequest = nil
    session.toggleDone()
    session.select(2)
    session.closeRecovery()
    XCTAssertNil(session.recovery)
    XCTAssertFalse(session.hasSource)
    try session.flush()
    let reopened = Session(storage: storage)
    reopened.reviewRecovery(library)
    XCTAssertEqual(reopened.review.selection?.name, "C")
    XCTAssertEqual(reopened.review.yes, 1)
    XCTAssertEqual(reopened.review.no, 1)
    XCTAssertEqual(reopened.review.catalog.folders, [folder])
    try reopened.flush()
  }

  @MainActor
  func testFolderNameValidationAndPendingExportUseTheConfirmedName() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let photo = folder.appendingPathComponent("A.JPG")
    try Data([1]).write(to: photo)
    let session = Session(storage: folder.appendingPathComponent("catalog.json"))
    session.folder = folder
    session.review.load(try Library.scan(folder), folder: folder)
    session.vote(.yes)
    session.requestExport()
    XCTAssertEqual(session.exportFolder, .picks)
    session.exportFolderName = "../somewhere"
    session.prepareExport(.both)
    XCTAssertNil(session.pendingExport)
    XCTAssertNotNil(session.exportRequest)
    session.exportFolderName = "  Trip  "
    session.prepareExport(.both)
    session.exportFolderName = "changed after confirmation"
    XCTAssertEqual(session.pendingExport?.output.name, "Trip")
    XCTAssertEqual(session.pendingExport?.files, session.review.shots[0].files)
    XCTAssertEqual(
      session.pendingExport?.files.first?.standardizedFileURL, photo.standardizedFileURL)
    XCTAssertNil(session.exportRequest)
    try session.flush()
  }

  func testCancellingUIWorkCancelsTheWorker() async throws {
    let task = Task {
      try await recoveryWork {
        for _ in 0..<2000 {
          try Task.checkCancellation()
          Thread.sleep(forTimeInterval: 0.001)
        }
      }
    }
    task.cancel()
    do {
      try await task.value
      XCTFail("expected cancellation")
    } catch is CancellationError {}
  }
}
