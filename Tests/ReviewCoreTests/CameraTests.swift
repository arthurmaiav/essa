import XCTest

@testable import ReviewCore

final class CameraTests: XCTestCase {
  func testPairingAndSessionIdentity() throws {
    func index(_ handle: UInt32, _ size: Int64 = 5000) -> CameraIndex {
      var card = CameraIndex(device: "camera 1")
      _ = card.add(
        folders: ["dcim", "100fuji"], name: "IMG_3.RAF", bytes: 30000, date: nil, handle: handle)
      _ = card.add(
        folders: ["dcim", "100fuji"], name: "img_3.jpg", bytes: size, date: nil, handle: handle + 1)
      _ = card.add(
        folders: ["dcim", "101fuji"], name: "IMG_3.RAF", bytes: 40000, date: nil, handle: handle + 2
      )
      return card
    }
    let card = index(1)
    let shots = card.shots
    XCTAssertEqual(shots.count, 2)
    XCTAssertEqual(shots.first?.format, "raw + jpeg")
    XCTAssertEqual(shots.first?.preview.lastPathComponent, "img_3.jpg")
    XCTAssertEqual(shots.last?.format, "raw")
    XCTAssertFalse(shots[0].preview.isFileURL)
    XCTAssertEqual(shots.map(\.id), index(120).shots.map(\.id))
    XCTAssertNotEqual(shots[0].id, index(1, 9000).shots[0].id)
    XCTAssertEqual(Library.Format.jpeg.files(shots).count, 1)
    XCTAssertEqual(Library.Format.raw.files(shots).count, 2)
    var r = Review()
    r.load(shots, sourceKey: card.sourceKey)
    _ = r.catalog.rename(1, to: "sam")
    r.toggle(1)
    r.vote(.yes)
    r.load(index(20).shots, sourceKey: card.sourceKey)
    r.show(.yes, person: 1)
    XCTAssertEqual(r.visible, [0])
    XCTAssertTrue(r.catalog.folders.isEmpty)
  }
  func testNamesAndDuplicateObjects() {
    var card = CameraIndex(device: "camera")
    XCTAssertNil(card.add(folders: [".."], name: "a.jpg", bytes: 1, date: nil, handle: 1))
    XCTAssertNil(card.add(folders: [], name: "../a.jpg", bytes: 1, date: nil, handle: 2))
    XCTAssertNil(card.add(folders: [], name: "clip.mov", bytes: 10, date: nil, handle: 3))
    for _ in 0..<2 {
      _ = card.add(folders: ["photo 1"], name: "a?#.jpg", bytes: 2, date: nil, handle: 42)
    }
    XCTAssertEqual(card.shots.count, 1)
    XCTAssertEqual(card.shots.first?.preview.lastPathComponent, "a?#.jpg")
  }
  func testEmbeddedPreviewBoundaries() {
    var header = Data("FUJIFILMCCD-RAW ".utf8) + Data(repeating: 0, count: 68)
    header.append(contentsOf: [0, 0, 0, 148, 0, 0, 1, 0])
    XCTAssertEqual(RAFPreview.range(header, size: 500), 148..<404)
    XCTAssertNil(RAFPreview.range(header, size: 404))
    XCTAssertNil(RAFPreview.range(header.prefix(91), size: 500))
    header[88] = 255
    XCTAssertNil(RAFPreview.range(header, size: .max))
    XCTAssertNil(RAFPreview.range(Data(repeating: 0, count: 92), size: 500))
  }
}

extension CameraTests {
  func testPartialPairRetainsVotesTagsAndUndo() throws {
    var card = CameraIndex(device: "test")
    var review = Review()
    review.load([], sourceKey: card.sourceKey)
    _ = review.catalog.rename(1, to: "lee")
    _ = card.add(folders: ["DCIM"], name: "two.raf", bytes: 2000, date: nil, handle: 1)
    review.receive(card.takeChanges(), sourceKey: card.sourceKey)
    let originalID = try XCTUnwrap(review.selection?.id)
    review.toggle(1)
    review.vote(.yes)
    review.catalog.positions[card.sourceKey] = originalID
    _ = card.add(folders: ["DCIM"], name: "two.jpg", bytes: 1000, date: nil, handle: 2)
    review.receive(card.takeChanges(), sourceKey: card.sourceKey)
    XCTAssertEqual(review.shots.count, 1)
    XCTAssertEqual(review.selection?.format, "raw + jpeg")
    XCTAssertEqual(review.mark(0).people, [1])
    XCTAssertEqual(review.yes, 1)
    XCTAssertNil(review.catalog.marks[originalID])
    XCTAssertEqual(review.catalog.positions[card.sourceKey], review.selection?.id)
    _ = card.add(folders: ["DCIM"], name: "one.jpg", bytes: 1000, date: nil, handle: 3)
    review.receive(card.takeChanges(), sourceKey: card.sourceKey)
    XCTAssertEqual(review.current, 1)
    XCTAssertEqual(review.selection?.name, "one")
    review.undo()
    XCTAssertEqual(review.selection?.name, "two")
    XCTAssertEqual(review.yes, 0)
    XCTAssertEqual(review.mark(0).people, [1])
    review.undo()
    XCTAssertTrue(review.mark(0).people.isEmpty)
    XCTAssertTrue(card.takeChanges().isEmpty)
  }

  func testNewArrivalsDoNotMoveSelectionOrClearFilters() {
    var card = CameraIndex(device: "test")
    var review = Review()
    _ = review.catalog.rename(1, to: "lee")
    review.load([], sourceKey: card.sourceKey)
    for i in [9, 10, 2, 1] {
      for _ in 0..<2 {
        _ = card.add(folders: [], name: "photo\(i).jpg", bytes: 100, date: nil, handle: UInt32(i))
        review.receive(card.takeChanges(), sourceKey: card.sourceKey)
      }
      if i == 10 {
        review.select(1)
        review.toggle(1)
        review.vote(.yes)
        review.show(.yes, person: 1)
      }
    }
    XCTAssertEqual(review.shots.count, 4)
    XCTAssertEqual(review.visible, [1])
    XCTAssertEqual(review.selection?.name, "photo10")
    XCTAssertEqual(review.filter, .yes)
    XCTAssertEqual(review.person, 1)
    review.undo()
    XCTAssertEqual(review.selection?.name, "photo10")
    XCTAssertNil(review.mark(1).vote)
  }

  func testResumeLaterBatchOnlyBeforeUserInteraction() {
    var card = CameraIndex(device: "test")
    for i in 1...3 {
      _ = card.add(folders: [], name: "p\(i).jpg", bytes: 10, date: nil, handle: UInt32(i))
    }
    let shots = card.shots
    var r = Review()
    r.catalog.positions[card.sourceKey] = shots[2].id
    r.load([], sourceKey: card.sourceKey)
    r.receive(Array(shots.prefix(2)), sourceKey: card.sourceKey)
    XCTAssertEqual(r.selection, shots[0])
    var moved = r
    moved.move(1)
    var voted = r
    voted.vote(.yes)
    r.receive([shots[2]], sourceKey: card.sourceKey)
    moved.receive([shots[2]], sourceKey: card.sourceKey)
    voted.receive([shots[2]], sourceKey: card.sourceKey)
    XCTAssertEqual(r.selection, shots[2])
    XCTAssertEqual(moved.selection, shots[1])
    XCTAssertEqual(voted.selection, shots[1])
  }

  func testBatchedCatalogMatchesCompleteScan() {
    var card = CameraIndex(device: "test")
    var review = Review()
    review.load([], sourceKey: card.sourceKey)
    for i in 0..<1272 {
      let name = i < 976 ? "p\(i).JPG" : "p\(i-976).RAF"
      _ = card.add(folders: [], name: name, bytes: 100, date: nil, handle: UInt32(i))
      if i % 20 == 0 { review.receive(card.takeChanges(), sourceKey: card.sourceKey) }
    }
    review.receive(card.takeChanges(), sourceKey: card.sourceKey)
    XCTAssertEqual(review.shots.count, 976)
    XCTAssertEqual(review.shots.filter { $0.files.count == 2 }.count, 296)
    XCTAssertEqual(Set(review.shots.map(\.id)), Set(card.shots.map(\.id)))
    XCTAssertEqual(review.current, 0)
  }
}
