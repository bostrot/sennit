import Foundation
import XCTest

@testable import NotificationCore

/// A push for a chat muted only on this phone, resolved the way the extension
/// does it while Sennit is closed, against a homeserver answered from memory.
final class PushMuteTests: XCTestCase {
  typealias Share = WeftNotificationShare
  typealias Mute = WeftNotificationShare.Mute

  let me = "@me:example.org"
  let noon = Date(timeIntervalSince1970: 1_800_000_000)

  func directory(_ mute: Mute?) -> Share.Directory {
    Share.Directory(
      showPreviews: true,
      labels: Share.Labels(
        hiddenPreview: "New message", image: "Photo", video: "Video", audio: "Audio",
        voice: "Voice message", file: "File", location: "Location", sticker: "Sticker",
        poll: "Poll"),
      rooms: [
        "!r:example.org": Share.Room(chat: "c", title: "Forum", avatar: nil, group: true, mute: mute)
      ],
      names: ["Mia"])
  }

  func resolver(_ mute: Mute?) -> PushResolver {
    PushResolver(
      session: Share.Session(
        homeserver: "https://hs.example", userId: me, accessToken: "t",
        fileKey: Share.newFileKey()),
      directory: { self.directory(mute) }, roomKeys: { nil }, avatarCache: nil,
      protocolClasses: [Homeserver.self], now: { self.noon })
  }

  /// Whether a push for an event with [content] is shown.
  func shows(
    _ mute: Mute?, _ content: [String: Any], type: String = "m.room.message"
  ) async throws -> Bool {
    Homeserver.event = ["type": type, "sender": "@them:example.org", "content": content]
    let resolved = await resolver(mute).resolve(
      roomId: "!r:example.org", eventId: "$e", fallbackBody: "New message")
    return try XCTUnwrap(resolved).delivery != .nothing
  }

  let text: [String: Any] = ["msgtype": "m.text", "body": "done"]
  /// A reply in a thread is muted with its chat.
  let threaded: [String: Any] = [
    "msgtype": "m.text", "body": "done",
    "m.relates_to": ["rel_type": "m.thread", "event_id": "$root"],
  ]
  let naming: [String: Any] = ["msgtype": "m.text", "body": "Mia, can you look?"]

  func until(_ seconds: TimeInterval) -> Double {
    (noon.timeIntervalSince1970 + seconds) * 1000
  }

  func testAChatThatIsNotMutedIsShown() async throws {
    let shown = try await shows(nil, text)
    XCTAssertTrue(shown)
  }

  func testATimedMuteIsQuietUntilItEnds() async throws {
    var shown = try await shows(Mute(until: until(60), mentions: true), text)
    XCTAssertFalse(shown)
    shown = try await shows(Mute(until: until(60), mentions: true), threaded)
    XCTAssertFalse(shown)
    shown = try await shows(Mute(until: until(0), mentions: true), text)
    XCTAssertTrue(shown)
  }

  func testAMentionGetsThroughAMuteOnlyWhenTheUserLetsIt() async throws {
    var shown = try await shows(Mute(muted: true, mentions: true), naming)
    XCTAssertTrue(shown)
    shown = try await shows(Mute(muted: true, mentions: false), naming)
    XCTAssertFalse(shown)
    shown = try await shows(Mute(off: true, mentions: true), naming)
    XCTAssertFalse(shown)
  }

  func testMentionsOnlyShowsAMention() async throws {
    let mute = Mute(mentionsOnly: true, mentions: false)
    var shown = try await shows(mute, text)
    XCTAssertFalse(shown)
    shown = try await shows(mute, naming)
    XCTAssertTrue(shown)
    shown = try await shows(
      mute, ["msgtype": "m.text", "body": "look", "m.mentions": ["user_ids": [me]]])
    XCTAssertTrue(shown)
  }

  func testAMessageThatCannotBeReadStaysQuietInAMutedChat() async throws {
    let shown = try await shows(
      Mute(muted: true, mentions: true), ["algorithm": "m.megolm.v1.aes-sha2"],
      type: "m.room.encrypted")
    XCTAssertFalse(shown)
  }

  func testWhatIsShownWhenNothingCanBeFetched() {
    func delivery(_ mute: Mute?, _ room: String = "!r:example.org") -> PushDelivery {
      resolver(mute).deliveryUnresolved(roomId: room)
    }
    XCTAssertEqual(delivery(Mute(muted: true, mentions: true)), .nothing)
    XCTAssertEqual(delivery(Mute(until: until(-1), mentions: true)), .alert)
    XCTAssertEqual(delivery(nil), .alert)
    XCTAssertEqual(delivery(Mute(muted: true, mentions: true), "!new:example.org"), .alert)
  }

  func testACallStillRingsInAMutedChat() async throws {
    Homeserver.event = [
      "type": "m.call.invite", "sender": "@them:example.org", "unsigned": ["age": 10],
      "content": ["call_id": "1", "lifetime": 60000],
    ]
    let resolved = await resolver(Mute(muted: true, mentions: false)).resolve(
      roomId: "!r:example.org", eventId: "$e", fallbackBody: "New message")
    XCTAssertNotNil(resolved?.call)
    XCTAssertEqual(resolved?.delivery, .alert)
  }

  func testNamesMatchWholeWordsOnly() {
    XCTAssertTrue(PushMute.names(["al"], in: "ask Al."))
    XCTAssertFalse(PushMute.names(["al"], in: "also"))
    XCTAssertFalse(PushMute.names(["al"], in: "Álal"))
    XCTAssertFalse(PushMute.names(["a"], in: "a"))
    XCTAssertTrue(PushMute.names(["@room"], in: "hey @room!"))
  }

  /// Monday to Friday, 09:00 to 17:00, an hour ahead of UTC.
  func testLabelHoursFollowTheClockOfThePhoneThatSetThem() {
    let work = Share.Hours(days: [1, 2, 3, 4, 5], start: 540, end: 1020, offset: 60)
    let night = Share.Hours(days: [5], start: 1320, end: 120, offset: 0)
    func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
    XCTAssertTrue(PushMute.isActive(work, at: at("2026-12-21T08:00:00Z")))
    XCTAssertFalse(PushMute.isActive(work, at: at("2026-12-21T07:59:00Z")))
    XCTAssertFalse(PushMute.isActive(work, at: at("2026-12-21T16:00:00Z")))
    XCTAssertFalse(PushMute.isActive(work, at: at("2026-12-20T10:00:00Z")))
    // A Friday night shift is still on early on Saturday.
    XCTAssertTrue(PushMute.isActive(night, at: at("2026-12-19T01:00:00Z")))
    XCTAssertFalse(PushMute.isActive(night, at: at("2026-12-18T01:00:00Z")))

    let mute = Mute(hours: [work], mentions: false)
    XCTAssertTrue(PushMute.silences(mute, at: at("2026-12-20T10:00:00Z"), mentioned: false))
    XCTAssertFalse(PushMute.silences(mute, at: at("2026-12-21T10:00:00Z"), mentioned: false))
  }

  /// A directory an older app wrote, before this update's first start.
  func testADirectoryWithoutMutesStillOpens() throws {
    let json = Data(
      #"{"showPreviews":true,"labels":{"hiddenPreview":"","image":"","video":"","audio":"","voice":"","file":"","location":"","sticker":"","poll":""},"rooms":{"!r":{"chat":"c","title":"t","group":true}}}"#
        .utf8)
    let directory = try JSONDecoder().decode(Share.Directory.self, from: json)
    XCTAssertNil(directory.rooms["!r"]?.mute)
  }
}

/// Answers for the homeserver: [event] for the event, nothing for the rest.
final class Homeserver: URLProtocol {
  nonisolated(unsafe) static var event: [String: Any] = [:]

  override class func canInit(with request: URLRequest) -> Bool { true }
  override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
  override func stopLoading() {}

  override func startLoading() {
    let isEvent = request.url?.path.contains("/event/") ?? false
    let response = HTTPURLResponse(
      url: request.url!, statusCode: isEvent ? 200 : 404, httpVersion: nil, headerFields: nil)!
    client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    if isEvent {
      client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: Self.event))
    }
    client?.urlProtocolDidFinishLoading(self)
  }
}
