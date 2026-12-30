import Foundation
import XCTest

@testable import NotificationCore

/// The notification for a text on iPhone, by the rules Android's
/// `SmsNotificationRulesTest.kt` is held to.
final class SmsNoticeTests: XCTestCase {
  let utc = TimeZone(identifier: "UTC")!
  let noon = ISO8601DateFormatter().date(from: "2026-12-23T12:00:00Z")!
  let number = "+4915550000001"

  func rules(_ json: String) throws -> SmsNotificationRules {
    try JSONDecoder().decode(SmsNotificationRules.self, from: Data(json.utf8))
  }

  func stored(_ body: String = "the secret", thread: String = "7", group: Bool = false)
    -> WeftSmsStore.Stored
  {
    WeftSmsStore.Stored(
      thread: WeftSmsStore.Thread(
        id: thread, key: number, addresses: group ? [number, "+4915550000002"] : [number]),
      row: ["id": "m1"], snippet: body, address: number)
  }

  func notice(
    _ rules: SmsNotificationRules?, _ stored: WeftSmsStore.Stored? = nil, open: Set<String> = []
  ) -> SmsNotice? {
    SmsNotice.of(
      stored ?? self.stored(), rules: rules, open: open, at: noon, in: utc, name: { _ in "Anna B" })
  }

  func testWithNothingWrittenATextNotifiesUnderItsNumber() throws {
    let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let shown = try XCTUnwrap(notice(SmsNotificationRules.load(missing)))
    XCTAssertEqual(shown.title, number)
    XCTAssertEqual(shown.body, "the secret")
    XCTAssertEqual(shown.link, "weft://chat/sms%3Athread%3A7")
    XCTAssertFalse(shown.silent)
  }

  func testTheTextIsNowhereWithPreviewsHidden() throws {
    let hidden = try rules(
      #"{"showPreviews":false,"hiddenPreview":"Neue Nachricht","threads":{"7":{"chat":"m-1","title":"Anna"}}}"#)
    let shown = try XCTUnwrap(notice(hidden))
    XCTAssertEqual(shown.body, "Neue Nachricht")
    XCTAssertEqual(shown.title, "Anna")
    XCTAssertEqual(shown.link, "weft://chat/m-1")
    XCTAssertFalse("\(shown) \(shown.userInfo)".contains("secret"))
  }

  /// Before the first unlock, or damaged: what the user hides is not known.
  func testWithSettingsThatCannotBeReadNothingIsShownOfIt() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data(#"{"showPreviews":false,"threads":{}}"#.utf8).write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
    XCTAssertNil(SmsNotificationRules.load(file))
    let shown = try XCTUnwrap(notice(SmsNotificationRules.load(file)))
    XCTAssertEqual(shown.id, SmsNotice.waitingId)
    XCTAssertFalse("\(shown)".contains("secret"))
    XCTAssertFalse("\(shown)".contains(number))

    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    try Data("not json".utf8).write(to: file)
    XCTAssertNil(SmsNotificationRules.load(file))
  }

  func testMutedChatsStayQuiet() throws {
    let later = Int(noon.timeIntervalSince1970 * 1000) + 1000
    for mute in [
      #""mute":{"muted":true,"mentions":true}"#, #""mute":{"until":\#(later),"mentions":true}"#,
      #""mute":{"off":true,"mentions":true}"#, #""quiet":true"#,
    ] {
      XCTAssertNil(notice(try rules(#"{"showPreviews":true,"threads":{"7":{\#(mute)}}}"#)), mute)
    }
    XCTAssertNil(notice(try rules(#"{"showPreviews":true,"off":true,"threads":{}}"#)))
    XCTAssertNil(
      SmsNotice.waiting(
        try rules(#"{"showPreviews":true,"off":true,"threads":{}}"#), at: noon, in: utc))
    // SMS switched off, and a number the app has not listed yet.
    let network = try rules(
      #"{"showPreviews":true,"mute":{"off":true,"mentions":true},"threads":{"7":{}}}"#)
    XCTAssertNotNil(notice(network))
    XCTAssertNil(notice(network, stored(thread: "8")))
    // The mute is over, and the user's name gets through one that is not.
    XCTAssertNotNil(
      notice(
        try rules(
          #"{"showPreviews":true,"threads":{"7":{"mute":{"until":\#(later - 2000),"mentions":true}}}}"#)))
    let named = try rules(
      #"{"showPreviews":true,"names":["Alex"],"threads":{"7":{"mute":{"muted":true,"mentions":true}}}}"#)
    XCTAssertNotNil(notice(named, stored("is ALEX there?")))
    XCTAssertNil(notice(named, stored("Alexandria")))
  }

  func testTheChatInFrontStaysQuietAndAnyOtherDoesNot() throws {
    let merged = try rules(#"{"showPreviews":true,"threads":{"7":{"chat":"m-1"}}}"#)
    XCTAssertNil(notice(merged, open: ["m-1"]))
    let shown = try XCTUnwrap(notice(merged, open: ["m-2"]))
    XCTAssertEqual(shown.userInfo, ["smsNotice": "1", "smsLink": "weft://chat/m-1", "smsThreadId": "7"])
  }

  /// The cases the running app, the extension and Android are held to.
  func testQuietHoursFollowTheSharedCases() throws {
    for item in try PushQuietTests().cases() {
      var all = SmsNotificationRules()
      all.off = item.off
      all.quiet = item.quiet
      all.names = ["Mia"]
      all.threads["7"] = SmsNotificationRules.Thread(
        bypassQuiet: item.bypassQuiet,
        mute: item.muted == true ? .init(muted: true, mentions: true) : nil)
      XCTAssertEqual(
        all.delivery(
          "7", body: item.mentioned ? "Mia, can you look?" : "done",
          at: try XCTUnwrap(ISO8601DateFormatter().date(from: item.at)),
          in: try XCTUnwrap(TimeZone(identifier: item.zone))),
        try XCTUnwrap(item.delivery), item.name)
    }
  }

  func testNamesSoundsAndGroups() throws {
    var all = try rules(#"{"showPreviews":true,"threads":{}}"#)
    XCTAssertEqual(notice(all)?.title, number)
    all.contactNames = true
    XCTAssertEqual(notice(all)?.title, "Anna B")
    all = try rules(
      #"{"showPreviews":true,"contactNames":true,"sound":{"uri":"content://x/a.wav"},"threads":{"7":{"title":"Trip","group":true,"silent":true}}}"#)
    let group = try XCTUnwrap(notice(all, stored(group: true)))
    XCTAssertEqual(group.title, "Trip")
    XCTAssertEqual(group.subtitle, "Anna B")
    XCTAssertTrue(group.silent)
    XCTAssertNil(group.sound)
    XCTAssertEqual(notice(all, stored(thread: "8"))?.sound, "a.wav")
  }
}
