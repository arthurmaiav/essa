import CardAccess
import Combine
import DiskArbitration
import Foundation
import IOKit
import os

enum ReaderError: LocalizedError {
  case unavailable, changed, unmount, permission, eject

  var errorDescription: String? {
    switch self {
    case .unavailable:
      return "macos couldn’t connect to the card reader. you can still open a backup."
    case .changed: return "the card changed or was disconnected. check the reader and try again."
    case .unmount: return "macos couldn’t unmount the card. close any apps using it and try again."
    case .permission:
      return "macos didn’t allow read access. approve the authopen request to back up this card."
    case .eject: return "the backup is safe. eject the card in disk utility before removing it."
    }
  }
}

struct SDCard: Identifiable, Equatable, Sendable {
  let id: UInt64
  let disk: String
  let name: String
  let size: Int
  let locked: Bool
  let reader: Bool

  // A built-in SDXC slot reports "internal" on Apple silicon. Require
  // removable media and an explicit transport, never a disk number alone.
  static func eligible(name: String, bus: String, removable: Bool, whole: Bool, local: Bool) -> Bool
  {
    let digits = name.dropFirst(4)
    return whole && removable && name.hasPrefix("disk") && !digits.isEmpty
      && digits.allSatisfy { $0.isASCII && $0.isNumber }
      && (bus == "Secure Digital" || (bus == "USB" && !local))
  }

  static func identify(_ device: DADisk) -> SDCard? {
    guard let data = DADiskCopyDescription(device) as? [String: Any],
      let name = data[kDADiskDescriptionMediaBSDNameKey as String] as? String,
      let bus = data[kDADiskDescriptionDeviceProtocolKey as String] as? String,
      let size = data[kDADiskDescriptionMediaSizeKey as String] as? Int,
      size > 0, size.isMultiple(of: 512),
      eligible(
        name: name, bus: bus,
        removable: data[kDADiskDescriptionMediaRemovableKey as String] as? Bool == true,
        whole: data[kDADiskDescriptionMediaWholeKey as String] as? Bool == true,
        local: data[kDADiskDescriptionDeviceInternalKey as String] as? Bool != false)
    else { return nil }
    let media = DADiskCopyIOMedia(device)
    guard media != 0 else { return nil }
    defer { IOObjectRelease(media) }
    var id: UInt64 = 0
    guard IORegistryEntryGetRegistryEntryID(media, &id) == KERN_SUCCESS else { return nil }
    let model = data[kDADiskDescriptionDeviceModelKey as String] as? String ?? ""
    let label = data[kDADiskDescriptionMediaNameKey as String] as? String ?? ""
    let description = (model + " " + label).lowercased()
    let reader =
      bus == "Secure Digital"
      || ["sd card", "sdxc", "sdhc", "card reader", "cardreader", "multi-reader", "usb sd"]
        .contains(where: description.contains)
    return SDCard(
      id: id, disk: name, name: model.isEmpty ? label : model, size: size,
      locked: data[kDADiskDescriptionMediaWritableKey as String] as? Bool == false, reader: reader)
  }

  // Check the registry ID on both sides of any OS prompt. BSD names can
  // immediately be reused when a user switches cards in the same reader.
  func current(in session: DASession) throws -> DADisk {
    guard let device = DADiskCreateFromBSDName(nil, session, disk),
      Self.identify(device) == self
    else { throw ReaderError.changed }
    return device
  }

  func requireUnmounted() throws {
    guard let session = DASessionCreate(nil) else { throw ReaderError.unavailable }
    _ = try current(in: session)
    var mounts: UnsafeMutablePointer<statfs>?
    let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
    guard count > 0, let mounts else { throw ReaderError.unmount }
    defer { free(mounts) }
    for i in 0..<Int(count) {
      let device = withUnsafeBytes(of: mounts[i].f_mntfromname) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
      }
      let node = "/dev/" + disk
      if device == node || device.hasPrefix(node + "s") { throw ReaderError.unmount }
    }
  }

  func readOnlyHandle() throws -> FileHandle {
    try requireUnmounted()
    let path = "/dev/r" + disk
    let file: FileHandle
    let fd = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    if fd >= 0 {
      file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    } else {
      guard errno == EACCES || errno == EPERM else { throw ReaderError.changed }
      file = try Self.authorizedRead(path)
    }
    try Task.checkCancellation()
    try requireUnmounted()
    guard essa_card_matches(file.fileDescriptor, path, UInt64(size)) else {
      throw ReaderError.changed
    }
    return file
  }

  // authopen asks macOS to hand back a single read-only descriptor. No
  // password, privileged shell, write flag or elevated app process.
  private static func authorizedRead(_ path: String) throws -> FileHandle {
    var sockets = [Int32](repeating: -1, count: 2)
    guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else { throw ReaderError.permission }
    let receiver = FileHandle(fileDescriptor: sockets[0], closeOnDealloc: true)
    let sender = FileHandle(fileDescriptor: sockets[1], closeOnDealloc: true)
    let request = Process()
    request.executableURL = URL(fileURLWithPath: "/usr/libexec/authopen")
    request.arguments = ["-stdoutpipe", path]
    request.standardInput = FileHandle.nullDevice
    request.standardOutput = sender
    try request.run()
    try sender.close()
    let fd = essa_receive_descriptor(receiver.fileDescriptor)
    request.waitUntilExit()
    guard fd >= 0 else { throw ReaderError.permission }
    let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    guard request.terminationStatus == 0 else { throw ReaderError.permission }
    return file
  }
}

// Only active while a user has explicitly opened card recovery. Disk
// Arbitration may see a volume before its whole disk has appeared in the UI.
private let mediaChanges = PassthroughSubject<Void, Never>()
private let selectedReader = OSAllocatedUnfairLock<UInt64?>(initialState: nil)

@MainActor
final class CardReader: ObservableObject {
  @Published private(set) var cards: [SDCard] = []
  @Published private(set) var watching = false
  private var session: DASession?
  private var observer: AnyCancellable?
  private let events = DispatchQueue(label: "essa.card-reader")

  func start() {
    guard session == nil, let session = DASessionCreate(nil) else { return }
    self.session = session
    observer = mediaChanges.debounce(for: .milliseconds(120), scheduler: DispatchQueue.main)
      .sink { [weak self] in self?.refresh() }
    DARegisterDiskMountApprovalCallback(
      session, nil,
      { disk, _ in
        guard let whole = DADiskCopyWholeDisk(disk), let card = SDCard.identify(whole),
          card.reader || selectedReader.withLock({ $0 == card.id })
        else { return nil }
        let status = DAReturn(truncatingIfNeeded: kDAReturnNotPermitted)
        return .passRetained(DADissenterCreate(nil, status, nil))
      }, nil)
    let filter = [kDADiskDescriptionMediaWholeKey: true] as CFDictionary
    DARegisterDiskAppearedCallback(session, filter, { _, _ in mediaChanges.send() }, nil)
    DARegisterDiskDisappearedCallback(session, filter, { _, _ in mediaChanges.send() }, nil)
    DASessionSetDispatchQueue(session, events)
    watching = true
    refresh()
  }

  func stop() {
    if let session { DASessionSetDispatchQueue(session, nil) }
    session = nil
    selectedReader.withLock { $0 = nil }
    observer = nil
    watching = false
    cards = []
  }

  private func refresh() {
    guard let session else { return }
    let nodes = (try? FileManager.default.contentsOfDirectory(atPath: "/dev")) ?? []
    cards = nodes.filter { $0.hasPrefix("disk") && $0.dropFirst(4).allSatisfy(\.isNumber) }
      .sorted()
      .compactMap { name in
        guard let disk = DADiskCreateFromBSDName(nil, session, name) else { return nil }
        return SDCard.identify(disk)
      }
  }

  func unmount(_ card: SDCard) async throws {
    guard let session else { throw ReaderError.unavailable }
    let disk = try card.current(in: session)
    // Some USB adapters report only "mass storage". Keep this exact medium
    // unmounted once chosen, without blocking unrelated USB drives.
    selectedReader.withLock { $0 = card.id }
    do {
      try card.requireUnmounted()
      return
    } catch ReaderError.unmount {}
    let ok: Bool = await withCheckedContinuation { continuation in
      let ref = Unmanaged.passRetained(Reply(continuation))
      DADiskUnmount(
        disk, DADiskUnmountOptions(kDADiskUnmountOptionWhole),
        { _, error, context in
          let absent = DAReturn(truncatingIfNeeded: kDAReturnNotMounted)
          Reply.finish(context, error == nil || error.map(DADissenterGetStatus) == absent)
        }, ref.toOpaque())
    }
    guard ok else { throw ReaderError.unmount }
    try card.requireUnmounted()
  }

  func eject(_ card: SDCard) async throws {
    guard let session else { throw ReaderError.unavailable }
    try card.requireUnmounted()
    let disk = try card.current(in: session)
    let ok: Bool = await withCheckedContinuation { continuation in
      let ref = Unmanaged.passRetained(Reply(continuation))
      DADiskEject(
        disk, 0, { _, error, context in Reply.finish(context, error == nil) }, ref.toOpaque())
    }
    guard ok else { throw ReaderError.eject }
  }

  private final class Reply {
    let result: CheckedContinuation<Bool, Never>
    init(_ result: CheckedContinuation<Bool, Never>) { self.result = result }
    static func finish(_ context: UnsafeMutableRawPointer?, _ success: Bool) {
      guard let context else { return }
      Unmanaged<Reply>.fromOpaque(context).takeRetainedValue().result.resume(returning: success)
    }
  }
}
