import ImageCaptureCore
import SwiftUI

struct CameraPicker: View {
  @ObservedObject var camera: Camera
  let connect: (ICCameraDevice) -> Void
  let cancel: () -> Void
  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Label("browse camera", systemImage: "camera").font(.title3.weight(.medium))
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
            connect(device)
          } label: {
            Label(device.name?.lowercased() ?? "usb camera", systemImage: "camera")
          }.buttonStyle(SoftButton(active: true, tinted: true))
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

struct CameraProgress: View {
  let device: ICCameraDevice
  let count: Int
  let cancel: () -> Void

  var body: some View {
    TimelineView(.periodic(from: .now, by: 0.4)) { _ in
      let percent = min(device.contentCatalogPercentCompleted, 100)
      HStack(spacing: 12) {
        Text("scanning").foregroundStyle(soft)
        Group {
          if percent > 0 {
            ProgressView(value: Double(percent), total: 100)
          } else {
            ProgressView()
          }
        }
        .progressViewStyle(.linear).controlSize(.small)
        .accessibilityLabel("scanning camera")
        if percent > 0 { Text("\(percent)%").foregroundStyle(gold) }
        if count > 0 {
          Text("\(count) \(count == 1 ? "photo" : "photos")").foregroundStyle(soft)
        } else {
          Button("cancel", action: cancel).keyboardShortcut(.cancelAction)
        }
      }
      .font(.caption).monospacedDigit()
      .padding(.horizontal, 18).frame(height: 34)
      .background(base)
      .overlay(alignment: .top) { Divider() }
      .help("review while scanning. import is available when all jpeg and raf pairs are matched.")
    }
  }
}
