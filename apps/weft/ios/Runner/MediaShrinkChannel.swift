#if canImport(FlutterMacOS)
  import AppKit
  import FlutterMacOS
#else
  import Flutter
  import PhotosUI
  import UIKit
#endif
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Photos and videos made smaller before they are sent, with the system's own
/// decoders and encoders: `com.bostrot.weft/media_shrink`.
///
/// One file for iOS and macOS, a member of both `Runner` targets, like
/// `SnapshotChannel.swift`. What to do is decided in Dart (`weft_attachments`);
/// this only does it, off the main thread, and never writes metadata: no
/// location, no camera, no titles.
enum WeftMediaShrinkChannel {
  static let channelName = "com.bostrot.weft/media_shrink"

  /// One photo and one video at a time. A phone decoding four 48-megapixel
  /// pictures at once is a phone out of memory.
  private static let photos = DispatchQueue(
    label: "com.bostrot.weft.shrink.photo", qos: .userInitiated)
  private static let videos = DispatchQueue(
    label: "com.bostrot.weft.shrink.video", qos: .userInitiated)

  /// Videos being made smaller, by id. Main thread only.
  private static var running: [String: VideoShrinker] = [:]

  static func register(with registrar: FlutterPluginRegistrar) {
    #if canImport(FlutterMacOS)
      let messenger = registrar.messenger
    #else
      let messenger = registrar.messenger()
    #endif
    let channel = FlutterMethodChannel(
      name: channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      let arguments = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "photo":
        guard let data = (arguments["bytes"] as? FlutterStandardTypedData)?.data else {
          return result(nil)
        }
        let edge = arguments["edge"] as? Int
        let quality = arguments["quality"] as? Int ?? 85
        let maxBytes = arguments["maxBytes"] as? Int
        photos.async {
          let shrunk = autoreleasepool {
            shrinkPhoto(data, edge: edge, quality: quality, maxBytes: maxBytes)
          }
          DispatchQueue.main.async {
            result(shrunk.map { FlutterStandardTypedData(bytes: $0) })
          }
        }
      case "videoInfo":
        guard let path = arguments["path"] as? String else { return result(nil) }
        DispatchQueue.global(qos: .userInitiated).async {
          let info = videoInfo(URL(fileURLWithPath: path))
          DispatchQueue.main.async { result(info) }
        }
      case "video":
        guard let id = arguments["id"] as? String,
          let shrinker = VideoShrinker(arguments)
        else {
          return result(FlutterError(code: "bad_args", message: nil, details: nil))
        }
        running[id] = shrinker
        shrinker.onProgress = { fraction in
          DispatchQueue.main.async {
            guard running[id] === shrinker else { return }
            channel.invokeMethod("progress", arguments: ["id": id, "fraction": fraction])
          }
        }
        videos.async {
          let failure = shrinker.run()
          DispatchQueue.main.async {
            if running[id] === shrinker { running[id] = nil }
            result(
              failure.map {
                FlutterError(
                  code: shrinker.isCancelled ? "cancelled" : "failed", message: $0, details: nil)
              })
          }
        }
      case "cancel":
        if let id = arguments["id"] as? String { running[id]?.cancel() }
        result(nil)
      case "excludeFromBackup":
        guard let path = arguments["path"] as? String else { return result(nil) }
        result(excludeFromBackup(path))
      #if !canImport(FlutterMacOS)
        case "pickMedia":
          guard let folder = arguments["folder"] as? String else { return result([String]()) }
          WeftMediaPicker.present(folder: URL(fileURLWithPath: folder), result: result)
      #endif
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  /// Keeps the folder at `path`, with all that is in it, out of the backup of
  /// the device. Returns an error, or nil.
  static func excludeFromBackup(_ path: String) -> FlutterError? {
    var folder = URL(fileURLWithPath: path, isDirectory: true)
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    do {
      try folder.setResourceValues(values)
      return nil
    } catch {
      return FlutterError(code: "failed", message: nil, details: nil)
    }
  }

  // MARK: Photos

  /// `data` as an upright sRGB JPEG, or nil when it will not decode or cannot
  /// be brought under `maxBytes`.
  static func shrinkPhoto(_ data: Data, edge: Int?, quality: Int, maxBytes: Int?) -> Data? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int,
      width > 0, height > 0
    else { return nil }

    var side = min(edge ?? Int.max, max(width, height))
    var compression = quality
    // The same rounds as the Dart encoder: quality first, size after.
    for _ in 0..<8 {
      guard let image = upright(source, side: side) else { return nil }
      while true {
        guard let encoded = jpeg(image, quality: compression) else { return nil }
        guard let maxBytes, encoded.count > maxBytes else { return encoded }
        if compression <= 60 { break }
        compression = max(60, compression - 10)
      }
      side = side * 3 / 4
    }
    return nil
  }

  /// The picture turned the right way up, scaled to `side`, in sRGB.
  ///
  /// Drawn into an ordinary 8-bit sRGB canvas rather than passed on in the
  /// phone's wide or HDR colours: a messenger that drops the colour profile
  /// would show those pale.
  private static func upright(_ source: CGImageSource, side: Int) -> CGImage? {
    var options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: side,
    ]
    if #available(iOS 17.0, macOS 14.0, *) {
      options[kCGImageSourceDecodeRequest] = kCGImageSourceDecodeToSDR
    }
    guard
      let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let canvas = CGContext(
        data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: 0, space: space,
        bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    else { return nil }
    let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    // JPEG has no transparency; white is what a page behind it would be.
    canvas.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
    canvas.fill(bounds)
    canvas.interpolationQuality = .high
    canvas.draw(image, in: bounds)
    return canvas.makeImage()
  }

  private static func jpeg(_ image: CGImage, quality: Int) -> Data? {
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(
      destination, image,
      [kCGImageDestinationLossyCompressionQuality: Double(quality) / 100] as CFDictionary)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
  }

  // MARK: Videos

  /// The size as shown, the length and whether there is sound.
  private static func videoInfo(_ url: URL) -> [String: Any]? {
    let asset = AVURLAsset(url: url)
    guard let track = asset.tracks(withMediaType: .video).first else { return nil }
    let size = track.naturalSize.applying(track.preferredTransform)
    let seconds = asset.duration.seconds
    guard seconds.isFinite, seconds > 0 else { return nil }
    return [
      "width": Int(abs(size.width).rounded()),
      "height": Int(abs(size.height).rounded()),
      "durationMs": Int(seconds * 1000),
      "hasAudio": !asset.tracks(withMediaType: .audio).isEmpty,
    ]
  }
}

/// One video re-encoded as H.264 and AAC in an MP4.
///
/// A reader and a writer rather than an export session, whose presets decide
/// the bitrate themselves: its 1080p is hardly smaller than what a phone
/// films.
private final class VideoShrinker {
  private let input: URL
  private let output: URL
  private let width: Int
  private let height: Int
  private let videoBitrate: Int
  private let audioBitrate: Int
  private let frameRate: Int

  var onProgress: ((Double) -> Void)?

  private let lock = NSLock()
  private var cancelled = false

  var isCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cancelled
  }

  init?(_ arguments: [String: Any]) {
    guard let path = arguments["path"] as? String, let out = arguments["out"] as? String,
      let width = arguments["width"] as? Int, let height = arguments["height"] as? Int,
      let videoBitrate = arguments["videoBitrate"] as? Int
    else { return nil }
    input = URL(fileURLWithPath: path)
    output = URL(fileURLWithPath: out)
    self.width = width
    self.height = height
    self.videoBitrate = videoBitrate
    audioBitrate = arguments["audioBitrate"] as? Int ?? 0
    frameRate = arguments["frameRate"] as? Int ?? 30
  }

  func cancel() {
    lock.lock()
    cancelled = true
    lock.unlock()
  }

  /// Runs to the end, blocking. Returns what went wrong, or nil.
  ///
  /// iOS takes the video hardware away from an app in the background, and the
  /// encoder fails the moment it does. That is not a video that cannot be
  /// made smaller: it starts again once the app is back.
  func run() -> String? {
    var restarts = 0
    while true {
      waitUntilActive()
      if isCancelled { return fail("cancelled") }
      let interruptions = Interruptions()
      guard let failure = attempt() else { return nil }
      if isCancelled || !interruptions.happened || restarts >= 5 {
        return fail(failure)
      }
      restarts += 1
    }
  }

  private func fail(_ message: String) -> String {
    try? FileManager.default.removeItem(at: output)
    return message
  }

  private func attempt() -> String? {
    try? FileManager.default.removeItem(at: output)
    let asset = AVURLAsset(url: input)
    guard let video = asset.tracks(withMediaType: .video).first else { return "no video track" }
    let duration = asset.duration.seconds

    do {
      let reader = try AVAssetReader(asset: asset)
      let writer = try AVAssetWriter(outputURL: output, fileType: .mp4)
      // The index first, so the other side can start playing at once.
      writer.shouldOptimizeForNetworkUse = true

      // The composition turns the picture upright, drops frames past the
      // rate, and brings HDR down to the ordinary range: played as if it
      // were, HDR looks washed out.
      let composition = AVMutableVideoComposition(propertiesOf: asset)
      composition.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
      composition.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
      composition.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
      let slowest = CMTime(value: 1, timescale: CMTimeScale(frameRate))
      if !composition.frameDuration.isValid || composition.frameDuration < slowest {
        composition.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
        composition.frameDuration = slowest
      }
      let frames = AVAssetReaderVideoCompositionOutput(
        videoTracks: [video],
        videoSettings: [
          kCVPixelBufferPixelFormatTypeKey as String:
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
      frames.videoComposition = composition
      frames.alwaysCopiesSampleData = false
      guard reader.canAdd(frames) else { return "cannot read the video" }
      reader.add(frames)

      let videoInput = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [
          AVVideoCodecKey: AVVideoCodecType.h264,
          AVVideoWidthKey: width,
          AVVideoHeightKey: height,
          AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
          AVVideoColorPropertiesKey: [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
          ],
          AVVideoCompressionPropertiesKey: [
            AVVideoAverageBitRateKey: videoBitrate,
            AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
            AVVideoMaxKeyFrameIntervalDurationKey: 2,
          ],
        ])
      videoInput.expectsMediaDataInRealTime = false
      guard writer.canAdd(videoInput) else { return "cannot write the video" }
      writer.add(videoInput)

      var sound: (AVAssetReaderOutput, AVAssetWriterInput)?
      // The first track only: a phone's second one is its surround sound.
      if audioBitrate > 0, let audio = asset.tracks(withMediaType: .audio).first {
        let samples = AVAssetReaderAudioMixOutput(
          audioTracks: [audio],
          audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 2,
          ])
        let audioInput = AVAssetWriterInput(
          mediaType: .audio,
          outputSettings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 44100,
            AVNumberOfChannelsKey: 2,
            AVEncoderBitRateKey: audioBitrate,
          ])
        audioInput.expectsMediaDataInRealTime = false
        if reader.canAdd(samples), writer.canAdd(audioInput) {
          reader.add(samples)
          writer.add(audioInput)
          sound = (samples, audioInput)
        }
      }

      guard reader.startReading() else { return Self.describe(reader.error) }
      guard writer.startWriting() else {
        reader.cancelReading()
        return Self.describe(writer.error)
      }
      writer.startSession(atSourceTime: .zero)

      let group = DispatchGroup()
      pump(frames, into: videoInput, group: group) { [weak self] time in
        guard duration > 0 else { return }
        self?.onProgress?(min(1, max(0, time.seconds / duration)))
      }
      if let (samples, audioInput) = sound {
        pump(samples, into: audioInput, group: group, onSample: nil)
      }
      // A writer or reader that fails stops asking for data, and the inputs
      // never finish: watched from here rather than waited for forever.
      while group.wait(timeout: .now() + 0.25) == .timedOut {
        if isCancelled || writer.status == .failed || reader.status == .failed { break }
      }

      if isCancelled || reader.status == .failed || writer.status == .failed {
        let error = writer.error ?? reader.error
        reader.cancelReading()
        if writer.status == .writing { writer.cancelWriting() }
        return Self.describe(error)
      }
      let finished = DispatchSemaphore(value: 0)
      writer.finishWriting { finished.signal() }
      finished.wait()
      return writer.status == .completed ? nil : Self.describe(writer.error)
    } catch {
      return Self.describe(error)
    }
  }

  /// Moves everything `from` one end to the other as the encoder asks for it.
  private func pump(
    _ from: AVAssetReaderOutput, into input: AVAssetWriterInput, group: DispatchGroup,
    onSample: ((CMTime) -> Void)?
  ) {
    group.enter()
    var done = false
    let queue = DispatchQueue(label: "com.bostrot.weft.shrink.\(input.mediaType.rawValue)")
    input.requestMediaDataWhenReady(on: queue) { [weak self] in
      while input.isReadyForMoreMediaData, !done {
        guard let self, !self.isCancelled, let sample = from.copyNextSampleBuffer(),
          input.append(sample)
        else {
          done = true
          input.markAsFinished()
          group.leave()
          return
        }
        onSample?(CMSampleBufferGetPresentationTimeStamp(sample))
      }
    }
  }

  /// The error's domain and code. Not its words, which may name the file.
  private static func describe(_ error: Error?) -> String {
    guard let error = error as NSError? else { return "stopped" }
    return "\(error.domain) \(error.code)"
  }

  private func waitUntilActive() {
    #if !canImport(FlutterMacOS)
      while !isCancelled {
        let state = DispatchQueue.main.sync { UIApplication.shared.applicationState }
        if state != .background { return }
        Thread.sleep(forTimeInterval: 0.5)
      }
    #endif
  }
}

/// Whether the app was in the background at any time since this was made.
private final class Interruptions {
  private let lock = NSLock()
  private var seen = false
  private var observer: NSObjectProtocol?

  init() {
    #if !canImport(FlutterMacOS)
      observer = NotificationCenter.default.addObserver(
        forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil
      ) { [weak self] _ in
        guard let self else { return }
        self.lock.lock()
        self.seen = true
        self.lock.unlock()
      }
    #endif
  }

  var happened: Bool {
    lock.lock()
    defer { lock.unlock() }
    return seen
  }

  deinit {
    if let observer { NotificationCenter.default.removeObserver(observer) }
  }
}

#if !canImport(FlutterMacOS)
  /// The photo library's own picker, handing over each file as it lies there.
  ///
  /// `image_picker` re-encodes every photo as a JPEG on the way: larger than
  /// the HEIC it came from, and no longer the original for someone who asked
  /// for the original. No permission is asked for: the picker runs outside the
  /// app, which only gets what was picked.
  private final class WeftMediaPicker: NSObject, PHPickerViewControllerDelegate,
    UIAdaptivePresentationControllerDelegate
  {
    private static var current: WeftMediaPicker?

    private let folder: URL
    private var result: FlutterResult?

    private init(folder: URL, result: @escaping FlutterResult) {
      self.folder = folder
      self.result = result
    }

    static func present(folder: URL, result: @escaping FlutterResult) {
      let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      let windows = scenes.flatMap(\.windows)
      guard current == nil,
        var top = (windows.first(where: \.isKeyWindow) ?? windows.first)?.rootViewController
      else {
        return result(FlutterError(code: "busy", message: nil, details: nil))
      }
      while let next = top.presentedViewController { top = next }

      var configuration = PHPickerConfiguration()
      configuration.selectionLimit = 0
      configuration.selection = .ordered
      configuration.filter = .any(of: [.images, .videos])
      // The file as it is, not a copy made compatible.
      configuration.preferredAssetRepresentationMode = .current
      let controller = PHPickerViewController(configuration: configuration)
      let picker = WeftMediaPicker(folder: folder, result: result)
      controller.delegate = picker
      controller.presentationController?.delegate = picker
      current = picker
      top.present(controller, animated: true)
    }

    private func finish(_ value: Any?) {
      result?(value)
      result = nil
      Self.current = nil
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
      finish([String]())
    }

    func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
      picker.dismiss(animated: true)
      let group = DispatchGroup()
      let lock = NSLock()
      var paths = [String?](repeating: nil, count: results.count)
      for (index, item) in results.enumerated() {
        let provider = item.itemProvider
        // A Live Photo offers its still picture and its film: the still.
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        guard
          let type = types.first(where: { $0.conforms(to: .image) })
            ?? types.first(where: { $0.conforms(to: .movie) })
        else { continue }
        group.enter()
        provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { url, _ in
          defer { group.leave() }
          guard let url else { return }
          // The file is gone when this returns, so it is moved within.
          let place = self.folder.appendingPathComponent(UUID().uuidString)
          let name =
            url.lastPathComponent.isEmpty
            ? "media.\(type.preferredFilenameExtension ?? "bin")" : url.lastPathComponent
          let target = place.appendingPathComponent(name)
          do {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            do {
              try FileManager.default.moveItem(at: url, to: target)
            } catch {
              try FileManager.default.copyItem(at: url, to: target)
            }
            lock.lock()
            paths[index] = target.path
            lock.unlock()
          } catch {
            NSLog("weft: a picked file could not be copied: \((error as NSError).code)")
          }
        }
      }
      group.notify(queue: .main) {
        let picked = paths.compactMap { $0 }
        if picked.isEmpty, !results.isEmpty {
          self.finish(FlutterError(code: "unreadable", message: nil, details: nil))
        } else {
          self.finish(picked)
        }
      }
    }
  }
#endif
