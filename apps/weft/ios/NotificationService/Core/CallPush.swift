import Foundation
import UserNotifications

/// An `m.call.invite` found behind a push, as CallKit needs it to ring.
///
/// A push for a call is an ordinary `event_id_only` push: the homeserver tells
/// the gateway *that* something happened and nothing about what, and in an
/// encrypted room it could not tell a call from a message even if it wanted
/// to. So the gateway cannot send a VoIP push for a call. The extension can:
/// it fetches and decrypts the event anyway, and when it is a live invite it
/// hands it to the app through `CXProvider.reportNewIncomingVoIPPushPayload`,
/// which wakes the app through PushKit with [payload] as if a VoIP push had
/// carried it. `WeftCallManager` reads the same keys.
///
/// Pure, so the decision — ring or not — is tested without a device.
struct CallPush: Equatable {
  var callId: String
  var roomId: String
  var eventId: String
  var sender: String
  var displayName: String?
  var video: Bool

  /// What `WeftCallManager.pushRegistry(_:didReceiveIncomingPushWith:…)` reads.
  var payload: [String: Any] {
    var payload: [String: Any] = [
      "call_id": callId,
      "room_id": roomId,
      "event_id": eventId,
      "sender": sender,
      "handle": sender,
      "video": video,
    ]
    if let displayName { payload["display_name"] = displayName }
    return payload
  }

  /// The invite's lifetime when it does not say, as in `weft_call`.
  static let defaultLifetimeMs = 60_000

  /// A ringing call for [event] — as the server returned it, with [decrypted]
  /// its plaintext when it was encrypted — or nil when it is not an invite,
  /// is our own, or has already expired.
  ///
  /// Expiry is measured with `unsigned.age`, not `origin_server_ts`, for the
  /// reason `call_signalling.dart` gives: age carries no clock, and a phone an
  /// hour fast would otherwise never ring. An invite with no age is treated as
  /// fresh; a stale ring ends itself after `pushGraceSeconds` anyway.
  static func from(
    roomId: String,
    eventId: String,
    event: [String: Any],
    decrypted: [String: Any]?,
    selfUserId: String,
    displayName: String?
  ) -> CallPush? {
    let readable = (event["type"] as? String) == "m.room.encrypted" ? decrypted : event
    guard let readable, readable["type"] as? String == "m.call.invite",
      let content = readable["content"] as? [String: Any],
      let callId = content["call_id"] as? String, !callId.isEmpty
    else { return nil }
    let sender = event["sender"] as? String ?? ""
    // Our own invite, from another of our devices, is a call we placed.
    guard !sender.isEmpty, sender != selfUserId else { return nil }
    // An invite addressed to someone else in the room is not ours to ring.
    if let invitee = content["invitee"] as? String, !invitee.isEmpty, invitee != selfUserId {
      return nil
    }
    let lifetime = intValue(content["lifetime"]) ?? defaultLifetimeMs
    let unsigned = event["unsigned"] as? [String: Any]
    if let age = intValue(unsigned?["age"]), age >= lifetime { return nil }

    let offer = content["offer"] as? [String: Any]
    return CallPush(
      callId: callId, roomId: roomId, eventId: eventId, sender: sender,
      displayName: displayName, video: offersVideo(offer?["sdp"] as? String ?? ""))
  }

  /// Whether [sdp] has a live `m=video` section; port 0 is a refused one.
  /// Mirrors `sdpOffersVideo` in `weft_matrix`.
  static func offersVideo(_ sdp: String) -> Bool {
    for line in sdp.split(whereSeparator: \.isNewline) {
      guard line.hasPrefix("m=video ") else { continue }
      let port = line.dropFirst("m=video ".count).split(separator: " ").first
      if port != "0" { return true }
    }
    return false
  }

  private static func intValue(_ value: Any?) -> Int? {
    switch value {
    case let int as Int: return int
    case let number as NSNumber: return number.intValue
    case let double as Double: return Int(double)
    default: return nil
    }
  }
}

extension CallPush {
  /// What the extension delivers once it has tried to hand the call over.
  ///
  /// [reported]: iOS took it, and CallKit rings. Then an empty content, which
  /// with `com.apple.developer.usernotifications.filtering` on the extension is
  /// not shown at all — the ring is the notification. Otherwise "Incoming
  /// call" (or [videoText]) under the caller's name, with sound, over a copy of
  /// [original], so the phone still rings in some form and a tap opens the
  /// call in the app. A missing text keeps [original]'s body.
  func delivery(
    reported: Bool,
    presentation: PushPresentation,
    callText: String?,
    videoText: String?,
    over original: UNNotificationContent
  ) -> UNNotificationContent {
    if reported { return UNNotificationContent() }
    let content =
      original.mutableCopy() as? UNMutableNotificationContent ?? UNMutableNotificationContent()
    content.threadIdentifier = presentation.threadId
    content.title = presentation.senderName
    content.subtitle = ""
    content.body = (video ? videoText : callText) ?? content.body
    content.categoryIdentifier = "weft.call"
    content.sound = .default
    return content
  }
}
