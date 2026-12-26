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
