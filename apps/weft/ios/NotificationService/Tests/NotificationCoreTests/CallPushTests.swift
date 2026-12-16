import Foundation
import UserNotifications
import XCTest

@testable import NotificationCore

final class CallPushTests: XCTestCase {
  let me = "@me:example.org"
  let audioSdp = "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\n"
  let videoSdp = "v=0\r\nm=audio 9 UDP/TLS/RTP/SAVPF 111\r\nm=video 9 UDP/TLS/RTP/SAVPF 96\r\n"

  func invite(
    callId: String = "c1", sdp: String? = nil, invitee: String? = nil, lifetime: Int? = 60_000
  ) -> [String: Any] {
    var content: [String: Any] = [
      "call_id": callId, "version": "1", "party_id": "DEV",
      "offer": ["type": "offer", "sdp": sdp ?? audioSdp],
    ]
    if let invitee { content["invitee"] = invitee }
    if let lifetime { content["lifetime"] = lifetime }
    return ["type": "m.call.invite", "room_id": "!r:example.org", "content": content]
  }

  func event(
    _ plaintext: [String: Any], encrypted: Bool = false, sender: String = "@anna:example.org",
    age: Int? = 1_000
  ) -> [String: Any] {
    var event: [String: Any] = [
      "type": encrypted ? "m.room.encrypted" : plaintext["type"]!,
      "sender": sender,
      "content": encrypted ? ["algorithm": "m.megolm.v1.aes-sha2"] : plaintext["content"]!,
    ]
    if let age { event["unsigned"] = ["age": age] }
    return event
  }

  func from(_ event: [String: Any], decrypted: [String: Any]? = nil) -> CallPush? {
    CallPush.from(
      roomId: "!r:example.org", eventId: "$e", event: event, decrypted: decrypted,
      selfUserId: me, displayName: "Anna")
  }

  func testAnUnencryptedInviteRings() {
    let call = from(event(invite()))
    XCTAssertEqual(
      call,
      CallPush(
        callId: "c1", roomId: "!r:example.org", eventId: "$e", sender: "@anna:example.org",
        displayName: "Anna", video: false))
  }

  func testAnEncryptedInviteRingsFromItsPlaintext() {
    let plaintext = invite(sdp: videoSdp)
    let call = from(event(plaintext, encrypted: true), decrypted: plaintext)
    XCTAssertEqual(call?.callId, "c1")
    XCTAssertEqual(call?.video, true)
  }

  func testAnEncryptedEventThatCouldNotBeDecryptedDoesNotRing() {
    XCTAssertNil(from(event(invite(), encrypted: true), decrypted: nil))
  }

  func testAMessageDoesNotRing() {
    let message: [String: Any] = [
      "type": "m.room.message", "content": ["msgtype": "m.text", "body": "hi"],
    ]
    XCTAssertNil(from(event(message)))
  }

  func testOurOwnInviteDoesNotRing() {
    XCTAssertNil(from(event(invite(), sender: me)))
  }

  func testAnInviteForSomeoneElseDoesNotRing() {
    XCTAssertNil(from(event(invite(invitee: "@bob:example.org"))))
    XCTAssertNotNil(from(event(invite(invitee: me))))
  }

  func testAnExpiredInviteDoesNotRing() {
    XCTAssertNil(from(event(invite(lifetime: 30_000), age: 30_000)))
    XCTAssertNotNil(from(event(invite(lifetime: 30_000), age: 29_999)))
    // No lifetime: the default 60 s.
    XCTAssertNil(from(event(invite(lifetime: nil), age: 60_000)))
    // No age: fresh; the app's grace period ends a stale ring.
    XCTAssertNotNil(from(event(invite(), age: nil)))
  }

  func testAnInviteWithoutACallIdDoesNotRing() {
    XCTAssertNil(from(event(invite(callId: ""))))
  }

  func testVideoIsReadFromTheSdpAndARefusedSectionIsNotVideo() {
    XCTAssertTrue(CallPush.offersVideo(videoSdp))
    XCTAssertFalse(CallPush.offersVideo(audioSdp))
    XCTAssertFalse(CallPush.offersVideo("m=audio 9 RTP 111\nm=video 0 RTP 96\n"))
  }

  func testThePayloadCarriesWhatTheCallManagerReads() {
    let payload = from(event(invite(sdp: videoSdp)))!.payload
    XCTAssertEqual(payload["call_id"] as? String, "c1")
    XCTAssertEqual(payload["handle"] as? String, "@anna:example.org")
    XCTAssertEqual(payload["display_name"] as? String, "Anna")
    XCTAssertEqual(payload["video"] as? Bool, true)
    XCTAssertEqual(payload["room_id"] as? String, "!r:example.org")
  }

  // MARK: - What is delivered

  let presentation = PushPresentation(
    threadId: "!r:example.org", title: "Anna", senderId: "@anna:example.org",
    senderName: "Anna", body: "", isGroup: false)

  func original() -> UNMutableNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = "Sennit"
    content.subtitle = "a room"
    content.body = "New message"
    content.userInfo = ["room_id": "!r:example.org", "event_id": "$e"]
    return content
  }

  func call(video: Bool) -> CallPush {
    from(event(invite(sdp: video ? videoSdp : audioSdp)))!
  }

  /// With the filtering entitlement an empty content is not shown, so a call
  /// iOS took leaves nothing in Notification Centre beside the ring.
  func testHandedOverCallDeliversNothingVisible() {
    let delivered = call(video: false).delivery(
      reported: true, presentation: presentation, callText: "Incoming call",
      videoText: "Incoming video call", over: original())
    XCTAssertEqual(delivered.title, "")
    XCTAssertEqual(delivered.subtitle, "")
    XCTAssertEqual(delivered.body, "")
    XCTAssertNil(delivered.sound)
    XCTAssertTrue(delivered.userInfo.isEmpty)
  }

  func testRefusedCallIsShownAsIncomingCallWithSound() {
    let delivered = call(video: false).delivery(
      reported: false, presentation: presentation, callText: "Incoming call",
      videoText: "Incoming video call", over: original())
    XCTAssertEqual(delivered.title, "Anna")
    XCTAssertEqual(delivered.subtitle, "")
    XCTAssertEqual(delivered.body, "Incoming call")
    XCTAssertEqual(delivered.categoryIdentifier, "weft.call")
    XCTAssertEqual(delivered.threadIdentifier, "!r:example.org")
    XCTAssertNotNil(delivered.sound)
    // The tap still opens the call's room.
    XCTAssertEqual(delivered.userInfo["event_id"] as? String, "$e")
  }

  func testRefusedVideoCallSaysVideo() {
    let delivered = call(video: true).delivery(
      reported: false, presentation: presentation, callText: "Incoming call",
      videoText: "Incoming video call", over: original())
    XCTAssertEqual(delivered.body, "Incoming video call")
  }

  func testRefusedCallWithoutTheAppsWordsKeepsTheBody() {
    let delivered = call(video: false).delivery(
      reported: false, presentation: presentation, callText: nil, videoText: nil,
      over: original())
    XCTAssertEqual(delivered.body, "New message")
  }
}

