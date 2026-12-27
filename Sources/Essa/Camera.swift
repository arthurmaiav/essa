import Foundation
import ImageCaptureCore
import ImageIO
import ReviewCore

@MainActor
final class Camera: NSObject, ObservableObject, @preconcurrency ICDeviceBrowserDelegate,
  @preconcurrency ICCameraDeviceDelegate
{
  private let browser = ICDeviceBrowser()
  @Published private(set) var devices: [ICCameraDevice] = []
  @Published private(set) var active: ICCameraDevice?
  var detected: ((ICCameraDevice) -> Void)?
  var fuji: ICCameraDevice? {
    devices.first { $0.usbVendorID == 1227 || $0.name?.lowercased().contains("fujifilm") == true }
  }

  // Image Capture can report the old path until the next USB connection.
  // Keep an explicit per-camera choice for reconnects while the app is open.
  func opensAutomatically(_ camera: ICCameraDevice) -> Bool {
    guard camera.transportType == ICDeviceTransport.transportTypeUSB.rawValue else { return false }
    if let id = camera.uuidString,
      let choice = UserDefaults.standard.object(forKey: "autoOpen." + id) as? Bool
    {
      return choice
    }
    if let path = camera.autolaunchApplicationPath, !path.isEmpty {
      return (path as NSString).expandingTildeInPath == Bundle.main.bundlePath
    }
    return browser.preferredDevice === camera
  }

  func setAutomatic(_ enabled: Bool, for camera: ICCameraDevice) {
    guard camera === active, camera.transportType == ICDeviceTransport.transportTypeUSB.rawValue,
      let id = camera.uuidString, Bundle.main.bundleURL.pathExtension == "app"
    else { return }
    UserDefaults.standard.set(enabled, forKey: "autoOpen." + id)
    camera.autolaunchApplicationPath = enabled ? Bundle.main.bundlePath : ""
  }
  private var files: [URL: ICCameraFile] = [:]
  var onBatch: (([Shot], String, Bool) -> Void)?
  private var complete = false
  private var delivery: Task<Void, Never>?
  private var started = Date()
  var disconnected: ((String?) -> Void)?
  var name: String { active?.name?.lowercased() ?? "camera" }
  private var ready = false
  private let diagnostic =
    ProcessInfo.processInfo.environment["ESSA_CAMERA_DIAGNOSTICS"] == "1"
  private var reported = Set<Bool>()

  private func log(_ text: String) {
    if diagnostic {
      print(String(format: "%.2fs ", Date().timeIntervalSince(started)) + text)
      fflush(stdout)
    }
  }
  private var index: CameraIndex?
  private let cache = NSCache<NSString, CGImage>()
  private var waiting: [UUID: () -> Void] = [:]
  private var queue: [Request] = []
  private var currentRequest: UUID?
  private var progress: Progress?
  private var token = UUID()

  func start() {
    cache.totalCostLimit = 130 * 1024 * 1024
    browser.delegate = self
    browser.browsedDeviceTypeMask =
      ICDeviceTypeMask(
        rawValue: ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)
      ?? .camera
    browser.start()
    log("discovery started")
  }
  func stop() {
    close()
    browser.stop()
    devices.removeAll()
  }
  func close() {
    let old = active
    active = nil
    ready = false
    complete = false
    delivery?.cancel()
    delivery = nil
    reported.removeAll()
    files.removeAll()
    token = UUID()
    index = nil
    cache.removeAllObjects()
    progress?.cancel()
    progress = nil
    for request in queue { request.result.resume(returning: nil) }
    queue.removeAll()
    currentRequest = nil
    let cancellations = waiting.values
    waiting.removeAll()
    for cancel in cancellations { cancel() }
    if let old, old.hasOpenSession { old.requestCloseSession() }
    old?.delegate = nil
  }
  func open(_ camera: ICCameraDevice) {
    guard active == nil else { return }
    active = camera
    started = Date()
    log("opening camera")
    index = CameraIndex(device: camera.uuidString ?? camera.serialNumberString ?? name)
    camera.delegate = self
    // Large cards can take several minutes to enumerate. The user can
    // cancel at any point and an unplug is handled by didRemove.
    camera.requestOpenSession()
  }
  private func lost(_ device: ICDevice, _ message: String?) {
    guard active === device else { return }
    log("camera unavailable")
    close()
    disconnected?(message)
  }

  func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
    guard let camera = device as? ICCameraDevice, !devices.contains(camera) else { return }
    devices.append(camera)
    log("camera detected")
    detected?(camera)
  }
  func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
    didRemove(device)
  }
  func didRemove(_ device: ICDevice) {
    devices.removeAll { $0 === device }
    lost(device, nil)
  }
  func device(_ device: ICDevice, didOpenSessionWithError error: Error?) {
    if let error { lost(device, "couldn’t open camera. " + error.localizedDescription) }
  }
  func device(_ device: ICDevice, didCloseSessionWithError error: Error?) {
    lost(device, "camera session closed. reconnect to resume.")
  }
  func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {
    lost(device, "allow access to the camera and try again.")
  }
  func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
  func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {
    guard active === camera, !complete else { return }
    collect(items)
    scheduleBatch()
  }

  private func scheduleBatch() {
    guard !files.isEmpty, delivery == nil else { return }
    // The first batch appears immediately; coalesce the remaining callbacks.
    let session = token
    delivery = Task { [weak self] in
      if self?.ready == true { try? await Task.sleep(for: .milliseconds(350)) }
      guard let self, session == self.token, !Task.isCancelled, !self.complete else { return }
      self.delivery = nil
      self.publish()
    }
  }

  private func publish() {
    guard let batch = index?.takeChanges(), let source = index?.sourceKey else { return }
    guard complete || !batch.isEmpty else { return }
    if !ready { log("first batch: \(batch.count) shots") }
    ready = true
    onBatch?(batch, source, complete)
  }
  func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
  func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
  func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
  func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
  func cameraDevice(
    _ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem,
    error: Error?
  ) {}
  func cameraDevice(
    _ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?,
    for item: ICCameraItem, error: Error?
  ) {}
  func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {
    guard active === device, !complete else { return }
    delivery?.cancel()
    delivery = nil
    // Reconcile any files only surfaced in the final catalog.
    collect(device.mediaFiles ?? [])
    guard !files.isEmpty else {
      lost(device, "no jpeg or raf photos found on this camera.")
      return
    }
    complete = true
    log("scan complete: \(files.count) files")
    publish()
  }

  private func collect(_ items: [ICCameraItem]) {
    for case let file as ICCameraFile in items {
      for item in [file, file.pairedRawImage].compactMap({ $0 }) {
        guard let filename = item.originalFilename ?? item.name else { continue }
        var parent = item.parentFolder
        var path: [String] = []
        while let folder = parent, path.count < 24 {
          if let name = folder.name, !name.isEmpty, name != "/" { path.insert(name, at: 0) }
          parent = folder.parentFolder
        }
        guard
          let url = index?.add(
            folders: path, name: filename, bytes: item.fileSize,
            date: item.fileCreationDate ?? item.creationDate, handle: item.ptpObjectHandle)
        else { continue }
        files[url] = item
      }
    }
  }

  // Match one callback, disconnect or deadline to each in-flight operation.
  private func perform<T>(_ seconds: Int, _ start: (@escaping (Result<T, Error>) -> Void) -> Void)
    async throws -> T
  {
    guard ready else { throw CameraError.disconnected }
    let id = UUID()
    return try await withCheckedThrowingContinuation { continuation in
      waiting[id] = { continuation.resume(throwing: CameraError.disconnected) }
      let timer = Task { [weak self] in
        do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
        guard let self, self.waiting.removeValue(forKey: id) != nil else { return }
        continuation.resume(throwing: CameraError.timeout)
      }
      start { [weak self] result in
        Task { @MainActor in
          timer.cancel()
          guard self?.waiting.removeValue(forKey: id) != nil else { return }
          continuation.resume(with: result)
        }
      }
    }
  }

  private struct Request {
    let id: UUID
    let shot: Shot
    let large: Bool
    let result: CheckedContinuation<CGImage?, Never>
    var key: NSString { "\(large)-\(shot.id)" as NSString }
  }

  func cachedPreview(_ shot: Shot, large: Bool) -> CGImage? {
    cache.object(forKey: "\(large)-\(shot.id)" as NSString)
  }

  func preview(_ shot: Shot, large: Bool) async -> CGImage? {
    guard ready, !Task.isCancelled else { return nil }
    let id = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { result in
        let request = Request(id: id, shot: shot, large: large, result: result)
        if let hit = cache.object(forKey: request.key) {
          result.resume(returning: hit)
          return
        }
        if large { queue.insert(request, at: 0) } else { queue.append(request) }
        pump()
      }
    } onCancel: {
      Task { @MainActor [weak self] in
        guard let self, let i = self.queue.firstIndex(where: { $0.id == id }) else { return }
        self.queue.remove(at: i).result.resume(returning: nil)
      }
    }
  }

  private func pump() {
    guard ready, currentRequest == nil, !queue.isEmpty else { return }
    let request = queue.removeFirst()
    currentRequest = request.id
    Task {
      var frame = cache.object(forKey: request.key)
      if frame == nil, currentRequest == request.id { frame = await fetch(request) }
      guard currentRequest == request.id else {
        request.result.resume(returning: nil)
        return
      }
      if let frame, reported.insert(request.large).inserted {
        log("preview large=\(request.large) size=\(frame.width)x\(frame.height)")
      }
      if let frame {
        cache.setObject(frame, forKey: request.key, cost: frame.bytesPerRow * frame.height)
      }
      request.result.resume(returning: frame)
      currentRequest = nil
      pump()
    }
  }

  private func fetch(_ request: Request) async -> CGImage? {
    let size = request.large ? 2048 : 480
    let candidates = request.shot.files.compactMap { files[$0] }
    var best: CGImage?
    for file in candidates {
      guard currentRequest == request.id else { return nil }
      let data: Data? = try? await perform(10) { done in
        file.requestThumbnailData(options: [.imageSourceThumbnailMaxPixelSize: size]) {
          bytes, error in
          if let bytes {
            done(.success(bytes))
          } else {
            done(.failure(error ?? CameraError.missing))
          }
        }
      }
      if let data, let frame = await Self.decode(data, size: size) {
        if max(frame.width, frame.height) >= (request.large ? 1000 : 128) { return frame }
        if best == nil || frame.width > best!.width { best = frame }
      }
      // A small PTP thumbnail is common. Only read the embedded JPEG range
      // for the selected photo, never the whole RAF or the full-size JPEG.
      if request.large, (file.originalFilename ?? file.name ?? "").lowercased().hasSuffix(".raf"),
        currentRequest == request.id, file.fileSize > 92,
        let header = try? await read(file, range: 0..<92),
        let range = RAFPreview.range(header, size: file.fileSize),
        currentRequest == request.id, let jpeg = try? await read(file, range: range),
        let frame = await Self.decode(jpeg, size: size)
      {
        return frame
      }
    }
    return best
  }

  private func read(_ file: ICCameraFile, range: Range<Int64>) async throws -> Data {
    try await perform(15) { done in
      file.requestReadData(atOffset: range.lowerBound, length: range.upperBound - range.lowerBound)
      { data, error in
        if let data, data.count == range.count {
          done(.success(data))
        } else {
          done(.failure(error ?? CameraError.missing))
        }
      }
    }
  }

  private nonisolated static func decode(_ bytes: Data, size: Int) async -> CGImage? {
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
    return CGImageSourceCreateThumbnailAtIndex(
      source, 0,
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: size,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true,
      ] as CFDictionary)
  }

  func download(
    _ selected: [URL], to destination: URL, output: ExportFolder, advance: (Int) -> Void
  ) async throws -> (URL, [URL: URL]) {
    guard ready, complete, let index, !selected.isEmpty else { throw CameraError.disconnected }
    let session = token
    let folder = try Library.outputFolder(in: destination, output: output)
    var copies: [URL: URL] = [:]
    for (i, url) in selected.enumerated() {
      guard session == token, let file = files[url], let path = index.paths[url],
        let name = path.last
      else { throw CameraError.disconnected }
      let directory = path.dropLast().reduce(folder) {
        $0.appendingPathComponent($1, isDirectory: true)
      }
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let options: [ICDownloadOption: Any] = [
        .downloadsDirectoryURL: directory, .saveAsFilename: name,
        .deleteAfterSuccessfulDownload: false, .overwrite: false, .sidecarFiles: false,
      ]
      defer { progress = nil }
      let saved: String
      do {
        saved = try await perform(120) { done in
          progress = file.requestDownload(options: options) { result, error in
            if let error { done(.failure(error)) } else { done(.success(result ?? name)) }
          }
        }
      } catch {
        progress?.cancel()
        throw error
      }
      let target = directory.appendingPathComponent(name)
      guard session == token, saved == name || saved == target.path,
        let bytes = try target.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0,
        file.fileSize == 0 || file.fileSize == bytes
      else { throw CameraError.incomplete }
      copies[url] = target
      advance(i + 1)
    }
    return (folder, copies)
  }
}

enum CameraError: LocalizedError {
  case missing, disconnected, timeout, incomplete
  var errorDescription: String? {
    switch self {
    case .missing: return "preview unavailable."
    case .disconnected: return "camera disconnected."
    case .timeout: return "camera timed out."
    case .incomplete: return "couldn’t verify the copied file."
    }
  }
}
