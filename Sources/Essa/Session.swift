import AppKit
import ImageCaptureCore
import ReviewCore
import SwiftUI

struct RecoveryRequest: Identifiable {
  let id = UUID()
  let backup: URL?
}

@MainActor
final class Session: ObservableObject {
  @Published var review: Review
  @Published var folder: URL?
  let camera = Camera()
  @Published var cameraPicker = false
  @Published private(set) var cameraKey: String?
  @Published private(set) var scanning = false
  var usingCamera: Bool { cameraKey != nil }
  @Published var recoveryRequest: RecoveryRequest?
  @Published private(set) var recovery: RecoveryLibrary?
  @Published var recoveryRunning = false
  @Published private(set) var recoveringAll = false
  @Published private(set) var recoveryTask: Task<Void, Never>?
  private var recoveryID: UUID?
  var hasSource: Bool { usingCamera || folder != nil || recovery != nil }
  var exportAction: String { recovery != nil ? "recover" : usingCamera ? "import" : "export" }
  private var sourceKey: String? { recovery?.sourceKey ?? cameraKey ?? folder?.path }

  func beginRecovery(_ backup: URL? = nil) {
    guard !modal, !blocked, !scanning else { return }
    pendingCamera = nil
    recoveryRequest = RecoveryRequest(backup: backup)
  }

  func reviewRecovery(_ library: RecoveryLibrary) {
    if usingCamera { camera.close() }
    cameraKey = nil
    pendingCamera = nil
    folder = nil
    recovery = library
    generation += 1
    review.load(library.shots, sourceKey: library.sourceKey)
    grid = true
    zoom = false
    beforeDone = nil
    recoveryRequest = nil
    save()
  }

  func closeRecovery() {
    guard !modal, recovery != nil else { return }
    recovery = nil
    generation += 1
    beforeDone = nil
    review = Review(catalog: review.catalog)
    save()
  }

  var openingCamera: Bool { scanning && !usingCamera }
  private weak var pendingCamera: ICCameraDevice?

  func browseCamera() {
    guard !modal, !blocked, !usingCamera else { return }
    if let fuji = camera.fuji { connect(fuji) } else { cameraPicker = true }
  }

  func connect(_ device: ICCameraDevice) {
    guard !usingCamera, !scanning, !blocked, camera.devices.contains(device) else { return }
    pendingCamera = nil
    cameraPicker = false
    scanning = true
    camera.open(device)
  }

  func connectIfAvailable() {
    guard !modal, !usingCamera, recovery == nil, let device = pendingCamera else { return }
    pendingCamera = nil
    connect(device)
  }

  private func watchCameras() {
    camera.detected = { [weak self] device in
      guard let self, !self.usingCamera, !self.openingCamera else { return }
      if self.cameraPicker {
        if let fuji = self.camera.fuji { self.connect(fuji) }
      } else if self.recoveryRequest == nil, self.recovery == nil,
        self.camera.opensAutomatically(device)
      {
        // Let a folder scan, copy or modal interaction finish first.
        self.pendingCamera = device
        self.connectIfAvailable()
      }
    }
    camera.onBatch = { [weak self] shots, key, complete in
      guard let self else { return }
      if self.openingCamera {
        self.folder = nil
        self.recovery = nil
        self.cameraKey = key
        self.review.load([], sourceKey: key)
        self.generation += 1
        self.grid = false
        self.beforeDone = nil
        self.zoom = false
      }
      guard self.cameraKey == key else { return }
      self.scanning = !complete
      self.review.receive(shots, sourceKey: key)
      if complete { self.save() }
    }
    camera.disconnected = { [weak self] reason in self?.leaveCamera(reason) }
    camera.start()
  }

  func leaveCamera(_ message: String? = nil) {
    camera.close()
    scanning = false
    if busy == nil { error = message }
    guard usingCamera else { return }
    cameraKey = nil
    exporting = false
    pendingExport = nil
    editing = nil
    peopleOpen = false
    beforeDone = nil
    generation += 1
    review = Review(catalog: review.catalog)
    save()
  }

  @Published var grid = false
  @Published var busy: String?
  @Published var error: String?
  @Published var editing: Int?
  @Published var draft = ""
  @Published var namingError = false
  @Published var exporting = false
  @Published var exportFolderName = ExportFolder.picks.name
  var exportFolder: ExportFolder { ExportFolder(exportFolderName) }
  @Published private(set) var pendingExport: (files: [URL], output: ExportFolder)?
  @Published private var choosing = false
  @Published var zoom = false
  @Published var peopleOpen = false
  @Published var generation = 0
  @Published private var beforeDone: (Decision, Int, Bool)?
  var done: Bool { beforeDone != nil }
  var keys: [Int] { review.catalog.names.keys.sorted() }
  var free: Int? { (1...9).first { review.catalog.names[$0] == nil } }
  var modal: Bool {
    openingCamera || cameraPicker || busy != nil || editing != nil || exporting || error != nil
      || peopleOpen || choosing || pendingExport != nil || recoveryRequest != nil
      || recoveryRunning
  }
  var picks: [Shot] {
    review.visible.filter { review.mark($0).vote == .yes }.map { review.shots[$0] }
  }

  private let storage: URL
  private let saves = DispatchQueue(label: "essa.save", qos: .utility)
  private var pending: DispatchWorkItem?
  private var blocked = false

  // Preserve the original catalog path so existing picks and tags survive the rename.
  init(storage: URL = URL.applicationSupportDirectory.appending(path: "stillroom/catalog.json")) {
    self.storage = storage
    do { review = Review(catalog: try .read(storage)) } catch {
      review = Review()
      blocked = true
      self.error =
        "couldn’t read the catalog at \(storage.path). saving is disabled to preserve its contents."
    }
  }

  func start() {
    guard !blocked else { return }
    watchCameras()
    if CommandLine.arguments.contains("--browse-camera") {
      Task {
        await Task.yield()
        browseCamera()
      }
      return
    }
    if let i = CommandLine.arguments.firstIndex(of: "--open-folder"),
      CommandLine.arguments.indices.contains(i + 1)
    {
      open(URL(fileURLWithPath: CommandLine.arguments[i + 1], isDirectory: true))
      return
    }
    guard !openingCamera, let last = review.catalog.folders.first,
      FileManager.default.fileExists(atPath: last.path)
    else { return }
    open(last)
  }

  func save() {
    guard !blocked else { return }
    if let sourceKey, let photo = review.selection {
      review.catalog.positions[sourceKey] = photo.id
    }
    pending?.cancel()
    let snapshot = review.catalog
    let url = storage
    let work = DispatchWorkItem { [weak self] in
      do { try snapshot.write(url) } catch {
        DispatchQueue.main.async {
          self?.error = "couldn’t save your choices. " + error.localizedDescription
        }
      }
    }
    pending = work
    saves.asyncAfter(deadline: .now() + 0.22, execute: work)
  }

  func flush() throws {
    guard !blocked, pending != nil else { return }
    pending?.cancel()
    let snapshot = review.catalog
    try saves.sync { try snapshot.write(storage) }
  }

  func choose() {
    guard !modal else { return }
    choosing = true
    defer { choosing = false }
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.prompt = "open folder"
    panel.message = "choose a folder of jpeg or raf photos. subfolders are included."
    if panel.runModal() == .OK, let url = panel.url { open(url) }
  }

  func open(_ url: URL) {
    guard busy == nil, !blocked else { return }
    busy = "reading folder…"
    Task {
      defer { busy = nil }
      do {
        let items = try await Task.detached(priority: .userInitiated) { try Library.scan(url) }
          .value
        guard !items.isEmpty else {
          error = "no jpeg or raf photos found. choose a folder that contains photos."
          return
        }
        if usingCamera {
          camera.close()
          scanning = false
          cameraKey = nil
        }
        generation += 1
        recovery = nil
        folder = url
        review.load(items, folder: url)
        grid = false
        zoom = false
        beforeDone = nil
        save()
      } catch {
        self.error = "couldn’t open this folder. " + error.localizedDescription
      }
    }
  }

  func vote(_ value: Decision) {
    guard !done else { return }
    review.vote(value)
    zoom = false
    save()
  }

  func move(_ delta: Int) {
    review.move(delta)
    zoom = false
    save()
  }
  func select(_ index: Int) {
    review.select(index)
    grid = false
    beforeDone = nil
    zoom = false
    save()
  }
  func show(_ filter: Decision, person: Int?) {
    beforeDone = nil
    zoom = false
    review.show(filter, person: person)
  }
  func toggleDone() {
    if let (old, index, wasGrid) = beforeDone {
      review.show(old, person: review.person)
      review.select(index)
      grid = wasGrid
      beforeDone = nil
    } else {
      beforeDone = (review.filter, review.current, grid)
      review.show(.yes, person: review.person)
      grid = true
    }
    zoom = false
  }
  func toggleGrid(_ new: Bool) {
    review.stayHere()
    beforeDone = nil
    grid = new
    zoom = false
  }
  func undo() {
    beforeDone = nil
    zoom = false
    review.undo()
    save()
  }
  func edit(_ number: Int) {
    review.stayHere()
    peopleOpen = false
    draft = review.catalog.names[number] ?? ""
    namingError = false
    editing = number
  }
  func submitName() {
    guard let number = editing else { return }
    let fresh = review.catalog.names[number] == nil
    guard review.catalog.rename(number, to: draft) else {
      namingError = true
      return
    }
    if fresh { review.toggle(number) }
    editing = nil
    save()
  }
  func tag(_ n: Int) {
    guard review.selection != nil, !done else { return }
    if review.catalog.names[n] == nil {
      edit(n)
    } else {
      review.toggle(n)
      save()
    }
  }
  func requestExport(all: Bool = false) {
    guard !modal, !scanning, all ? recovery != nil : review.yes > 0 else { return }
    recoveringAll = all
    exportFolderName = recovery == nil ? ExportFolder.picks.name : ExportFolder.recovered.name
    if !all && !done { toggleDone() }
    exporting = true
  }
  func prepareExport(_ files: [URL]) {
    let output = exportFolder
    guard exporting, !files.isEmpty, output.problem == nil else { return }
    pendingExport = (files, output)
    exporting = false
  }

  func exportSheetClosed() {
    guard let (files, output) = pendingExport else { return }
    pendingExport = nil
    guard hasSource else { return }
    let originalGeneration = generation
    choosing = true
    Task {
      defer { choosing = false }
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.canCreateDirectories = true
      panel.message =
        "choose where to create “\(output.name)”. if the name is taken, essa adds a number."
      let action = recovery != nil ? "recover" : usingCamera ? "import" : "copy"
      panel.prompt = "\(action) \(files.count) \(files.count == 1 ? "file" : "files")"
      guard panel.runModal() == .OK, let destination = panel.url else { return }
      guard generation == originalGeneration else { return }
      if let recovery {
        saveRecovery(recovery, files: files, to: destination, output: output)
        return
      }
      if usingCamera {
        busy = "importing from camera…"
        defer { busy = nil }
        do {
          let (result, copies) = try await camera.download(files, to: destination, output: output) {
            count in
            self.busy = "importing \(count) of \(files.count)…"
          }
          showCopies(result, copies: copies)
        } catch {
          self.error =
            "import stopped. some files may already have copied. " + error.localizedDescription
        }
        return
      }
      guard let folder else { return }
      busy = "copying originals…"
      defer { busy = nil }
      do {
        let result = try await Task.detached(priority: .userInitiated) { [self] in
          try Library.export(files, from: folder, to: destination, output: output) { count in
            DispatchQueue.main.async { [weak self] in
              self?.busy = "copying \(count) of \(files.count)…"
            }
          }
        }.value
        NSWorkspace.shared.activateFileViewerSelecting([result])
      } catch {
        self.error =
          "export stopped. some files may already have copied. " + error.localizedDescription
      }
    }
  }

  private func saveRecovery(
    _ library: RecoveryLibrary, files: [URL], to destination: URL, output: ExportFolder
  ) {
    let id = UUID()
    recoveryID = id
    busy = "recovering \(files.count) files…"
    recoveryTask = Task {
      defer {
        recoveryID = nil
        recoveryTask = nil
        busy = nil
      }
      do {
        let (result, copies) = try await recoveryWork { [self] in
          try library.recover(files, to: destination, output: output) { count in
            Task { @MainActor in
              guard self.recoveryID == id else { return }
              self.busy = "recovering \(count) of \(files.count)…"
            }
          }
        }
        showCopies(result, copies: copies)
      } catch is CancellationError {
        self.error = "recovery stopped. completed photos are in the destination folder."
      } catch {
        self.error = "recovery stopped. " + error.localizedDescription
      }
    }
  }

  // Carry decisions across to the local copy without changing its metadata.
  private func showCopies(_ result: URL, copies: [URL: URL]) {
    for shot in review.shots {
      for file in shot.files.compactMap({ copies[$0] }) {
        review.catalog.marks[Library.localID(file)] = review.catalog.marks[shot.id]
      }
    }
    review.catalog.folders.removeAll { $0 == result }
    review.catalog.folders.insert(result, at: 0)
    review.catalog.folders = Array(review.catalog.folders.prefix(20))
    save()
    NSWorkspace.shared.activateFileViewerSelecting([result])
  }

  func handle(_ event: NSEvent) -> Bool {
    guard !modal, hasSource, NSApp.keyWindow?.isMainWindow == true,
      event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
      !(NSApp.keyWindow?.firstResponder is NSTextView)
    else { return false }
    return handleReviewKey(event)
  }

  func handleReviewKey(_ event: NSEvent) -> Bool {
    switch event.specialKey {
    case .upArrow:
      move(-1)
      return true
    case .downArrow:
      move(1)
      return true
    case .leftArrow, .rightArrow:
      // A held vote key must never apply to the next photo.
      if !event.isARepeat { vote(event.specialKey == .rightArrow ? .yes : .no) }
      return true
    default:
      break
    }
    let k = event.charactersIgnoringModifiers?.lowercased() ?? ""
    guard
      ["d", "f", " ", "\u{7f}", "\u{1b}"].contains(k)
        || Int(k).map({ (1...9).contains($0) }) == true
    else { return false }
    if event.isARepeat { return true }
    switch k {
    case "f": vote(.yes)
    case "d": vote(.no)
    case " ": toggleGrid(!grid)
    case "\u{7f}": undo()
    case "\u{1b}":
      if zoom { zoom = false } else if done { toggleDone() } else { show(.all, person: nil) }
    default: if let n = Int(k) { tag(n) }
    }
    return true
  }
}
