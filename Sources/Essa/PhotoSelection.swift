import Foundation
import ReviewCore

// Review keeps a shot in the same slot when its RAW or JPEG arrives later.
// Resolve the slots to files only once the camera has finished pairing them.
struct PhotoSelection {
  private(set) var indices = IndexSet()
  private(set) var focus: Int?
  private var anchor: Int?

  mutating func toggle(_ index: Int, in visible: [Int], extending: Bool) {
    guard let end = visible.firstIndex(of: index) else { return }
    focus = index
    if extending, let anchor, let start = visible.firstIndex(of: anchor) {
      indices.formUnion(IndexSet(visible[min(start, end)...max(start, end)]))
    } else if indices.contains(index) {
      indices.remove(index)
      anchor = nil
    } else {
      indices.insert(index)
      anchor = index
    }
  }

  mutating func selectAll(_ visible: [Int]) {
    indices = IndexSet(visible)
    anchor = nil
  }

  func shots(in review: Review) -> [Shot] {
    review.visible.compactMap { indices.contains($0) ? review.shots[$0] : nil }
  }

  mutating func move(_ delta: Int, in review: Review) {
    guard let position = review.visible.firstIndex(of: focus ?? review.current) else { return }
    let next = position + delta
    if review.visible.indices.contains(next) { focus = review.visible[next] }
  }
}

// Both the sheet and the final copy use this exact set of shots.
struct ExportRequest: Identifiable {
  enum Scope { case keepers, selected, all }
  let id = UUID()
  let scope: Scope
  let shots: [Shot]
}
