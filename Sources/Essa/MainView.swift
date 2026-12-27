import ImageCaptureCore
import ReviewCore
import SwiftUI

private let accent = Color(red: 0.97, green: 0.43, blue: 0.13)
private let espresso = Color(red: 54 / 255, green: 28 / 255, blue: 23 / 255)
private let cream = Color(red: 253 / 255, green: 244 / 255, blue: 223 / 255)
private let orange = Color(red: 1, green: 154 / 255, blue: 50 / 255)

// The same shape and contrast pair identify each choice at both sizes.
private struct VoteIcon: View {
  let vote: Decision
  let size: CGFloat

  var body: some View {
    Image(systemName: vote == .yes ? "checkmark" : "xmark")
      .font(.system(size: size * 0.46, weight: .bold))
      .foregroundStyle(espresso)
      .frame(width: size, height: size)
      .background(vote == .yes ? orange : cream, in: Circle())
      .accessibilityLabel(vote.rawValue)
  }
}

// Draw the track as well as the selection. macOS can omit the toolbar
// background, and the system segmented picker tints both vote symbols alike.
private struct ToolbarSegments<Value: Hashable, Content: View>: View {
  let options: [Value]
  let selection: Value
  let select: (Value) -> Void
  @ViewBuilder let label: (Value) -> Content
  @Environment(\.colorScheme) private var scheme

  var body: some View {
    HStack(spacing: 0) {
      ForEach(options, id: \.self) { value in
        let selected = value == selection
        Button {
          if !selected { select(value) }
        } label: {
          label(value)
            .frame(width: 38, height: 26)
            .background {
              if selected {
                Capsule()
                  .fill(Color.white.opacity(scheme == .dark ? 0.18 : 1))
                  .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
              }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
    .buttonStyle(.plain)
    .padding(3)
    .background(.primary.opacity(0.09), in: Capsule())
    .fixedSize()
    .accessibilityElement(children: .contain)
  }
}

struct MainView: View {
  @ObservedObject var s: Session
  private var r: Review { s.review }
  @Environment(\.colorScheme) private var scheme
  @State private var dropping = false
  @State private var compactToolbar = false
  @State private var format = Library.Format.both
  var body: some View {
    ZStack {
      Color(nsColor: .windowBackgroundColor).ignoresSafeArea()
      if s.openingCamera {
        Label(s.camera.name, systemImage: "camera").foregroundStyle(.secondary)
      } else if !s.hasSource {
        welcome
      } else {
        VStack(spacing: 0) {
          if let recovery = s.recovery, !s.selecting {
            RecoveryBar(library: recovery, picks: r.yes, recover: { s.requestExport(all: $0) })
              .disabled(s.busy != nil)
          }
          if r.visible.isEmpty {
            Spacer()
            Text(s.done ? "no keepers yet" : "no matching photos").foregroundStyle(.secondary)
            Button("show all photos") { s.show(.all, person: nil) }
              .padding()
            Spacer()
          } else if s.grid || s.selecting {
            thumbnails(grid: true)
          } else if let shot = r.selection {
            HStack(spacing: 0) {
              thumbnails(grid: false).frame(width: 132).background(.regularMaterial)
              Divider()
              VStack(spacing: 12) {
                Photo(
                  shot: shot, generation: s.generation, pixels: s.zoom ? 4800 : 2400, fill: false,
                  next: r.position < r.visible.count ? r.shots[r.visible[r.position]] : nil,
                  camera: s.usingCamera ? s.camera : nil, recovery: s.recovery, scanning: s.scanning
                )
                .scaleEffect(s.zoom ? 2 : 1).clipped()
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                  s.review.stayHere()
                  s.zoom.toggle()
                }
                .contextMenu { savePhoto(r.current) }
                .help("\(shot.name.lowercased()) · \(shot.format) · double-click to zoom")
                if !s.keys.isEmpty { tagBar }
                actions
              }
              .padding(14)
            }
          }
          Divider()
          if let selection = s.selection {
            selectionBar(selection)
          } else {
            statusBar
          }
        }
        .background(Color(nsColor: .underPageBackgroundColor))
      }
      if let busy = s.busy {
        ZStack {
          Color.black.opacity(0.2).ignoresSafeArea()
          VStack(spacing: 12) {
            ProgressView()
            Text(busy)
            if let task = s.recoveryTask {
              Button("stop recovery") { task.cancel() }.keyboardShortcut(.cancelAction)
            }
          }.padding(24).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        }.allowsHitTesting(true)
      }
    }
    .onGeometryChange(for: Bool.self) {
      $0.size.width < 860
    } action: {
      compactToolbar = $0
    }
    .toolbar {
      if let selection = s.selection, !s.openingCamera {
        ToolbarItem(placement: .navigation) {
          Button("cancel") { s.cancelSelection() }
            .help("leave selection · esc")
            .disabled(s.busy != nil)
        }
        ToolbarItem(placement: .principal) {
          Text("\(selection.indices.count) of \(r.visible.count) selected")
            .monospacedDigit().fontWeight(.medium).padding(.horizontal, 12)
        }
        ToolbarItem(placement: .primaryAction) {
          exportButton(selection.indices.count)
        }
      } else if s.hasSource && !s.openingCamera {
        ToolbarItem(placement: .navigation) {
          // A single item preserves the gap even when macOS compresses the toolbar.
          HStack(spacing: 16) {
            folderMenu
              .menuStyle(.borderlessButton)
              .tint(.primary)
              // Reserve space for the photo count on the export button.
              .frame(maxWidth: compactToolbar && s.done ? 74 : 112)
            ToolbarSegments(options: [false, true], selection: s.grid, select: s.toggleGrid) {
              grid in
              Label(
                grid ? "grid" : "single photo", systemImage: grid ? "square.grid.2x2" : "rectangle"
              )
              .labelStyle(.iconOnly)
            }
            .accessibilityLabel("view")
            .help("switch view · space")
          }
          .padding(.leading, 10)
          .padding(.trailing, 6)
          .fixedSize()
          .disabled(s.busy != nil)
        }
        ToolbarItem(placement: .principal) {
          ToolbarSegments(
            options: Decision.allCases, selection: r.filter,
            select: { s.show($0, person: r.person) }
          ) { value in
            Group {
              if value == .all {
                Text("all").fontWeight(.medium)
              } else {
                voteSymbol(value)
              }
            }
            .help("show \(value.rawValue)")
          }
          .padding(.horizontal, 3)
          .accessibilityLabel("filter")
          .disabled(s.busy != nil)
        }
        ToolbarItem(placement: .primaryAction) {
          // Keep the gaps inside the item so compact toolbars can't collapse them.
          HStack(spacing: 12) {
            Button {
              s.peopleOpen.toggle()
            } label: {
              Image(systemName: r.person == nil ? "person.2" : "person.2.fill")
                .frame(width: 30, height: 28).contentShape(Rectangle())
            }
            .accessibilityLabel("people")
            .help("filter by person")
            .popover(isPresented: $s.peopleOpen, arrowEdge: .bottom) { people }
            Button {
              s.undo()
            } label: {
              Image(systemName: "arrow.uturn.backward")
                .frame(width: 30, height: 28).contentShape(Rectangle())
            }
            .accessibilityLabel("undo")
            .disabled(!r.canUndo).help("undo · ⌘z")
          }
          .buttonStyle(.plain)
          .padding(.horizontal, 12)
          .fixedSize()
          .disabled(s.busy != nil)
        }
        ToolbarItemGroup(placement: .primaryAction) {
          Button("select") { s.beginSelection() }
            .disabled(s.busy != nil || r.visible.isEmpty)
            .help("select photos to \(s.exportAction) · ⌘-click a thumbnail")
          Button(s.done ? "back" : "done") { s.toggleDone() }.disabled(s.busy != nil)
          if s.done && r.yes > 0 && s.recovery == nil { exportButton(r.yes) }
        }
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if s.scanning, let device = s.camera.active {
        CameraProgress(device: device, count: s.usingCamera ? r.shots.count : 0) {
          s.leaveCamera()
        }
      }
    }
    .onChange(of: s.modal || s.selecting) { _, busy in if !busy { s.connectIfAvailable() } }
    .overlay { if dropping { RoundedRectangle(cornerRadius: 12).stroke(accent, lineWidth: 3) } }
    .dropDestination(for: URL.self) { urls, _ in
      guard let url = urls.first, !s.modal else { return false }
      if !url.hasDirectoryPath && ["dd", "img"].contains(url.pathExtension.lowercased()) {
        guard !s.scanning else { return false }
        s.beginRecovery(url)
        return true
      }
      s.open(url.hasDirectoryPath ? url : url.deletingLastPathComponent())
      return true
    } isTargeted: {
      dropping = $0
    }
    .alert(
      "essa", isPresented: Binding(get: { s.error != nil }, set: { if !$0 { s.error = nil } })
    ) {
      Button("ok") { s.error = nil }
    } message: {
      Text(s.error ?? "")
    }
    .sheet(isPresented: Binding(get: { s.editing != nil }, set: { if !$0 { s.editing = nil } })) {
      nameSheet
    }
    .sheet(isPresented: $s.cameraPicker) {
      CameraPicker(camera: s.camera, connect: s.connect) { s.cameraPicker = false }
    }
    .sheet(item: $s.recoveryRequest) { request in
      RecoveryPicker(session: s, initialBackup: request.backup)
    }
    .sheet(item: $s.exportRequest, onDismiss: s.exportSheetClosed) { request in
      exportSheet(request)
    }
    .tint(accent)
  }

  private static let appIcon =
    Bundle.main.url(forResource: "essa", withExtension: "icns")
    .flatMap { NSImage(contentsOf: $0) } ?? NSApplication.shared.applicationIconImage!

  private var welcome: some View {
    VStack(spacing: 16) {
      VStack(spacing: 6) {
        Image(nsImage: Self.appIcon)
          .resizable().frame(width: 104, height: 104)
        Text("essa").font(.custom("Georgia-Italic", size: 50)).tracking(-3)
          .foregroundStyle(
            scheme == .dark
              ? Color(red: 1, green: 0.875, blue: 0.733)
              : Color(red: 0.21, green: 0.11, blue: 0.09))
      }
      Text("drop a photo folder or card backup here").foregroundStyle(.secondary)
      HStack(spacing: 10) {
        Button("open folder…", systemImage: "folder") { s.choose() }
          .help("open folder · ⌘o")
        Button("browse camera", systemImage: "camera") { s.browseCamera() }
          .buttonStyle(.borderedProminent).help("browse camera · ⌘k")
      }.controlSize(.large)
      Button("recover deleted photos…", systemImage: "sdcard") { s.beginRecovery() }
        .buttonStyle(.borderless).help("recover from an sd card or backup · ⇧⌘r")
      if !r.catalog.folders.isEmpty { folderMenu }
    }
  }

  private var folderMenu: some View {
    Menu {
      Button("open folder…") { s.choose() }
      if s.usingCamera {
        if let camera = s.camera.active,
          camera.transportType == ICDeviceTransport.transportTypeUSB.rawValue,
          camera.uuidString != nil
        {
          Toggle(
            "open on connection",
            isOn: Binding(
              get: { s.camera.opensAutomatically(camera) },
              set: { s.camera.setAutomatic($0, for: camera) }
            ))
        }
        Button("close camera") { s.leaveCamera() }
      } else {
        Button("browse camera…") { s.browseCamera() }
      }
      Button("recover deleted photos…") { s.beginRecovery() }.disabled(s.scanning)
      if let recovery = s.recovery {
        Button("show card backup") {
          NSWorkspace.shared.activateFileViewerSelecting([recovery.backup])
        }
        Button("close recovery") { s.closeRecovery() }
      }
      if let folder = s.folder {
        Button("refresh folder") { s.open(folder) }
        Button("show in finder") { NSWorkspace.shared.open(folder) }
      }
      if !r.catalog.folders.isEmpty {
        Divider()
        ForEach(r.catalog.folders, id: \.self) { url in
          Button(url.path.lowercased()) { s.open(url) }
        }
      }
    } label: {
      Label(
        s.recovery != nil
          ? "recovery"
          : s.usingCamera
            ? s.camera.name : s.folder?.lastPathComponent.lowercased() ?? "recent folders",
        systemImage: s.recovery != nil ? "sdcard" : s.usingCamera ? "camera" : "folder"
      )
      .lineLimit(1)
    }
    .labelStyle(.titleAndIcon).lineLimit(1).truncationMode(.middle)
    .frame(maxWidth: 145)
    .disabled(s.busy != nil)
    .help(
      s.recovery?.backup.path
        ?? (s.usingCamera
          ? "camera previews · originals stay on the card"
          : s.folder?.path.lowercased() ?? "recent folders"))
  }

  private func voteSymbol(_ vote: Decision) -> some View {
    Image(systemName: vote == .yes ? "checkmark" : "xmark")
      .fontWeight(.semibold)
      .foregroundStyle(
        vote == .yes ? (scheme == .dark ? orange : accent) : (scheme == .dark ? cream : espresso)
      )
      .accessibilityLabel(vote.rawValue)
  }

  private func exportButton(_ count: Int) -> some View {
    let enabled = count > 0 && !s.scanning && s.busy == nil
    return Button {
      s.requestExport()
    } label: {
      Text(count == 0 ? "\(s.exportAction)…" : "\(s.exportAction) \(count)…")
        .fontWeight(.medium).foregroundStyle(espresso)
        .padding(.horizontal, 12).frame(height: 30)
        .background(orange, in: Capsule())
    }
    .buttonStyle(.plain).fixedSize()
    .disabled(!enabled).opacity(enabled ? 1 : 0.5)
    .help(s.scanning ? "waiting for all jpeg and raf pairs" : "save photos · ⌘e")
  }

  private func savePhoto(_ index: Int) -> some View {
    Button("\(s.exportAction) this photo…") { s.requestPhotoExport(index) }
      .disabled(s.scanning || s.busy != nil)
  }

  private func selectionBar(_ selection: PhotoSelection) -> some View {
    HStack(spacing: 12) {
      Button("select all") { s.selectAllPhotos() }
        .disabled(selection.indices.count == r.visible.count).help("select all visible photos · ⌘a")
      Button("clear") { s.clearSelection() }.disabled(selection.indices.isEmpty)
      Spacer()
      Text("click to select · shift-click for a range")
        .foregroundStyle(.secondary)
    }
    .disabled(s.busy != nil)
    .buttonStyle(.borderless)
    .font(.callout)
    .padding(.horizontal, 16)
    .frame(height: 36).background(.bar)
  }

  private var statusBar: some View {
    HStack(spacing: 12) {
      Group {
        if let person = r.person, let name = r.catalog.names[person] {
          Button {
            s.show(r.filter, person: nil)
          } label: {
            Label(name, systemImage: "xmark.circle.fill").lineLimit(1)
          }.buttonStyle(.borderless).help("clear person filter")
        } else if !s.grid, let photo = r.selection {
          Text("\(photo.name.lowercased())  ·  \(photo.format)").lineLimit(1).truncationMode(
            .middle)
        }
      }.frame(maxWidth: 210, alignment: .leading)
      Spacer(minLength: 0)
      if !s.grid && r.selection != nil, let free = s.free {
        Button("add person", systemImage: "person.badge.plus") { s.edit(free) }
          .buttonStyle(.borderless).help("press 1–9 to tag a person")
      }
    }
    .padding(.horizontal, 16)
    .frame(height: 32)
    .overlay {
      HStack(spacing: 10) {
        if s.grid || r.selection == nil {
          Text("\(r.visible.count) \(r.visible.count == 1 ? "photo" : "photos")")
        } else {
          Text("\(r.position) of \(r.visible.count)")
        }
        Text("·")
        HStack(spacing: 4) {
          voteSymbol(.yes)
          Text("\(r.yes)")
        }.accessibilityElement(children: .combine)
        HStack(spacing: 4) {
          voteSymbol(.no)
          Text("\(r.no)")
        }.accessibilityElement(children: .combine)
      }
      .monospacedDigit()
    }
    .font(.caption).foregroundStyle(.secondary).background(.bar)
  }

  private func thumbnails(grid: Bool) -> some View {
    ScrollViewReader { reader in
      ScrollView {
        LazyVGrid(
          columns: [GridItem(.adaptive(minimum: grid ? 200 : 96), spacing: 12)], spacing: 12
        ) {
          ForEach(r.visible, id: \.self) { index in
            let shot = r.shots[index]
            let mark = r.mark(index)
            let selected = s.selection?.indices.contains(index) == true
            Button {
              s.clickThumbnail(index, modifiers: [])
            } label: {
              Color.black.opacity(0.25).aspectRatio(1.5, contentMode: .fit)
                .overlay {
                  Photo(
                    shot: shot, generation: s.generation, pixels: grid ? 650 : 300,
                    camera: s.usingCamera ? s.camera : nil, recovery: s.recovery,
                    scanning: s.scanning)
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .topTrailing) {
                  if let vote = mark.vote, !s.done {
                    VoteIcon(vote: vote, size: 18)
                      .shadow(color: .black.opacity(0.28), radius: 2, y: 1).padding(5)
                  }
                }
                .overlay(alignment: .bottomLeading) {
                  if !mark.people.isEmpty {
                    Text(
                      mark.people.sorted().map {
                        grid ? (r.catalog.names[$0] ?? String($0)) : String($0)
                      }.joined(separator: " · ")
                    )
                    .font(.caption.weight(.medium)).lineLimit(1).foregroundStyle(.white)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.75), in: Capsule()).padding(5)
                  }
                }
                .overlay(alignment: .topLeading) {
                  if s.selecting {
                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                      .font(.system(size: 21, weight: .medium))
                      .symbolRenderingMode(.palette)
                      .foregroundStyle(.white, accent)
                      .background(.black.opacity(0.4), in: RoundedRectangle(cornerRadius: 5))
                      .shadow(color: .black.opacity(0.35), radius: 2, y: 1)
                      .padding(7)
                  }
                }
                .overlay {
                  if selected {
                    RoundedRectangle(cornerRadius: 8).stroke(accent, lineWidth: 3).padding(-3)
                  } else if s.selection?.focus == index {
                    RoundedRectangle(cornerRadius: 8)
                      .stroke(.primary, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3])).padding(
                        -3)
                  } else if !s.selecting && r.current == index && !s.done {
                    RoundedRectangle(cornerRadius: 8).stroke(accent, lineWidth: 2).padding(-3)
                  }
                }
            }
            .buttonStyle(.plain)
            .highPriorityGesture(
              TapGesture().modifiers(.command).onEnded {
                s.clickThumbnail(index, modifiers: .command)
              }
            )
            .highPriorityGesture(
              TapGesture().modifiers(.shift).onEnded {
                s.clickThumbnail(index, modifiers: .shift)
              }
            )
            .accessibilityLabel("\(shot.name) · \(shot.format)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .contextMenu {
              if !s.selecting {
                savePhoto(index)
              } else if selected {
                Button("\(s.exportAction) selected photos…") { s.requestExport() }
                  .disabled(s.scanning || s.busy != nil)
              }
              Button(selected ? "deselect photo" : "select photo") {
                s.clickThumbnail(index, modifiers: .command)
              }
            }
            .id(index).help("\(shot.name.lowercased()) · \(shot.format)")
          }
        }.padding(.horizontal, grid ? 16 : 11).padding(.vertical, 12)
      }
      .scrollIndicators(.automatic)
      .onChange(of: r.current, initial: true) { _, index in
        if !s.done { reader.scrollTo(index) }
      }
      .onChange(of: s.selection?.focus, initial: true) { _, index in
        if let index { reader.scrollTo(index) }
      }
      .onChange(of: r.filter) { _, _ in reader.scrollTo(r.current) }
      .onChange(of: s.generation) { _, _ in reader.scrollTo(r.current) }
    }
  }

  private var tagBar: some View {
    ViewThatFits(in: .horizontal) {
      tagButtons.fixedSize()
      ScrollView(.horizontal) { tagButtons }.frame(height: 34)
    }
  }
  private var tagButtons: some View {
    HStack(spacing: 8) {
      ForEach(s.keys, id: \.self) { n in
        let tagged = r.mark(r.current).people.contains(n)
        Toggle(
          isOn: Binding(
            get: { tagged },
            set: { _ in s.tag(n) })
        ) {
          Label(r.catalog.names[n] ?? "", systemImage: tagged ? "\(n).circle.fill" : "\(n).circle")
            .lineLimit(1).frame(maxWidth: 125)
        }.toggleStyle(.button).controlSize(.small)
      }
    }
  }

  private var actions: some View {
    HStack(spacing: 18) {
      Button("previous photo", systemImage: "chevron.up") { s.move(-1) }
        .labelStyle(.iconOnly).buttonStyle(.borderless).tint(.secondary).disabled(r.position <= 1)
        .help("previous photo · ↑")
      ForEach([Decision.no, .yes], id: \.self) { value in
        let yes = value == .yes
        let selected = r.mark(r.current).vote == value
        Button {
          s.vote(value)
        } label: {
          VoteIcon(vote: value, size: 40)
            .overlay {
              if selected {
                Circle().stroke(.primary.opacity(0.65), lineWidth: 1.5).padding(-3)
              }
            }
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(value.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(yes ? "yes · → or f" : "no · ← or d")
      }
      Button("next photo", systemImage: "chevron.down") { s.move(1) }
        .labelStyle(.iconOnly).buttonStyle(.borderless).tint(.secondary).disabled(
          r.position >= r.visible.count
        )
        .help("next photo · ↓")
    }
  }

  private var people: some View {
    VStack(alignment: .leading, spacing: 10) {
      Button {
        s.peopleOpen = false
        s.show(r.filter, person: nil)
      } label: {
        Label("everyone", systemImage: r.person == nil ? "checkmark" : "person.2")
      }
      Divider()
      ForEach(s.keys, id: \.self) { n in
        HStack {
          Button {
            s.peopleOpen = false
            s.show(r.filter, person: n)
          } label: {
            Label(
              r.catalog.names[n] ?? "", systemImage: r.person == n ? "checkmark" : "\(n).circle")
          }
          Spacer()
          Button("rename", systemImage: "pencil") { s.edit(n) }
            .labelStyle(.iconOnly).help("rename")
        }
      }
      if s.keys.isEmpty { Text("press 1–9 on a photo to add someone.").foregroundStyle(.secondary) }
    }.buttonStyle(.plain).frame(width: 215).padding(16)
  }

  private var nameSheet: some View {
    let n = s.editing ?? 0
    let fresh = r.catalog.names[n] == nil
    return VStack(alignment: .leading, spacing: 14) {
      Text("\(n)   \(fresh ? "add person to this photo" : "rename person")").font(.headline)
      TextField("name", text: $s.draft).textFieldStyle(.roundedBorder).onSubmit { s.submitName() }
      if s.namingError { Text("use a unique name with 1–32 characters.").foregroundStyle(.primary) }
      HStack {
        Button("cancel") { s.editing = nil }.keyboardShortcut(.cancelAction)
        Spacer()
        Button(fresh ? "add & tag" : "save") { s.submitName() }.keyboardShortcut(.defaultAction)
      }
    }.padding(22).frame(width: 330)
  }
  private func exportSheet(_ request: ExportRequest) -> some View {
    let shots = request.shots
    let files = format.files(shots)
    let nameProblem = s.exportFolder.problem
    return VStack(alignment: .leading, spacing: 14) {
      Group {
        switch request.scope {
        case .all: Text("recover all photos")
        case .keepers: Text("\(s.exportAction) keepers")
        case .selected: Text("\(s.exportAction) selected \(shots.count == 1 ? "photo" : "photos")")
        }
      }
      .font(.title3.weight(.medium))
      if request.scope == .selected {
        let names = shots.prefix(4).map(\.name).joined(separator: ", ")
        Text(shots.count > 4 ? "\(names) + \(shots.count - 4) more" : names)
          .foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
      }
      VStack(alignment: .leading, spacing: 6) {
        LabeledContent("folder name") {
          TextField("folder name", text: $s.exportFolderName)
            .labelsHidden().textFieldStyle(.roundedBorder)
        }
        if let nameProblem {
          Label(nameProblem, systemImage: "exclamationmark.triangle")
            .font(.callout).fixedSize(horizontal: false, vertical: true)
        }
      }
      Picker("format", selection: $format) {
        ForEach(Library.Format.allCases, id: \.self) { value in Text(value.rawValue).tag(value) }
      }.pickerStyle(.segmented).labelsHidden()
      if let library = s.recovery {
        Text(
          "\(shots.count) \(shots.count == 1 ? "photo" : "photos") · \(files.count) \(files.count == 1 ? "file" : "files") · \(fileSize(library.byteCount(files)))"
        )
        .foregroundStyle(.secondary)
      } else {
        Text(
          "\(shots.count) \(shots.count == 1 ? "photo" : "photos") · \(files.count) \(files.count == 1 ? "file" : "files") to copy"
        ).foregroundStyle(.secondary)
      }
      if files.isEmpty {
        Text("no files in this format. choose another format.").foregroundStyle(.secondary)
      } else if files.count < shots.count {
        let missing = shots.count - files.count
        Text("\(missing) \(missing == 1 ? "photo has" : "photos have") no file in this format.")
          .foregroundStyle(.secondary)
      }
      Text(
        s.recovery != nil
          ? "choose a location on your mac or a fixed drive. check the recovered photos before reusing the card."
          : s.usingCamera
            ? "only these originals will be copied. nothing is deleted from your camera."
            : "copies keep the original filenames and subfolders. your originals stay in place."
      )
      .fixedSize(horizontal: false, vertical: true)
      HStack {
        Button("cancel") { s.exportRequest = nil }.keyboardShortcut(.cancelAction)
        Spacer()
        Button("choose location…") { s.prepareExport(format) }.keyboardShortcut(.defaultAction)
          .disabled(files.isEmpty || nameProblem != nil)
      }
    }.padding(24).frame(width: 400)
  }
}
