import ReviewCore
import SwiftUI
import UniformTypeIdentifiers

func fileSize(_ bytes: Int) -> String {
  ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
}

// Blocking device reads, directory traversal and checksums stay off the UI
// actor. Propagate cancellation into the synchronous, chunked operations.
func recoveryWork<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
  try Task.checkCancellation()
  let task = Task.detached(priority: .userInitiated) {
    let activity = ProcessInfo.processInfo.beginActivity(
      options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recovering photos")
    defer { ProcessInfo.processInfo.endActivity(activity) }
    return try work()
  }
  return try await withTaskCancellationHandler {
    try await task.value
  } onCancel: {
    task.cancel()
  }
}

struct RecoveryPicker: View {
  @ObservedObject var session: Session
  let initialBackup: URL?
  @StateObject private var reader = CardReader()
  @State private var operation: Task<Void, Never>?
  @State private var status = ""
  @State private var progress: BackupProgress?
  @State private var message: String?
  @State private var backup: URL?
  @State private var pendingScan = false
  @State private var started = false
  @State private var stopping = false

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label("recover deleted photos", systemImage: "sdcard")
        .font(.title3.weight(.medium))
      if operation != nil {
        working
      } else if pendingScan, let backup {
        Text("backup verified").font(.headline)
        Button("scan backup") { scan(backup) }.keyboardShortcut(.defaultAction)
      } else if reader.watching {
        cards
      } else {
        Text(
          "keep the card out until the next step. taking more photos can overwrite the ones you deleted."
        )
        HStack(spacing: 10) {
          Button("use a card reader", systemImage: "sdcard") {
            message = nil
            reader.start()
            if !reader.watching { message = ReaderError.unavailable.localizedDescription }
          }.buttonStyle(.borderedProminent)
          Button("open backup…", systemImage: "doc") { chooseBackup() }
        }.controlSize(.large)
        Text(
          "preview deleted jpeg and fujifilm raf files on fat or exfat cards. if you have a .dd or .img backup, open it directly."
        )
        .font(.callout).foregroundStyle(.secondary)
      }
      if let message {
        Label(message, systemImage: "exclamationmark.triangle")
          .font(.callout).textSelection(.enabled)
      }
      HStack {
        if let backup {
          Button("show backup", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([backup])
          }.buttonStyle(.borderless).help(backup.path)
        }
        Spacer()
        if let operation {
          Button(stopping ? "stopping…" : "cancel") {
            stopping = true
            operation.cancel()
          }.disabled(stopping).keyboardShortcut(.cancelAction)
        } else {
          if reader.watching {
            Button("back") {
              reader.stop()
              message = nil
            }
          }
          Button("close") { session.recoveryRequest = nil }.keyboardShortcut(.cancelAction)
        }
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .padding(24).frame(width: 460)
    .interactiveDismissDisabled(operation != nil)
    .onAppear {
      if !started, let initialBackup { scan(initialBackup) }
      started = true
    }
    .onDisappear {
      operation?.cancel()
      if reader.watching { reader.stop() }
    }
  }

  private var cards: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("lock the card and insert it in your mac or an sd reader. keep the camera disconnected.")
      Text(
        "while this window is open, essa asks macos to keep recognized sd cards unmounted. some usb readers ignore the lock switch."
      )
      .foregroundStyle(.secondary).font(.callout)
      if reader.cards.isEmpty {
        HStack {
          ProgressView().controlSize(.small)
          Text("waiting for a card…").foregroundStyle(.secondary)
        }
      } else {
        ForEach(reader.cards) { card in
          Divider()
          HStack {
            VStack(alignment: .leading, spacing: 3) {
              Text("\(card.name.isEmpty ? card.disk : card.name) · \(fileSize(card.size))")
                .lineLimit(1).truncationMode(.middle).fontWeight(.medium)
              Text("\(card.disk) · \(card.locked ? "read-only" : "write lock unconfirmed")")
                .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("back up…") { copyCard(card) }.help("needs \(fileSize(card.size)) free")
          }
          if !card.reader {
            Text(
              "macos lists this as removable usb storage. check its name and size before selecting it."
            )
            .font(.callout).foregroundStyle(.secondary)
          }
        }
        Text(
          "essa will unmount the card, copy it to your mac and verify the backup. macos may ask for read access. keep the backup private. it includes deleted files."
        )
        .foregroundStyle(.secondary).font(.callout)
      }
    }
  }

  private var working: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let progress {
        HStack {
          Text(progress.verifying ? "checking the backup…" : "copying the card…")
          Spacer()
          Text(progress.fraction, format: .percent).monospacedDigit()
        }
        ProgressView(value: progress.fraction)
        Text(
          "\(fileSize(progress.bytes)) of \(fileSize(progress.total)) · leave the card connected"
        )
        .font(.callout).foregroundStyle(.secondary).monospacedDigit()
      } else {
        HStack {
          ProgressView().controlSize(.small)
          Text(status)
        }
      }
    }
  }

  private func chooseBackup() {
    let panel = NSOpenPanel()
    panel.message = "choose an uncompressed card backup (.dd or .img)."
    panel.prompt = "scan backup"
    panel.allowedContentTypes = ["dd", "img"].compactMap { UTType(filenameExtension: $0) }
    if panel.runModal() == .OK, let url = panel.url { scan(url) }
  }

  private func run(_ activity: @escaping @MainActor () async throws -> Void) {
    guard operation == nil else { return }
    session.recoveryRunning = true
    backup = nil
    pendingScan = false
    message = nil
    progress = nil
    stopping = false
    operation = Task { @MainActor in
      defer {
        operation = nil
        session.recoveryRunning = false
      }
      do {
        try await activity()
      } catch is CancellationError {
        message =
          backup == nil
          ? "stopped. any incomplete backup was removed." : "scan stopped. your backup is safe."
      } catch {
        message = error.localizedDescription
      }
    }
  }

  private func scan(_ url: URL) {
    run { try await openBackup(url) }
  }

  private func openBackup(_ url: URL) async throws {
    backup = url
    progress = nil
    status = "looking for deleted photos…"
    let library = try await recoveryWork {
      try RecoveryLibrary.scan(url) { count in
        Task { @MainActor in
          if count > 0 { status = "found \(count) files so far…" }
        }
      }
    }
    try Task.checkCancellation()
    guard !library.shots.isEmpty else {
      message =
        "no deleted jpeg or raf files passed the checks. keep this backup if you want to try a deeper scan with another recovery tool."
      return
    }
    session.reviewRecovery(library)
  }

  private func copyCard(_ card: SDCard) {
    run {
      status = "unmounting \(card.disk)…"
      try await reader.unmount(card)
      try Task.checkCancellation()
      let panel = NSOpenPanel()
      panel.canChooseDirectories = true
      panel.canChooseFiles = false
      panel.canCreateDirectories = true
      panel.directoryURL = URL.picturesDirectory
      panel.message =
        "choose a folder on your mac with \(fileSize(card.size)) free for the card backup. recovered photos will need additional space."
      panel.prompt = "back up card"
      guard panel.runModal() == .OK, let folder = panel.url else { return }
      status = "waiting for macos to allow read access…"
      let url: URL
      do {
        url = try await recoveryWork {
          let file = try card.readOnlyHandle()
          defer { try? file.close() }
          return try CardBackup.create(reading: file, size: card.size, in: folder) { value in
            Task { @MainActor in progress = value }
          }
        }
      } catch RecoveryError.manifest(let image) {
        url = image
        message = RecoveryError.manifest(image).localizedDescription
      }
      backup = url
      progress = nil
      status = "ejecting the card…"
      do {
        try await reader.eject(card)
      } catch {
        // Never discard a verified backup because a reader couldn't eject.
        message = [message, ReaderError.eject.localizedDescription].compactMap { $0 }
          .joined(separator: " ")
      }
      reader.stop()
      if message != nil {
        pendingScan = true
        return
      }
      try await openBackup(url)
    }
  }
}

struct RecoveryBar: View {
  let library: RecoveryLibrary
  let picks: Int
  let recover: (Bool) -> Void
  @State private var details = false

  var body: some View {
    HStack(spacing: 12) {
      Button {
        details.toggle()
      } label: {
        HStack(spacing: 6) {
          Image(systemName: "info.circle")
          Text("\(library.shots.count) deleted \(library.shots.count == 1 ? "photo" : "photos")")
          if library.skipped > 0 {
            Text("· \(library.skipped) skipped").foregroundStyle(.secondary)
          }
        }
      }.buttonStyle(.plain)
        .popover(isPresented: $details) {
          VStack(alignment: .leading, spacing: 12) {
            Text("\(library.fileSystem) · \(library.fileCount) files").font(.headline)
            Text(
              "these previews come from a backup. some deleted files may be incomplete. check the photos you save before reusing the card."
            )
            if library.fileSystem != "exFAT" {
              Text(
                "when the card erased the first letter of a filename, essa uses an underscore in its place."
              )
              .foregroundStyle(.secondary)
            }
            if library.skipped > 0 {
              Text("essa skipped \(library.skipped) damaged, reused or ambiguous entries.")
                .foregroundStyle(.secondary)
            }
            Button("show backup in finder") {
              NSWorkspace.shared.activateFileViewerSelecting([library.backup])
            }
          }.padding(18).frame(width: 320)
        }
      Spacer()
      if picks > 0 {
        Button("recover \(picks) \(picks == 1 ? "pick" : "picks")…") { recover(false) }
          .buttonStyle(.borderedProminent)
      } else {
        Text("mark the ones to keep with →").foregroundStyle(.secondary)
      }
      Button("recover all…") { recover(true) }
    }
    .controlSize(.small).font(.callout)
    .padding(.horizontal, 16).frame(height: 40)
    .background(.bar).overlay(alignment: .bottom) { Divider() }
  }
}
