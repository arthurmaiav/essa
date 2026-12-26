import ReviewCore
import SwiftUI

@MainActor
final class Delegate: NSObject, NSApplicationDelegate {
  let session = Session()
  private var monitor: Any?
  func applicationDidFinishLaunching(_ notification: Notification) {
    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
      self?.session.handle(event) == true ? nil : event
    }
    session.start()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    if session.busy != nil {
      NSSound.beep()
      return .terminateCancel
    }
    do {
      try session.flush()
      session.camera.stop()
      return .terminateNow
    } catch {
      let alert = NSAlert(error: error)
      alert.messageText = "couldn’t save your choices"
      alert.addButton(withTitle: "cancel")
      alert.addButton(withTitle: "quit without saving")
      return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
  }
}

struct StillroomApp: App {
  @NSApplicationDelegateAdaptor(Delegate.self) var delegate
  var body: some Scene {
    Window("stillroom", id: "review") {
      MainView(s: delegate.session)
        .preferredColorScheme(.dark)
        .frame(minWidth: 790, minHeight: 545)
    }
    .windowStyle(.hiddenTitleBar)
    .defaultSize(width: 1160, height: 790)
    .commands {
      CommandGroup(replacing: .newItem) {
        Button("open folder…") { delegate.session.choose() }.keyboardShortcut("o")
        Button("browse camera…") { delegate.session.browseCamera() }.keyboardShortcut("k")
        Button("export or import yes…") { delegate.session.requestExport() }.keyboardShortcut("e")
      }
      CommandGroup(replacing: .undoRedo) {
        Button("undo") {
          if let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
            editor.undoManager?.undo()
          } else if !delegate.session.modal {
            delegate.session.undo()
          }
        }.keyboardShortcut("z")
      }
    }
  }
}
StillroomApp.main()
