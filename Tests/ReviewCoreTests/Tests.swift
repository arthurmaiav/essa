import XCTest

@testable import ReviewCore

final class ReviewTests: XCTestCase {
  var dir: URL!
  override func setUpWithError() throws {
    dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: dir)
  }
  func sample(_ files: [String] = ["a.jpg", "b.jpeg", "c.raf"]) throws -> Review {
    for file in files {
      let url = dir.appendingPathComponent(file)
      try FileManager.default.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(file.utf8).write(to: url)
    }
    var review = Review()
    review.load(try Library.scan(dir), folder: dir)
    return review
  }
  func testPairsAreLocalAndSorted() throws {
    let r = try sample([
      "one/DSCF10.RAF", "one/DSCF2.jpg", "one/dscf2.RAF", "two/DSCF2.JPEG", ".cache.jpg",
      "test.mov",
    ])
    XCTAssertEqual(r.shots.count, 3)
    XCTAssertEqual(r.shots.map(\.format), ["raw + jpeg", "raw", "jpeg"])
    XCTAssertEqual(r.shots.first?.preview.lastPathComponent, "DSCF2.jpg")
  }
  func testTagsFilterUndoAndAdvance() throws {
    var r = try sample()
    XCTAssertTrue(r.catalog.rename(1, to: " SoFiA "))
    XCTAssertFalse(r.catalog.rename(3, to: "sofia"))
    XCTAssertFalse(r.catalog.rename(0, to: "me"))
    XCTAssertTrue(r.catalog.rename(2, to: "jo"))
    r.toggle(1)
    r.toggle(2)
    XCTAssertEqual(r.position, 1)
    XCTAssertEqual(r.mark(0).people, [1, 2])
    r.vote(.yes)
    XCTAssertEqual(r.position, 2)
    r.toggle(1)
    r.vote(.no)
    r.vote(.yes)
    XCTAssertEqual(r.yes, 2)
    XCTAssertEqual(r.no, 1)
    r.show(.yes, person: 1)
    XCTAssertEqual(r.visible, [0])
    r.vote(.no)
    XCTAssertNil(r.selection)
    r.undo()
    XCTAssertEqual(r.visible, [0])
    r.toggle(1)
    XCTAssertNil(r.person)
    XCTAssertEqual(r.mark(0).people, [2])
    r.undo()
    XCTAssertEqual(r.person, 1)
    XCTAssertEqual(r.mark(0).people, [1, 2])
    r.show(.all, person: 1)
    XCTAssertEqual(r.total, 2)
    XCTAssertEqual(r.yes, 1)
    XCTAssertEqual(r.no, 1)
  }
  func testPersistenceAndPairAddedLater() throws {
    var r = try sample()
    _ = r.catalog.rename(4, to: "alex")
    r.toggle(4)
    r.vote(.yes)
    let file = dir.appendingPathComponent("library/catalog.json")
    r.catalog.positions[dir.path] = r.selection?.id
    try r.catalog.write(file)
    var restored = Review(catalog: try Catalog.read(file))
    _ = try sample(["a.RAF"])
    restored.load(try Library.scan(dir), folder: dir)
    XCTAssertEqual(restored.position, 2)
    XCTAssertEqual(restored.catalog.names[4], "alex")
    XCTAssertEqual(restored.mark(0).people, [4])
    XCTAssertEqual(restored.mark(0).vote, .yes)
    XCTAssertEqual(restored.shots[0].files.count, 2)
  }
  func testNonDestructiveExport() throws {
    let files = ["trip/a.jpg", "trip/a.raf", "cousins/a.jpg"]
    let r = try sample(files)
    XCTAssertEqual(Library.Format.jpeg.files(r.shots).count, 2)
    XCTAssertEqual(Library.Format.raw.files(r.shots).count, 1)
    let all = Library.Format.both.files(r.shots)
    let first = try Library.export(all, from: dir, to: dir) { _ in }
    let second = try Library.export(all, from: dir, to: dir) { _ in }
    XCTAssertEqual(first.lastPathComponent, "essa picks")
    XCTAssertEqual(second.lastPathComponent, "essa picks 2")
    XCTAssertNotEqual(first, second)
    for folder in [dir!, first, second] {
      for path in files {
        XCTAssertEqual(try Data(contentsOf: folder.appendingPathComponent(path)), Data(path.utf8))
      }
    }
    XCTAssertEqual(try Library.scan(dir).count, 2)
  }

  func testNamedExportKeepsSubfoldersAndSkipsExistingFilesAndLinks() throws {
    let r = try sample(["photos/A.jpg", "photos/A.raf"])
    let name = "São Paulo · 2026 📷"
    let output = ExportFolder("  \(name)   ")
    let occupied = dir.appendingPathComponent(name)
    try Data("original".utf8).write(to: occupied)
    let link = dir.appendingPathComponent(name + " 2")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: dir)
    let copies = try Library.export(
      Library.Format.both.files(r.shots), from: dir, to: dir, output: output
    ) { _ in }
    XCTAssertEqual(copies.lastPathComponent, name + " 3")
    XCTAssertEqual(try String(contentsOf: occupied, encoding: .utf8), "original")
    XCTAssertTrue(try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
    XCTAssertEqual(try Library.scan(dir).count, 1)
    XCTAssertEqual(try Library.scan(copies).first?.format, "raw + jpeg")
    XCTAssertEqual(
      try Data(contentsOf: copies.appendingPathComponent("photos/A.raf")), Data("photos/A.raf".utf8)
    )
    let cameraCopy = try Library.outputFolder(in: dir, output: output)
    XCTAssertEqual(cameraCopy.lastPathComponent, name + " 4")
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: cameraCopy.appendingPathComponent(Library.marker).path)
    )
  }

  func testExportFolderRejectsPathsHiddenNamesAndOverlongInputBeforeWriting() throws {
    for invalid in [
      "", "   ", ".", " .. ", ".hidden", "/tmp", "one/two", "../outside",
      "one:two", "one\\two", "a\nb", "a\0b", String(repeating: "é", count: 125),
    ] {
      let output = ExportFolder(invalid)
      XCTAssertNotNil(output.problem)
      XCTAssertThrowsError(try Library.outputFolder(in: dir, output: output))
    }
    XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).isEmpty)
    let long = ExportFolder(String(repeating: "é", count: 124))
    XCTAssertNil(long.problem)
    _ = try Library.outputFolder(in: dir, output: long)
    let second = try Library.outputFolder(in: dir, output: long)
    XCTAssertEqual(second.lastPathComponent, long.name + " 2")
  }
  func testFilteredAdvancement() throws {
    var r = try sample()
    r.vote(.yes)
    r.vote(.yes)
    r.vote(.yes)
    r.show(.yes, person: nil)
    r.select(0)
    r.vote(.no)
    XCTAssertEqual(r.current, 1)
    r.vote(.no)
    XCTAssertEqual(r.current, 2)
    r.vote(.no)
    XCTAssertTrue(r.visible.isEmpty)
    r.undo()
    XCTAssertEqual(r.selection?.name, "c")
    XCTAssertEqual(r.yes, 1)
  }
}
