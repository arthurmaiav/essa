import AppKit
import XCTest

@testable import Essa
@testable import ReviewCore

final class PhotoSelectionTests: XCTestCase {
  private let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)

  @MainActor
  private func session() throws -> Session {
    for path in ["A.JPG", "B.JPG", "B.RAF", "C.RAF", "D.JPG", "E.JPG", "other/B.JPG"] {
      let file = folder.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(path.utf8).write(to: file)
    }
    let s = Session(storage: folder.appendingPathComponent("catalog.json"))
    s.folder = folder
    s.review.load(try Library.scan(folder), folder: folder)
    return s
  }

  override func tearDownWithError() throws {
    if FileManager.default.fileExists(atPath: folder.path) {
      try FileManager.default.removeItem(at: folder)
    }
  }

  @MainActor
  func testCopyJustChosenPhotosWithoutChangingReviewOrMixingDuplicateNames() throws {
    let s = try session()
    _ = s.review.catalog.rename(1, to: "sam")
    s.tag(1)
    s.vote(.yes)
    s.vote(.no)
    s.vote(.yes)
    let marks = s.review.catalog.marks
    let current = s.review.current
    s.clickThumbnail(3, modifiers: .command)
    s.clickThumbnail(1, modifiers: [])
    s.clickThumbnail(0, modifiers: [])
    s.clickThumbnail(0, modifiers: [])
    XCTAssertTrue(s.selecting)
    XCTAssertEqual(s.selection?.indices, [1, 3])
    s.requestExport()
    let request = try XCTUnwrap(s.exportRequest)
    XCTAssertEqual(request.scope, .selected)
    XCTAssertEqual(request.shots.map(\.name), ["B", "D"])
    XCTAssertEqual(
      Library.Format.jpeg.files(request.shots).map(\.lastPathComponent), ["B.JPG", "D.JPG"])
    XCTAssertEqual(Library.Format.raw.files(request.shots).map(\.lastPathComponent), ["B.RAF"])
    XCTAssertFalse(s.done)
    s.exportFolderName = "Just these two"
    s.prepareExport(.both)
    let pending = try XCTUnwrap(s.pendingExport)
    XCTAssertEqual(pending.files.count, 3)
    let result = try Library.export(
      pending.files, from: folder, to: folder, output: pending.output
    ) { _ in }
    XCTAssertEqual(result.lastPathComponent, "Just these two")
    let copies = try Library.scan(result).flatMap(\.files)
    XCTAssertEqual(copies.map(\.lastPathComponent), ["B.JPG", "B.RAF", "D.JPG"])
    for copy in copies {
      XCTAssertEqual(try Data(contentsOf: copy), Data(copy.lastPathComponent.utf8))
    }
    XCTAssertEqual(s.review.current, current)
    XCTAssertEqual(s.review.catalog.marks, marks)
    try s.flush()
    let reopened = Session(storage: folder.appendingPathComponent("catalog.json"))
    XCTAssertEqual(reopened.review.catalog.marks, marks)
    XCTAssertFalse(reopened.selecting)
  }

  @MainActor
  func testRangeAndSelectAllUseOnlyFilteredKeepersAndEmptyNeverFallsBack() throws {
    let s = try session()
    _ = s.review.catalog.rename(1, to: "sam")
    for i in 0..<6 {
      if i != 3 { s.tag(1) }
      s.vote(i == 1 ? .no : .yes)
    }
    s.show(.all, person: 1)
    s.toggleDone()
    XCTAssertEqual(s.review.visible, [0, 2, 4, 5])
    s.beginSelection()
    s.requestExport()
    XCTAssertNil(s.exportRequest)
    s.clickThumbnail(4, modifiers: [])
    s.clickThumbnail(0, modifiers: .shift)
    s.clickThumbnail(3, modifiers: .command)
    s.requestExport()
    XCTAssertEqual(s.exportRequest?.shots, [0, 2, 4].map { s.review.shots[$0] })
    s.exportRequest = nil
    s.exportSheetClosed()
    XCTAssertEqual(s.selection?.indices, [0, 2, 4])
    s.selectAllPhotos()
    XCTAssertEqual(s.selection?.indices, [0, 2, 4, 5])
    s.clearSelection()
    s.requestExport()
    XCTAssertNil(s.exportRequest)
    XCTAssertTrue(s.selecting)
    s.cancelSelection()
    XCTAssertTrue(s.done)
    XCTAssertEqual(s.review.person, 1)
    s.requestExport()
    XCTAssertEqual(s.exportRequest?.scope, .keepers)
    XCTAssertEqual(s.exportRequest?.shots.count, 4)
    try s.flush()
  }

  @MainActor
  func testSinglePhotoAndFormatWithNoMatch() throws {
    let s = try session()
    s.clickThumbnail(3, modifiers: [])
    XCTAssertEqual(s.review.current, 3)
    XCTAssertFalse(s.selecting)
    s.requestPhotoExport(5)
    XCTAssertEqual(s.exportRequest?.shots, [s.review.shots[5]])
    s.prepareExport(.raw)
    XCTAssertNil(s.pendingExport)
    XCTAssertNotNil(s.exportRequest)
    s.prepareExport(.jpeg)
    let wanted = folder.appendingPathComponent("other/B.JPG")
    XCTAssertEqual(
      s.pendingExport?.files.map { $0.standardizedFileURL }, [wanted.standardizedFileURL])
    XCTAssertEqual(s.review.yes, 0)
    XCTAssertEqual(s.review.current, 3)
    try s.flush()
  }

  @MainActor
  func testSelectionKeysLeaveVotesTagsAndReviewPositionAlone() throws {
    let s = try session()
    s.vote(.yes)
    let marks = s.review.catalog.marks
    s.beginSelection()
    func key(_ chars: String, held: Bool = false) throws {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
          context: nil, characters: chars, charactersIgnoringModifiers: chars,
          isARepeat: held, keyCode: 0))
      _ = s.handleReviewKey(event)
    }
    try key(" ")
    try key(" ", held: true)
    try key(String(try XCTUnwrap(Unicode.Scalar(NSEvent.SpecialKey.rightArrow.rawValue))))
    try key(" ")
    try key("d")
    try key("1")
    s.undo()
    XCTAssertNil(s.editing)
    XCTAssertEqual(s.selection?.indices, [1, 2])
    try key("\u{1b}")
    XCTAssertFalse(s.selecting)
    XCTAssertFalse(s.grid)
    XCTAssertEqual(s.review.current, 1)
    XCTAssertEqual(s.review.catalog.marks, marks)
    XCTAssertTrue(s.review.canUndo)
    try s.flush()
  }

  @MainActor
  func testRecoverySwitchResetsSelectionAndCannotRecoverAllByMistake() throws {
    let s = try session()
    s.selectAllPhotos()
    let file = folder.appendingPathComponent("backup.dd")
    try Data(count: 4096).write(to: file)
    let image = try CardImage(file)
    let deleted = try ["A", "B"].map { name in
      Shot(
        id: image.identity + name,
        files: [
          try XCTUnwrap(URL(string: "essa-recovery://backup/\(name).JPG"))
        ])
    }
    let backup = RecoveryLibrary(
      image: image, files: [:], shots: deleted, skipped: 0, fileSystem: "exFAT")
    s.reviewRecovery(backup)
    XCTAssertNil(s.selection)
    s.clickThumbnail(1, modifiers: .command)
    s.requestExport(all: true)
    XCTAssertNil(s.exportRequest)
    s.requestExport()
    XCTAssertEqual(s.exportRequest?.scope, .selected)
    XCTAssertEqual(s.exportRequest?.shots, [deleted[1]])
    XCTAssertEqual(s.exportFolder, .recovered)
    s.exportRequest = nil
    s.closeRecovery()
    XCTAssertNil(s.selection)
    try s.flush()
  }

  func testCameraSelectionFollowsPairWhenRawArrivesInLaterBatch() throws {
    var camera = CameraIndex(device: "test")
    var review = Review()
    review.load([], sourceKey: camera.sourceKey)
    let jpeg = try XCTUnwrap(
      camera.add(folders: [], name: "B.JPG", bytes: 80, date: nil, handle: 1))
    review.receive(camera.takeChanges(), sourceKey: camera.sourceKey)
    var selection = PhotoSelection()
    selection.toggle(0, in: review.visible, extending: false)
    _ = camera.add(folders: [], name: "A.JPG", bytes: 70, date: nil, handle: 2)
    let raw = try XCTUnwrap(
      camera.add(folders: [], name: "B.RAF", bytes: 140, date: nil, handle: 3))
    review.receive(camera.takeChanges(), sourceKey: camera.sourceKey)
    XCTAssertEqual(Library.Format.both.files(selection.shots(in: review)), [jpeg, raw])
    XCTAssertTrue(review.catalog.marks.isEmpty)
  }
}
