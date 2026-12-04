import Flutter
import Foundation

/// The app's end of `com.bostrot.weft/notification_share`: what the
/// notification service extension needs to turn a push into a notification,
/// handed over by `lib/services/notifications/notification_share.dart`.
///
/// * `setSession(homeserver:userId:accessToken:)` — the account, into the
///   keychain group shared with the extension alone. The file key is made on
///   the first call and kept after.
/// * `setDirectory(json:)` and `setKeys(json:)` — `WeftNotificationShare`'s
///   `Directory` and `RoomKeys`, as JSON; decoded here so a malformed payload is
///   refused rather than sealed, then sealed under the file key.
/// * `clear()` — sign-out: the keychain item, the files and the avatar cache.
///
/// Every method answers `false` rather than throwing: a build without the
/// entitlements (unsigned, simulator without a team) has nowhere to write, and
/// that only costs the extension its sender pictures.
enum WeftNotificationShareChannel {
  static let channelName = "com.bostrot.weft/notification_share"
  private static let queue = DispatchQueue(label: "com.bostrot.weft.notification-share")

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName, binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      let arguments = call.arguments as? [String: Any] ?? [:]
      queue.async {
        let answer = handle(call.method, arguments)
        DispatchQueue.main.async { result(answer) }
      }
    }
  }

  private static func handle(_ method: String, _ arguments: [String: Any]) -> Any? {
    let group = WeftNotificationShare.keychainGroup()
    switch method {
    case "setSession":
      guard let group,
        let homeserver = arguments["homeserver"] as? String,
        let userId = arguments["userId"] as? String,
        let accessToken = arguments["accessToken"] as? String
      else { return false }
      let existing = WeftNotificationShare.readSession(group: group)
      // A different account is a different install as far as the files are
      // concerned: nothing sealed for the last one may be read for this one.
      let sameAccount = existing?.userId == userId
      if !sameAccount { WeftNotificationShare.clear(group: group) }
      let session = WeftNotificationShare.Session(
        homeserver: homeserver, userId: userId, accessToken: accessToken,
        fileKey: sameAccount ? existing!.fileKey : WeftNotificationShare.newFileKey())
      if session == existing { return true }
      return WeftNotificationShare.writeSession(session, group: group)
    case "setDirectory":
      return seal(WeftNotificationShare.Directory.self, arguments, WeftNotificationShare.directoryFile)
    case "setKeys":
      return seal(WeftNotificationShare.RoomKeys.self, arguments, WeftNotificationShare.keysFile)
    case "clear":
      WeftNotificationShare.clear(group: group)
      return nil
    default:
      return FlutterMethodNotImplemented
    }
  }

  private static func seal<T: Codable>(
    _ type: T.Type, _ arguments: [String: Any], _ file: String
  ) -> Bool {
    guard let group = WeftNotificationShare.keychainGroup(),
      let session = WeftNotificationShare.readSession(group: group),
      let json = (arguments["json"] as? String)?.data(using: .utf8),
      let value = try? JSONDecoder().decode(type, from: json)
    else { return false }
    return (try? WeftNotificationShare.write(value, to: file, key: session.fileKey)) != nil
  }
}
