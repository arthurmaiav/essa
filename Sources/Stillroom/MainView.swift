import ImageCaptureCore
import ReviewCore
import SwiftUI

let gold = Color(red: 0.96, green: 0.79, blue: 0.53)
let base = Color(red: 0.105, green: 0.105, blue: 0.115)
let soft = Color.white.opacity(0.64)
let yesColor = Color(red: 0.22, green: 0.75, blue: 0.45)
let noColor = Color(red: 0.96, green: 0.36, blue: 0.39)

struct SoftButton: ButtonStyle {
  var active = false
  var tinted = false
  var quiet = false
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.system(size: 13, weight: .medium))
      .foregroundStyle(active ? (tinted ? gold : .white) : (quiet ? soft : .white.opacity(0.88)))
      .padding(.horizontal, 12).frame(height: 32)
      .background(
        active
          ? (tinted ? gold.opacity(0.14) : Color.white.opacity(0.14))
          : Color.white.opacity(quiet ? 0.001 : 0.075), in: RoundedRectangle(cornerRadius: 9)
      )
      .opacity(configuration.isPressed ? 0.6 : 1)
      .contentShape(Rectangle())
  }
}

struct MainView: View {
  @ObservedObject var s: Session
  private var r: Review { s.review }
  @State private var dropping = false
  @State private var format = Library.Format.both
  var body: some View {
    ZStack {
      base.ignoresSafeArea()
      if s.openingCamera {
        Label(s.camera.name, systemImage: "camera").foregroundStyle(soft)
      } else if !s.hasSource {
        VStack(spacing: 18) {
          Image(systemName: "camera.aperture").font(.system(size: 54, weight: .light))
            .foregroundStyle(gold)
          Text("stillroom").font(.system(size: 28, weight: .semibold)).tracking(-1)
          Text("drop a photo folder here").foregroundStyle(soft)
          HStack(spacing: 10) {
            Button("open folder…") { s.choose() }.buttonStyle(SoftButton())
            Button {
              s.browseCamera()
            } label: {
              Label("browse camera", systemImage: "camera")
            }
            .buttonStyle(SoftButton(active: true, tinted: true))
          }
          if !r.catalog.folders.isEmpty { folderMenu }
          Text("jpeg  ·  raf  ·  raw + jpeg").font(.caption).foregroundStyle(soft)
        }
      } else {
        VStack(spacing: 0) {
          GeometryReader { size in
            topBar(compact: size.size.width < 980)
          }.frame(height: 62)
          if r.visible.isEmpty {
            Spacer()
            Text(s.done ? "no keepers yet" : "no matching photos").foregroundStyle(soft)
            Button("show all photos") { s.show(.all, person: nil) }.buttonStyle(SoftButton())
              .padding()
            Spacer()
          } else if s.grid {
            thumbnails(grid: true)
          } else if let shot = r.selection {
            HStack(spacing: 14) {
              thumbnails(grid: false).frame(width: 132)
              VStack(spacing: 11) {
                Photo(
                  shot: shot, generation: s.generation, pixels: s.zoom ? 4800 : 2400, fill: false,
                  next: r.position < r.visible.count ? r.shots[r.visible[r.position]] : nil,
                  camera: s.usingCamera ? s.camera : nil, scanning: s.scanning
                )
                .scaleEffect(s.zoom ? 2 : 1).clipped()
                .contentShape(Rectangle())
                .onTapGesture(count: 2) {
                  s.review.stayHere()
                  s.zoom.toggle()
                }
                .help("\(shot.name.lowercased()) · \(shot.format) · double-click to zoom")
                tagBar
                actions
              }
              .padding(.trailing, 16).padding(.bottom, 16)
            }
          }
        }
      }
      if let busy = s.busy {
        ZStack {
          Color.black.opacity(0.65).ignoresSafeArea()
          VStack(spacing: 12) {
            ProgressView()
            Text(busy)
          }
        }.allowsHitTesting(true)
      }
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if s.scanning, let device = s.camera.active {
        CameraProgress(device: device, count: s.usingCamera ? r.shots.count : 0) {
          s.leaveCamera()
        }
      }
    }
    .onChange(of: s.modal) { _, modal in if !modal { s.connectIfAvailable() } }
    .overlay { if dropping { RoundedRectangle(cornerRadius: 12).stroke(gold, lineWidth: 3) } }
    .dropDestination(for: URL.self) { urls, _ in
      guard let url = urls.first, !s.modal else { return false }
      s.open(url.hasDirectoryPath ? url : url.deletingLastPathComponent())
      return true
    } isTargeted: {
      dropping = $0
    }
    .alert(
      "stillroom", isPresented: Binding(get: { s.error != nil }, set: { if !$0 { s.error = nil } })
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
    .sheet(isPresented: $s.exporting, onDismiss: s.exportSheetClosed) { exportSheet }
    .tint(gold)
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
        s.usingCamera
          ? s.camera.name : s.folder?.lastPathComponent.lowercased() ?? "recent folders",
        systemImage: s.usingCamera ? "camera" : "folder"
      )
      .lineLimit(1)
    }
    .menuStyle(.borderlessButton).fixedSize(horizontal: false, vertical: true)
    .frame(maxWidth: 126)
    .help(
      s.usingCamera
        ? "camera previews · originals stay on the card"
        : s.folder?.path.lowercased() ?? "recent folders")
  }

  private func topBar(compact: Bool) -> some View {
    HStack(spacing: compact ? 7 : 13) {
      if compact {
        folderMenu.labelStyle(.iconOnly).frame(width: 48)
      } else {
        folderMenu
      }
      HStack(spacing: 1) {
        ForEach([false, true], id: \.self) { grid in
          Button {
            s.toggleGrid(grid)
          } label: {
            Image(systemName: grid ? "square.grid.2x2.fill" : "rectangle")
          }
          .buttonStyle(SoftButton(active: s.grid == grid, quiet: true))
          .help(grid ? "grid · space" : "single photo · space")
        }
      }.fixedSize().padding(3).background(
        .white.opacity(0.055), in: RoundedRectangle(cornerRadius: 11))
      HStack(spacing: 1) {
        ForEach(Decision.allCases, id: \.self) { value in
          Button(value.rawValue) { s.show(value, person: r.person) }
            .buttonStyle(SoftButton(active: r.filter == value, quiet: true))
        }
      }.fixedSize().padding(3).background(
        .white.opacity(0.055), in: RoundedRectangle(cornerRadius: 11))
      Button {
        s.peopleOpen.toggle()
      } label: {
        Label(r.person.flatMap { r.catalog.names[$0] } ?? "people", systemImage: "person.2")
          .lineLimit(1).frame(maxWidth: compact ? 76 : 94)
      }
      .buttonStyle(SoftButton(active: r.person != nil, tinted: true))
      .popover(isPresented: $s.peopleOpen, arrowEdge: .bottom) { people }
      Spacer(minLength: 0)
      ViewThatFits(in: .horizontal) {
        Text(
          "\(s.grid ? "\(r.visible.count) \(r.visible.count == 1 ? "photo" : "photos")" : "\(r.position) of \(r.visible.count)")   ·   \(r.yes) yes   ·   \(r.no) no"
        ).fixedSize()
        Text("\(r.yes) yes · \(r.no) no").fixedSize()
        Text("\(r.yes) yes")
      }.foregroundStyle(soft).monospacedDigit().lineLimit(1)
      Spacer(minLength: 0)
      Button {
        s.undo()
      } label: {
        Image(systemName: "arrow.uturn.backward")
      }
      .buttonStyle(SoftButton(quiet: true)).disabled(!r.canUndo).help("undo · ⌘z")
      Button(s.done ? "back" : "done") { s.toggleDone() }.buttonStyle(SoftButton())
      if s.done && r.yes > 0 {
        Button("\(s.usingCamera ? "import" : "export") \(r.yes)…") { s.requestExport() }
          .buttonStyle(
            SoftButton(active: true, tinted: true)
          )
          .disabled(s.scanning)
          .opacity(s.scanning ? 0.45 : 1)
          .help(s.scanning ? "waiting for all jpeg and raf pairs" : "copy keepers")
      }
    }.lineLimit(1).padding(.horizontal, compact ? 10 : 18).frame(height: 62)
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
            Button {
              s.select(index)
            } label: {
              Color.black.opacity(0.25).aspectRatio(1.5, contentMode: .fit)
                .overlay {
                  Photo(
                    shot: shot, generation: s.generation, pixels: grid ? 650 : 300,
                    camera: s.usingCamera ? s.camera : nil, scanning: s.scanning)
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(alignment: .topTrailing) {
                  if let vote = mark.vote, !s.done {
                    Image(systemName: vote == .yes ? "checkmark" : "xmark")
                      .font(.system(size: 10, weight: .bold))
                      .frame(width: 18, height: 18).background(
                        vote == .yes ? yesColor : noColor, in: Circle()
                      )
                      .shadow(radius: 2).padding(5)
                  }
                }
                .overlay(alignment: .bottomLeading) {
                  if !mark.people.isEmpty {
                    Text(
                      mark.people.sorted().map {
                        grid ? (r.catalog.names[$0] ?? String($0)) : String($0)
                      }.joined(separator: " · ")
                    )
                    .font(.caption.weight(.medium)).lineLimit(1).foregroundStyle(gold)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(.black.opacity(0.75), in: Capsule()).padding(5)
                  }
                }
                .overlay {
                  if r.current == index && !s.done {
                    RoundedRectangle(cornerRadius: 8).stroke(gold, lineWidth: 2).padding(-3)
                  }
                }
            }.buttonStyle(.plain).id(index).help("\(shot.name.lowercased()) · \(shot.format)")
          }
        }.padding(.horizontal, grid ? 17 : 9).padding(.vertical, 5)
      }
      .scrollIndicators(.hidden)
      .onChange(of: r.current, initial: true) { _, index in
        if !s.done { reader.scrollTo(index) }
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
    HStack(spacing: 6) {
      ForEach(s.keys, id: \.self) { n in
        let tagged = r.mark(r.current).people.contains(n)
        Button {
          s.tag(n)
        } label: {
          HStack(spacing: 6) {
            Text("\(n)").font(.caption.weight(.medium)).foregroundStyle(tagged ? base : .white)
              .frame(width: 20, height: 20).background(
                tagged ? gold : .white.opacity(0.1), in: Circle())
            Text(r.catalog.names[n] ?? "").lineLimit(1).frame(maxWidth: 100)
          }
          .foregroundStyle(tagged ? gold : soft)
          .padding(.leading, 5).padding(.trailing, 12).frame(height: 30)
          .background(tagged ? gold.opacity(0.15) : .white.opacity(0.065), in: Capsule())
        }.buttonStyle(.plain)
      }
      if let free = s.free {
        Button("+ add person") { s.edit(free) }.buttonStyle(SoftButton(quiet: true)).help(
          "press 1–9 to tag a person")
      }
    }
  }
  private var actions: some View {
    HStack(spacing: 12) {
      Button {
        s.move(-1)
      } label: {
        Image(systemName: "arrow.left")
      }.buttonStyle(SoftButton(quiet: true)).disabled(r.position <= 1)
      ForEach([Decision.no, .yes], id: \.self) { value in
        let color = value == .yes ? yesColor : noColor
        Button {
          s.vote(value)
        } label: {
          HStack(spacing: 10) {
            Text(value == .yes ? "f" : "d").font(.system(size: 13, weight: .semibold))
              .foregroundStyle(color)
              .frame(width: 24, height: 24).background(
                color.opacity(0.16), in: RoundedRectangle(cornerRadius: 6))
            Text(value.rawValue).font(.system(size: 15, weight: .medium))
          }.frame(width: 104, height: 42).background(
            r.mark(r.current).vote == value ? color.opacity(0.24) : .white.opacity(0.08),
            in: RoundedRectangle(cornerRadius: 10))
        }.buttonStyle(.plain)
      }
      Button {
        s.move(1)
      } label: {
        Image(systemName: "arrow.right")
      }.buttonStyle(SoftButton(quiet: true)).disabled(r.position >= r.visible.count)
    }
  }
  private var people: some View {
    VStack(alignment: .leading, spacing: 6) {
      Button("everyone") {
        s.peopleOpen = false
        s.show(r.filter, person: nil)
      }.buttonStyle(SoftButton(active: r.person == nil, quiet: true))
      ForEach(s.keys, id: \.self) { n in
        HStack {
          Button("\(n)   \(r.catalog.names[n] ?? "")") {
            s.peopleOpen = false
            s.show(r.filter, person: n)
          }
          .buttonStyle(SoftButton(active: r.person == n, tinted: true, quiet: true))
          Spacer()
          Button {
            s.edit(n)
          } label: {
            Image(systemName: "pencil")
          }.buttonStyle(.plain).help("rename")
        }
      }
      if s.keys.isEmpty { Text("press 1–9 on a photo to add someone.").foregroundStyle(soft) }
    }.frame(width: 235).padding(14)
  }
  private var nameSheet: some View {
    let n = s.editing ?? 0
    let fresh = r.catalog.names[n] == nil
    return VStack(alignment: .leading, spacing: 14) {
      Text("\(n)   \(fresh ? "add person to this photo" : "rename person")").font(.headline)
      TextField("name", text: $s.draft).textFieldStyle(.roundedBorder).onSubmit { s.submitName() }
      if s.namingError { Text("use a unique name with 1–32 characters.").foregroundStyle(gold) }
      HStack {
        Button("cancel") { s.editing = nil }.keyboardShortcut(.cancelAction)
        Spacer()
        Button(fresh ? "add & tag" : "save") { s.submitName() }.keyboardShortcut(.defaultAction)
      }
    }.padding(22).frame(width: 330)
  }
  private var exportSheet: some View {
    let picks = s.picks
    let files = format.files(picks)
    return VStack(alignment: .leading, spacing: 14) {
      Text(s.usingCamera ? "import keepers" : "export keepers").font(.title3.weight(.medium))
      Picker("format", selection: $format) {
        ForEach(Library.Format.allCases, id: \.self) { value in Text(value.rawValue).tag(value) }
      }.pickerStyle(.segmented).labelsHidden()
      Text(
        "\(picks.count) \(picks.count == 1 ? "pick" : "picks") · \(files.count) \(files.count == 1 ? "file" : "files") to copy"
      ).foregroundStyle(soft)
      if files.count < picks.count {
        Text("some picks have no matching file in this format.").foregroundStyle(gold)
      }
      Text(
        s.usingCamera
          ? "only these originals will be copied. nothing is deleted from your camera."
          : "copies keep the original filenames and subfolders. your originals stay in place."
      )
      .fixedSize(horizontal: false, vertical: true)
      HStack {
        Button("cancel") { s.exporting = false }.keyboardShortcut(.cancelAction)
        Spacer()
        Button("choose folder…") { s.prepareExport(files) }.keyboardShortcut(.defaultAction)
          .disabled(files.isEmpty)
      }
    }.padding(24).frame(width: 400)
  }
}
