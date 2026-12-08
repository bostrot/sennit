#if canImport(FlutterMacOS)
  import FlutterMacOS
#else
  import Flutter
#endif
import Foundation
import ImageIO
import Vision

/// The text on a picture, read with the system's own recognizer:
/// `com.bostrot.weft/text_recognition`.
///
/// What the AI features fall back to when the configured model cannot see
/// pictures — a poster's date, a ticket's seat — read on this device, with
/// nothing sent anywhere. One file for iOS and macOS, a member of both
/// `Runner` targets, like `SnapshotChannel.swift`.
///
/// `recognize(bytes:)` answers the lines it read, joined by newlines, or nil
/// when there are none or the picture would not decode. It never throws into
/// Dart: a picture that cannot be read is simply one without text.
enum WeftTextRecognitionChannel {
  static let channelName = "com.bostrot.weft/text_recognition"

  static func register(with registrar: FlutterPluginRegistrar) {
    #if canImport(FlutterMacOS)
      let messenger = registrar.messenger
    #else
      let messenger = registrar.messenger()
    #endif
    let channel = FlutterMethodChannel(
      name: channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "recognize" else {
        result(FlutterMethodNotImplemented)
        return
      }
      let arguments = call.arguments as? [String: Any] ?? [:]
      guard let data = (arguments["bytes"] as? FlutterStandardTypedData)?.data else {
        result(nil)
        return
      }
      // Recognition takes a second or more on a large picture: off the
      // platform thread, and the answer back on the main one.
      DispatchQueue.global(qos: .utility).async {
        let text = recognize(data)
        DispatchQueue.main.async { result(text) }
      }
    }
  }

  private static func recognize(_ data: Data) -> String? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = true
    // iOS 16 and later only. Without it Vision reads with its default
    // languages, which is what older iOS did before this line existed.
    if #available(iOS 16.0, *) {
      request.automaticallyDetectsLanguage = true
    }
    let orientation =
      (CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])?[
        kCGImagePropertyOrientation] as? UInt32
    let handler = VNImageRequestHandler(
      cgImage: image,
      orientation: CGImagePropertyOrientation(rawValue: orientation ?? 1) ?? .up)
    do {
      try handler.perform([request])
    } catch {
      return nil
    }
    let lines = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    return text.isEmpty ? nil : text
  }
}
