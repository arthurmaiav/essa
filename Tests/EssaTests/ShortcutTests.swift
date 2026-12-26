import AppKit
import ReviewCore
import XCTest

@testable import Essa

final class ShortcutTests: XCTestCase {
  @MainActor
  func testArrowNavigationAndVoting() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    for i in 1...4 { try Data().write(to: folder.appendingPathComponent("\(i).jpg")) }
    let session = Session(storage: folder.appendingPathComponent("catalog.json"))
    session.folder = folder
    session.review.load(try Library.scan(folder), folder: folder)

    func press(_ key: NSEvent.SpecialKey, repeat held: Bool = false) throws {
      let chars = String(try XCTUnwrap(Unicode.Scalar(key.rawValue)))
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero,
          modifierFlags: [.function, .numericPad], timestamp: 0, windowNumber: 0, context: nil,
          characters: chars, charactersIgnoringModifiers: chars, isARepeat: held, keyCode: 0))
      XCTAssertTrue(session.handleReviewKey(event))
    }

    try press(.downArrow)
    try press(.downArrow, repeat: true)
    XCTAssertEqual(session.review.position, 3)
    try press(.upArrow)
    XCTAssertEqual(session.review.position, 2)
    XCTAssertEqual(session.review.yes + session.review.no, 0)
    try press(.leftArrow)
    try press(.leftArrow, repeat: true)
    XCTAssertEqual(session.review.mark(1).vote, .no)
    XCTAssertEqual(session.review.position, 3)
    try press(.rightArrow)
    try press(.rightArrow, repeat: true)
    XCTAssertEqual(session.review.mark(2).vote, .yes)
    XCTAssertEqual(session.review.position, 4)
    XCTAssertNil(session.review.mark(3).vote)
    session.undo()
    XCTAssertEqual(session.review.position, 3)
    XCTAssertNil(session.review.mark(2).vote)
    try session.flush()
  }
}
