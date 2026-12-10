import Flutter
import Foundation
import UserNotifications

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
/// * `deliveredEvents()` and `removeDelivered(eventIds:)` — the messages the
///   delivered notifications are for, and taking those of deleted messages
///   down. The extension's notifications have identifiers iOS chose, so they
///   are found by the event id in their `userInfo`; the app's own carry it in
///   their payload. See `WeftDeliveredNotifications`.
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
      switch call.method {
      case "deliveredEvents":
        WeftDeliveredNotifications.events { events in
          DispatchQueue.main.async {
            result(events.map { ["roomId": $0.roomId, "eventId": $0.eventId] })
          }
        }
        return
      case "removeDelivered":
        let ids = Set(arguments["eventIds"] as? [String] ?? [])
        WeftDeliveredNotifications.remove(eventIds: ids) { removed in
          DispatchQueue.main.async { result(removed) }
        }
        return
      default:
        break
      }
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

/// The notifications in Notification Center, by the message each is for.
///
/// The service extension posts one notification per message, under an
/// identifier iOS made up; it leaves the event id in `userInfo` (`event_id`
/// from the push, `weft_event_id` of its own). A notification the app posted
/// through `flutter_local_notifications` carries it in its JSON `payload`.
enum WeftDeliveredNotifications {
  struct Event: Equatable {
    let roomId: String
    let eventId: String
  }

  /// The message [userInfo] is a notification for, if it says.
  static func event(of userInfo: [AnyHashable: Any]) -> Event? {
    if let eventId = (userInfo["weft_event_id"] ?? userInfo["event_id"]) as? String,
      let roomId = userInfo["room_id"] as? String, !eventId.isEmpty
    {
      return Event(roomId: roomId, eventId: eventId)
    }
    guard let payload = (userInfo["payload"] as? String)?.data(using: .utf8),
      let json = try? JSONSerialization.jsonObject(with: payload) as? [String: Any],
      let eventId = json["eventId"] as? String, !eventId.isEmpty,
      let roomId = json["roomId"] as? String, !roomId.isEmpty
    else { return nil }
    return Event(roomId: roomId, eventId: eventId)
  }

  /// The messages delivered notifications are for, newest first.
  static func events(_ completion: @escaping ([Event]) -> Void) {
    UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
      let sorted = delivered.sorted { $0.date > $1.date }
      completion(sorted.compactMap { event(of: $0.request.content.userInfo) })
    }
  }

  /// Removes the delivered notifications for [eventIds]; answers how many.
  static func remove(eventIds: Set<String>, _ completion: @escaping (Int) -> Void) {
    guard !eventIds.isEmpty else {
      completion(0)
      return
    }
    let center = UNUserNotificationCenter.current()
    center.getDeliveredNotifications { delivered in
      let identifiers = delivered.compactMap { notification -> String? in
        guard let event = event(of: notification.request.content.userInfo),
          eventIds.contains(event.eventId)
        else { return nil }
        return notification.request.identifier
      }
      if !identifiers.isEmpty {
        center.removeDeliveredNotifications(withIdentifiers: identifiers)
      }
      completion(identifiers.count)
    }
  }
}
