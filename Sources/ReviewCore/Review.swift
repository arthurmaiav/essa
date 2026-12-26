import Foundation

package enum Decision: String, Codable, CaseIterable, Sendable {
  case all, yes, no
}

package struct Mark: Codable, Equatable, Sendable {
  package var vote: Decision?
  package var people: Set<Int> = []
  package init() {}
}

package struct Catalog: Codable, Sendable {
  package var names: [Int: String] = [:]
  package var marks: [String: Mark] = [:]
  package var folders: [URL] = []
  package var positions: [String: String] = [:]
  package init() {}
  package static func read(_ url: URL) throws -> Catalog {
    if !FileManager.default.fileExists(atPath: url.path) { return Catalog() }
    return try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: url))
  }
  package func write(_ url: URL) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(self).write(to: url, options: .atomic)
  }
  package mutating func rename(_ number: Int, to value: String) -> Bool {
    let name = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    guard (1...9).contains(number), (1...32).contains(name.count),
      !names.contains(where: { $0.key != number && $0.value == name })
    else { return false }
    names[number] = name
    return true
  }
}

package struct Review {
  package private(set) var shots: [Shot] = []
  package private(set) var visible: [Int] = []
  package private(set) var current = 0
  package private(set) var filter = Decision.all
  package private(set) var person: Int?
  package private(set) var yes = 0
  package private(set) var no = 0
  package private(set) var total = 0
  package var catalog: Catalog
  private var slots: [URL: Int] = [:]
  private var advanceWhenAvailable = false
  private var pendingResume: String?

  package mutating func stayHere() {
    pendingResume = nil
    advanceWhenAvailable = false
  }

  private var history: [(index: Int, old: Mark, filter: Decision, person: Int?)] = []
  package var canUndo: Bool { !history.isEmpty }
  package var selection: Shot? { visible.isEmpty ? nil : shots[current] }
  package var position: Int { (visible.firstIndex(of: current) ?? -1) + 1 }
  package init(catalog: Catalog = Catalog()) { self.catalog = catalog }

  package mutating func load(_ items: [Shot], folder: URL) {
    load(items, sourceKey: folder.path)
    catalog.folders.removeAll { $0 == folder }
    catalog.folders.insert(folder, at: 0)
    catalog.folders = Array(catalog.folders.prefix(20))
  }

  package mutating func load(_ items: [Shot], sourceKey: String) {
    shots = items
    history.removeAll()
    slots.removeAll()
    pendingResume = items.isEmpty ? catalog.positions[sourceKey] : nil
    advanceWhenAvailable = false
    filter = .all
    person = nil
    current = items.firstIndex { $0.id == catalog.positions[sourceKey] } ?? 0
    rebuild()
  }
  // Keep each published slot stable: the selection, filmstrip and undo stack
  // refer to indices, even when the camera sends files out of name order.
  package mutating func receive(_ batch: [Shot], sourceKey: String) {
    guard !batch.isEmpty else { return }
    let oldEnd = visible.last
    for item in batch {
      let index: Int
      if let existing = item.files.compactMap({ slots[$0] }).first {
        index = existing
        let oldID = shots[index].id
        if oldID != item.id {
          // A pair has a different permanent id from either partial file.
          // Merge prior saved choices with work done during this scan.
          let saved = catalog.marks[item.id] ?? Mark()
          let partial = catalog.marks.removeValue(forKey: oldID) ?? Mark()
          var merged = saved
          if let vote = partial.vote { merged.vote = vote }
          merged.people.formUnion(partial.people)
          if merged != Mark() { catalog.marks[item.id] = merged }
          for j in history.indices where history[j].index == index {
            let old = history[j].old
            history[j].old.vote = old.vote ?? saved.vote
            history[j].old.people.formUnion(saved.people)
          }
          if catalog.positions[sourceKey] == oldID { catalog.positions[sourceKey] = item.id }
          shots[index] = item
        }
      } else {
        index = shots.count
        shots.append(item)
      }
      for file in item.files { slots[file] = index }
      if item.id == pendingResume {
        current = index
        pendingResume = nil
      }
    }
    rebuild()
    if advanceWhenAvailable, let end = oldEnd, let next = visible.first(where: { $0 > end }) {
      current = next
      advanceWhenAvailable = false
    }
  }

  package func mark(_ i: Int) -> Mark { catalog.marks[shots[i].id] ?? Mark() }
  package mutating func show(_ decision: Decision, person: Int?) {
    stayHere()
    self.person = person
    filter = decision
    rebuild()
  }
  private mutating func rebuild() {
    yes = 0
    no = 0
    total = 0
    visible.removeAll(keepingCapacity: true)
    for i in shots.indices {
      let value = mark(i)
      if let person, !value.people.contains(person) { continue }
      total += 1
      if value.vote == .yes { yes += 1 }
      if value.vote == .no { no += 1 }
      if filter == .all || filter == value.vote { visible.append(i) }
    }
    if !visible.contains(current) { current = visible.first ?? 0 }
  }
  package mutating func select(_ index: Int) {
    stayHere()
    if visible.contains(index) { current = index }
  }
  package mutating func move(_ delta: Int) {
    stayHere()
    let offset = position - 1 + delta
    if visible.indices.contains(offset) { current = visible[offset] }
  }
  private mutating func record(_ new: Mark) {
    let id = shots[current].id
    let old = mark(current)
    if old == new { return }
    history.append((current, old, filter, person))
    catalog.marks[id] = new == Mark() ? nil : new
  }
  package mutating func vote(_ value: Decision) {
    guard selection != nil, value != .all else { return }
    var new = mark(current)
    let old = new.vote
    let offset = position - 1
    pendingResume = nil
    advanceWhenAvailable = current == visible.last && filter == .all
    new.vote = value
    record(new)
    if old != value {
      yes += (value == .yes ? 1 : 0) - (old == .yes ? 1 : 0)
      no += (value == .no ? 1 : 0) - (old == .no ? 1 : 0)
    }
    if filter != .all && value != filter { visible.remove(at: offset) }
    if !visible.isEmpty {
      current =
        visible[min(offset + (filter == .all || filter == value ? 1 : 0), visible.count - 1)]
    }
  }
  package mutating func toggle(_ n: Int) {
    guard selection != nil, catalog.names[n] != nil else { return }
    stayHere()
    var value = mark(current)
    if !value.people.insert(n).inserted { value.people.remove(n) }
    record(value)
    if person == n {
      person = nil
      rebuild()
    }
  }
  package mutating func undo() {
    guard let action = history.popLast() else { return }
    current = action.index
    catalog.marks[shots[current].id] = action.old == Mark() ? nil : action.old
    show(action.filter, person: action.person)
  }
}
