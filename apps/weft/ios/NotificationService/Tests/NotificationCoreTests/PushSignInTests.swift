import Foundation
import XCTest

@testable import NotificationCore

/// A bridge's reports about its own state, arriving while Sennit is closed.
final class PushSignInTests: XCTestCase {
  typealias Share = WeftNotificationShare

  static let bot = "@whatsappbot:example.org"

  /// The bridge bot's chat: the report the push is for, and what is around it.
  final class Chat: URLProtocol {
    nonisolated(unsafe) static var event: [String: Any] = [:]
    nonisolated(unsafe) static var before: [[String: Any]] = []
    nonisolated(unsafe) static var after: [[String: Any]] = []
    nonisolated(unsafe) static var contextFails = false

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
      let path = request.url!.path
      var body: Any?
      if path.contains("/event/") { body = Self.event }
      if path.contains("/context/"), !Self.contextFails {
        body = ["events_before": Self.before, "events_after": Self.after]
      }
      client?.urlProtocol(
        self,
        didReceive: HTTPURLResponse(
          url: request.url!, statusCode: body == nil ? 404 : 200, httpVersion: nil,
          headerFields: nil)!, cacheStoragePolicy: .notAllowed)
      if let body {
        client?.urlProtocol(self, didLoad: try! JSONSerialization.data(withJSONObject: body))
      }
      client?.urlProtocolDidFinishLoading(self)
    }
  }

  func report(
    _ state: String, login: String = "1", name: String? = "+49 30 000001", action: String? = nil,
    error: String? = nil, sender: String = bot
  ) -> [String: Any] {
    var content: [String: Any] = ["state_event": state, "remote_id": login]
    content["remote_name"] = name
    content["user_action"] = action
    content["error"] = error
    return [
      "type": "m.room.message", "sender": sender,
      "content": [
        "msgtype": "m.notice", "body": "raw bridge text", "fi.mau.bridge_state": content,
      ],
    ]
  }

  func directory(
    accounts: [String] = ["1"], off: Bool? = nil, networkOff: Bool? = nil,
    quiet: Share.Quiet? = nil, bots: Bool = true, away: Bool = true
  ) -> Share.Directory {
    Share.Directory(
      showPreviews: true,
      labels: Share.Labels(
        hiddenPreview: "New message", image: "", video: "", audio: "", voice: "", file: "",
        location: "", sticker: "", poll: ""),
      rooms: [:], off: off, quiet: quiet,
      bots: bots
        ? [
          Self.bot: Share.Bot(
            network: "whatsapp", title: "WhatsApp is signed out",
            body: "Sign in again.", bodyAccount: "\u{fffc} · Sign in again.",
            accounts: accounts, off: networkOff,
            awayTitle: away ? "Open WhatsApp once" : nil,
            awayBody: away ? "Not opened for long." : nil,
            awayBodyAccount: away ? "\u{fffc} · Not opened for long." : nil)
        ] : nil)
  }

  func resolve(
    _ event: [String: Any], before: [[String: Any]] = [], after: [[String: Any]] = [],
    in directory: Share.Directory? = nil, at time: String = "2026-12-01T12:00:00Z"
  ) async throws -> PushResolver.Resolved {
    Chat.event = event
    Chat.before = before
    Chat.after = after
    let now = try XCTUnwrap(ISO8601DateFormatter().date(from: time))
    let directory = directory ?? self.directory()
    let resolver = PushResolver(
      session: Share.Session(
        homeserver: "https://hs.example", userId: "@me:example.org", accessToken: "t",
        fileKey: Share.newFileKey()),
      directory: { directory }, roomKeys: { nil }, avatarCache: nil,
      protocolClasses: [Chat.self], now: { now }, zone: { TimeZone(identifier: "UTC")! },
      settle: 0)
    let resolved = await resolver.resolve(
      roomId: "!bot:example.org", eventId: "$e", fallbackBody: "New message")
    return try XCTUnwrap(resolved)
  }

  override func setUp() { Chat.contextFails = false }

  func testALostSignInIsSaidInTheAppsWords() async throws {
    let resolved = try await resolve(report("BAD_CREDENTIALS"))
    XCTAssertEqual(resolved.delivery, .alert)
    XCTAssertEqual(resolved.signIn?.title, "WhatsApp is signed out")
    XCTAssertEqual(resolved.signIn?.body, "Sign in again.")
    XCTAssertEqual(resolved.signIn?.link, "weft://bridges/signin?network=whatsapp&login=1")
    XCTAssertNil(resolved.signIn?.delay)
  }

  func testOneOfSeveralAccountsIsNamed() async throws {
    let resolved = try await resolve(
      report("BAD_CREDENTIALS"), in: directory(accounts: ["1", "2"]))
    XCTAssertEqual(resolved.signIn?.body, "+49 30 000001 · Sign in again.")
    let unnamed = try await resolve(
      report("BAD_CREDENTIALS", name: " "), in: directory(accounts: ["1", "2"]))
    XCTAssertEqual(unnamed.signIn?.body, "Sign in again.")
  }

  func testAnythingElseABridgeReportsIsNotShown() async throws {
    for state in ["TRANSIENT_DISCONNECT", "UNKNOWN_ERROR", "CONNECTED", "LOGGED_OUT"] {
      let resolved = try await resolve(report(state))
      XCTAssertEqual(resolved.delivery, .nothing, state)
      XCTAssertNil(resolved.signIn, state)
    }
  }

  func testWhatOnlyThePhoneCanDoKeepsItsText() async throws {
    let resolved = try await resolve(report("TRANSIENT_DISCONNECT", action: "OPEN_NATIVE"))
    XCTAssertEqual(resolved.delivery, .alert)
    XCTAssertEqual(resolved.presentation.body, "raw bridge text")
  }

  /// WhatsApp's warning before it signs out, as its bridge writes it.
  func away(login: String = "1") -> [String: Any] {
    report("TRANSIENT_DISCONNECT", login: login, action: "OPEN_NATIVE", error: "wa-phone-offline")
  }

  func testTheWarningBeforeALossIsSaidQuietly() async throws {
    let resolved = try await resolve(away())
    XCTAssertEqual(resolved.delivery, .silent)
    XCTAssertEqual(resolved.signIn?.title, "Open WhatsApp once")
    XCTAssertEqual(resolved.signIn?.body, "Not opened for long.")
    XCTAssertEqual(resolved.signIn?.link, "weft://bridges/phone?network=whatsapp&login=1")
    XCTAssertEqual(resolved.signIn?.quiet, true)
    let named = try await resolve(away(), in: directory(accounts: ["1", "2"]))
    XCTAssertEqual(named.signIn?.body, "+49 30 000001 · Not opened for long.")
  }

  func testTheWarningIsSaidOnceAndNotWhenSolved() async throws {
    let again = try await resolve(away(), before: [report("TRANSIENT_DISCONNECT"), away()])
    XCTAssertNil(again.signIn)
    let solved = try await resolve(away(), after: [report("CONNECTED")])
    XCTAssertNil(solved.signIn)
    let off = try await resolve(away(), in: directory(networkOff: true))
    XCTAssertNil(off.signIn)
    XCTAssertEqual(off.delivery, .nothing)
    let next = try await resolve(away(), before: [report("CONNECTED"), away()])
    XCTAssertNotNil(next.signIn)
  }

  func testTheLossAfterTheWarningIsNews() async throws {
    let lost = try await resolve(report("BAD_CREDENTIALS"), before: [away()])
    XCTAssertEqual(lost.signIn?.title, "WhatsApp is signed out")
    XCTAssertEqual(lost.delivery, .alert)
    // Both arrived together: only the loss counts.
    let old = try await resolve(away(), after: [report("BAD_CREDENTIALS")])
    XCTAssertNil(old.signIn)
  }

  func testQuietHoursHoldTheWarningToo() async throws {
    let night = Share.Quiet(start: 22 * 60, end: 7 * 60, mentions: false, silent: false)
    let held = try await resolve(
      away(), in: directory(quiet: night), at: "2026-12-01T23:30:00Z")
    XCTAssertEqual(held.delivery, .nothing)
    XCTAssertEqual(held.signIn?.delay, 7.5 * 3600)
    XCTAssertEqual(held.signIn?.quiet, true)
  }

  func testAnOlderAppsDirectoryShowsTheBridgesWarning() async throws {
    let resolved = try await resolve(away(), in: directory(away: false))
    XCTAssertNil(resolved.signIn)
    XCTAssertEqual(resolved.delivery, .alert)
    XCTAssertEqual(resolved.presentation.body, "raw bridge text")
  }

  func testTheSameLossAgainIsNotNews() async throws {
    let again = try await resolve(
      report("BAD_CREDENTIALS"),
      before: [report("TRANSIENT_DISCONNECT"), report("BAD_CREDENTIALS"), report("CONNECTED")])
    XCTAssertEqual(again.delivery, .nothing)
    XCTAssertNil(again.signIn)
  }

  func testALossAfterAReconnectIsNews() async throws {
    let resolved = try await resolve(
      report("BAD_CREDENTIALS"), before: [report("CONNECTED"), report("BAD_CREDENTIALS")])
    XCTAssertNotNil(resolved.signIn)
  }

  func testAnotherAccountOrAnotherSenderSaysNothingAboutThisOne() async throws {
    let resolved = try await resolve(
      report("BAD_CREDENTIALS"),
      before: [
        report("BAD_CREDENTIALS", login: "2"),
        report("BAD_CREDENTIALS", sender: "@me:example.org"),
      ], after: [report("CONNECTED", login: "2")])
    XCTAssertNotNil(resolved.signIn)
  }

  func testAnAccountThatIsBackAlreadyIsNotReported() async throws {
    for state in ["CONNECTED", "LOGGED_OUT"] {
      let resolved = try await resolve(report("BAD_CREDENTIALS"), after: [report(state)])
      XCTAssertNil(resolved.signIn, state)
      XCTAssertEqual(resolved.delivery, .nothing, state)
    }
  }

  func testWithoutTheChatAroundItTheLossIsSaid() async throws {
    Chat.contextFails = true
    let resolved = try await resolve(report("BAD_CREDENTIALS"))
    XCTAssertNotNil(resolved.signIn)
  }

  func testSwitchedOffNotificationsStayOff() async throws {
    for off in [directory(off: true), directory(networkOff: true)] {
      let resolved = try await resolve(report("BAD_CREDENTIALS"), in: off)
      XCTAssertEqual(resolved.delivery, .nothing)
      XCTAssertNil(resolved.signIn)
    }
  }

  func testQuietHoursHoldItUntilTheyEnd() async throws {
    let night = Share.Quiet(start: 22 * 60, end: 7 * 60, mentions: false, silent: false)
    let held = try await resolve(
      report("BAD_CREDENTIALS"), in: directory(quiet: night), at: "2026-12-01T23:30:00Z")
    XCTAssertEqual(held.delivery, .nothing)
    XCTAssertEqual(held.signIn?.delay, 7.5 * 3600)
    let morning = try await resolve(
      report("BAD_CREDENTIALS"), in: directory(quiet: night), at: "2026-12-01T06:59:30Z")
    XCTAssertEqual(morning.signIn?.delay, 30)
    let day = try await resolve(
      report("BAD_CREDENTIALS"), in: directory(quiet: night), at: "2026-12-01T12:00:00Z")
    XCTAssertEqual(day.delivery, .alert)
    XCTAssertNil(day.signIn?.delay)

    var silent = night
    silent.silent = true
    let listed = try await resolve(
      report("BAD_CREDENTIALS"), in: directory(quiet: silent), at: "2026-12-01T23:30:00Z")
    XCTAssertEqual(listed.delivery, .silent)
    XCTAssertNil(listed.signIn?.delay)
  }

  func testAPersonCannotPoseAsABridge() async throws {
    let resolved = try await resolve(report("BAD_CREDENTIALS", sender: "@them:example.org"))
    XCTAssertNil(resolved.signIn)
    XCTAssertEqual(resolved.presentation.body, "raw bridge text")
  }

  func testADirectoryFromAnOlderAppShowsTheMessageAsBefore() async throws {
    let resolved = try await resolve(report("BAD_CREDENTIALS"), in: directory(bots: false))
    XCTAssertNil(resolved.signIn)
    XCTAssertEqual(resolved.delivery, .alert)
  }

  /// The app reads the link back with a plus sign and an umlaut in it, and
  /// posts under the same id: `lost_sign_ins_test.dart` has the same values.
  func testTheLinkAndTheIdAreTheAppsOwn() throws {
    let bot = try XCTUnwrap(directory().bots?[Self.bot])
    let notice = try XCTUnwrap(
      PushSignIn(loginId: "+49 ü&x", account: nil, signIn: .lost).notice(bot))
    XCTAssertEqual(
      notice.link, "weft://bridges/signin?network=whatsapp&login=%2B49%20%C3%BC%26x")
    XCTAssertEqual(PushSignIn.stableId("whatsapp|1"), 1776145328)
    XCTAssertEqual(notice.userInfo["payload"] as? String, notice.link)
  }
}
