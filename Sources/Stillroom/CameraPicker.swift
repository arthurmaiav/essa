import ImageCaptureCore
import SwiftUI

struct CameraPicker: View {
  @ObservedObject var camera: Camera
  let cancel: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label("browse camera", systemImage: "camera").font(.title3.weight(.medium))
      if let active = camera.active {
        TimelineView(.periodic(from: .now, by: 1)) { _ in
          let percent = min(active.contentCatalogPercentCompleted, 100)
          let count = active.mediaFiles?.count ?? 0
          HStack {
            Text("reading \(active.name?.lowercased() ?? "camera")…")
            Spacer()
            if percent > 0 {
              Text("\(percent)%").monospacedDigit()
            } else if count > 0 {
              Text("\(count) files").monospacedDigit()
            }
          }
          if percent > 0 {
            ProgressView(value: Double(percent), total: 100).progressViewStyle(.linear)
          } else {
            ProgressView().progressViewStyle(.linear)
          }
        }
        Text("large cards can take a few minutes. leave your camera switched on.").foregroundStyle(
          soft)
      } else {
        if let status = camera.status { Text(status.lowercased()).foregroundStyle(gold) }
        if camera.devices.isEmpty {
          HStack {
            ProgressView().controlSize(.small)
            Text("waiting for a camera…")
          }
          Text(
            "select usb card reader on your fuji. connect it to your mac, then turn it on. allow removable volumes access when macos asks. close image capture if it’s using the camera."
          ).foregroundStyle(soft)
        } else {
          ForEach(camera.devices, id: \.self) { device in
            Button {
              camera.open(device)
            } label: {
              Label(device.name?.lowercased() ?? "usb camera", systemImage: "camera")
            }.buttonStyle(SoftButton(active: true, tinted: true))
          }
        }
      }
      Text("browse previews first. import only your yes picks.").font(.callout).foregroundStyle(
        soft)
      HStack {
        Spacer()
        Button("cancel", action: cancel).keyboardShortcut(.cancelAction)
      }
    }.fixedSize(horizontal: false, vertical: true).padding(24).frame(width: 390)
  }
}
