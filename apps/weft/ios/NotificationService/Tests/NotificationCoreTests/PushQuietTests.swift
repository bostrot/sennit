import Foundation
import XCTest

@testable import NotificationCore

/// Pushes that arrive in quiet hours or with the main switch off, while
/// Sennit is closed, by the cases `quiet_cases_test.dart` holds the running
/// app to.
final class PushQuietTests: XCTestCase {
  typealias Share = WeftNotificationShare

  struct Case: Decodable {
    var name: String
    var at: String
    var zone: String
    var offset: Int
    var off: Bool?
    var quiet: Share.Quiet?
    var bypassQuiet: Bool?
    var muted: Bool?
    var mentioned: Bool
    var result: String

    var directory: Share.Directory {
      Share.Directory(
        showPreviews: true,
        labels: Share.Labels(
          hiddenPreview: "New message", image: "", video: "", audio: "", voice: "", file: "",
          location: "", sticker: "", poll: ""),
        rooms: [
          "!r:example.org": Share.Room(
            chat: "c", title: "Forum", avatar: nil, group: true,
            mute: muted == true ? Share.Mute(muted: true, mentions: true) : nil,
            bypassQuiet: bypassQuiet)
        ],
        names: ["Mia"], off: off, quiet: quiet)
    }

    var delivery: PushDelivery? {
      ["alert": .alert, "silent": .silent, "nothing": .nothing][result]
    }
  }

  func cases() throws -> [Case] {
    let url = try XCTUnwrap(Bundle.module.url(forResource: "quiet_cases", withExtension: "json"))
    return try JSONDecoder().decode([Case].self, from: Data(contentsOf: url))
  }

  func resolver(_ item: Case, directory: Share.Directory?) throws -> PushResolver {
    let now = try XCTUnwrap(ISO8601DateFormatter().date(from: item.at))
    let zone = try XCTUnwrap(TimeZone(identifier: item.zone))
    // The offset the running app is tested with is the one iOS finds.
    XCTAssertEqual(zone.secondsFromGMT(for: now), item.offset * 60, item.name)
    return PushResolver(
      session: Share.Session(
        homeserver: "https://hs.example", userId: "@me:example.org", accessToken: "t",
        fileKey: Share.newFileKey()),
      directory: { directory }, roomKeys: { nil }, avatarCache: nil,
      protocolClasses: [Homeserver.self], now: { now }, zone: { zone })
  }

  func testEveryCaseIsShownAsTheRunningAppShowsIt() async throws {
    for item in try cases() {
      Homeserver.event = [
        "type": "m.room.message", "sender": "@them:example.org",
        "content": ["msgtype": "m.text", "body": item.mentioned ? "Mia, can you look?" : "done"],
      ]
      let resolved = try await resolver(item, directory: item.directory).resolve(
        roomId: "!r:example.org", eventId: "$e", fallbackBody: "New message")
      XCTAssertEqual(resolved?.delivery, try XCTUnwrap(item.delivery), item.name)
    }
  }

  /// Nothing fetched, or no key for it: as a message that mentions nobody.
  func testAMessageThatCannotBeReadFollowsTheSameHours() async throws {
    Homeserver.event = [
      "type": "m.room.encrypted", "sender": "@them:example.org",
      "content": ["algorithm": "m.megolm.v1.aes-sha2"],
    ]
    for item in try cases() where !item.mentioned {
      let resolver = try resolver(item, directory: item.directory)
      let resolved = await resolver.resolve(
        roomId: "!r:example.org", eventId: "$e", fallbackBody: "New message")
      XCTAssertEqual(resolved?.delivery, item.delivery, item.name)
      XCTAssertEqual(
        resolver.deliveryUnresolved(roomId: "!r:example.org"), item.delivery, item.name)
    }
  }

  func testARoomTheAppHasNotListedYetIsHeldToThemToo() throws {
    for item in try cases()
    where !item.mentioned && item.bypassQuiet != true && item.muted != true {
      XCTAssertEqual(
        try resolver(item, directory: item.directory).deliveryUnresolved(roomId: "!new"),
        item.delivery, item.name)
    }
  }

  func testWithoutTheSharedFileThePushIsShown() throws {
    for item in try cases() {
      XCTAssertEqual(
        try resolver(item, directory: nil).deliveryUnresolved(roomId: "!r:example.org"), .alert)
    }
  }

  func testACallRingsThroughAllOfIt() async throws {
    Homeserver.event = [
      "type": "m.call.invite", "sender": "@them:example.org", "unsigned": ["age": 10],
      "content": ["call_id": "1", "lifetime": 60000],
    ]
    for item in try cases() {
      let resolved = try await resolver(item, directory: item.directory).resolve(
        roomId: "!r:example.org", eventId: "$e", fallbackBody: "New message")
      XCTAssertNotNil(resolved?.call, item.name)
      XCTAssertEqual(resolved?.delivery, .alert, item.name)
    }
  }

  /// "Keep chats archived": nothing is shown, not even a mention or a message
  /// that cannot be read, and with quiet hours that would list it silently.
  /// A call still rings.
  func testAnArchivedChatThatStaysArchivedShowsNothing() async throws {
    let json = #"{"chat":"c","title":"Anna","group":false,"quiet":true}"#
    let room = try JSONDecoder().decode(Share.Room.self, from: Data(json.utf8))
    XCTAssertEqual(room.quiet, true)
    for item in try cases() {
      var directory = item.directory
      directory.rooms["!r:example.org"] = room
      let resolver = try resolver(item, directory: directory)
      Homeserver.event = [
        "type": "m.room.message", "sender": "@them:example.org",
        "content": ["msgtype": "m.text", "body": "Mia, can you look?"],
      ]
      let message = await resolver.resolve(
        roomId: "!r:example.org", eventId: "$e", fallbackBody: "New message")
      XCTAssertEqual(message?.delivery, .nothing, item.name)
      XCTAssertEqual(resolver.deliveryUnresolved(roomId: "!r:example.org"), .nothing, item.name)
      Homeserver.event = [
        "type": "m.call.invite", "sender": "@them:example.org", "unsigned": ["age": 10],
        "content": ["call_id": "1", "lifetime": 60000],
      ]
      let call = await resolver.resolve(
        roomId: "!r:example.org", eventId: "$e", fallbackBody: "New message")
      XCTAssertNotNil(call?.call, item.name)
      XCTAssertEqual(call?.delivery, .alert, item.name)
    }
  }
}
