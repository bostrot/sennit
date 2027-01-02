import Flutter
import UserNotifications
import XCTest
import flutter_local_notifications

@testable import Runner

/// Who hears of a notification, asked the way iOS asks: through the
/// notification centre's delegate, in the running app with all its plugins.
///
/// Not run by CI, which has no iPhone simulator. After a simulator build, in
/// `ios/` (the two definitions are patrol's, whose test bundle the scheme
/// builds along):
///
/// ```sh
/// xcodebuild test -workspace Runner.xcworkspace -scheme Runner \
///   -only-testing:RunnerTests -destination 'platform=iOS Simulator,name=iPhone 17' \
///   GCC_PREPROCESSOR_DEFINITIONS='$(inherited) CLEAR_PERMISSIONS=0 FULL_ISOLATION=0'
/// ```
final class NotificationRouterTests: XCTestCase {
  private let center = UNUserNotificationCenter.current()

  private func delegate() throws -> UNUserNotificationCenterDelegate {
    try XCTUnwrap(center.delegate)
  }

  /// As flutter_local_notifications marks what it posts.
  private let local: [String: Any] = [
    "NotificationId": 7, "payload": "weft://chat/a", "presentAlert": true, "presentSound": true,
    "presentBadge": true, "presentBanner": true, "presentList": true,
  ]
  private let text = ["smsNotice": "1", "smsLink": "weft://chat/a", "smsThreadId": "7"]
  private let push = ["room_id": "!a:example.org", "event_id": "$a"]

  private func shownInFront(_ info: [String: Any], category: String = "") throws
    -> UNNotificationPresentationOptions
  {
    let answered = expectation(description: "answered")
    var options: UNNotificationPresentationOptions = []
    try delegate().userNotificationCenter?(
      center, willPresent: notification(info, category: category)
    ) {
      options = $0
      answered.fulfill()
    }
    wait(for: [answered], timeout: 5)
    return options
  }

  func testALocalNotificationShowsInFront() throws {
    XCTAssertEqual(try shownInFront(local), [.banner, .list, .sound, .badge])
  }

  func testALocalNotificationThatStaysQuietInFrontDoes() throws {
    let quiet = local.merging(["presentBanner": false, "presentSound": false]) { $1 }
    XCTAssertEqual(try shownInFront(quiet), [.list, .badge])
  }

  func testATextShowsInFrontAndAPushDoesNot() throws {
    XCTAssertEqual(try shownInFront(text), [.list])
    XCTAssertEqual(try shownInFront(push), [])
  }

  func testADownloadIsListedInFront() throws {
    XCTAssertEqual(try shownInFront(["task": "{}"], category: "complete"), [.list])
  }

  func testTapsAndButtonsReachThePluginThatPosted() throws {
    let plugin = PluginSpy()
    WeftNotificationRouter.shared.attach(plugin)
    for action in [UNNotificationDefaultActionIdentifier, "reply"] {
      let done = expectation(description: action)
      try delegate().userNotificationCenter?(center, didReceive: response(local, action: action)) {
        done.fulfill()
      }
      wait(for: [done], timeout: 5)
    }
    XCTAssertEqual(plugin.actions, [UNNotificationDefaultActionIdentifier, "reply"])

    for other in [text, push] {
      let done = expectation(description: "done")
      try delegate().userNotificationCenter?(center, didReceive: response(other)) { done.fulfill() }
      wait(for: [done], timeout: 5)
    }
    XCTAssertEqual(plugin.actions.count, 2)
  }

  /// The tap that starts the app can come before the plugins do.
  func testATapWaitsForItsPlugin() throws {
    let router = WeftNotificationRouter()
    var done = 0
    router.userNotificationCenter(center, didReceive: try response(local)) { done += 1 }
    XCTAssertEqual(done, 0)
    let plugin = PluginSpy()
    router.attach(plugin)
    XCTAssertEqual(plugin.actions.count, 1)
    XCTAssertEqual(done, 1)
    router.attach(plugin)
    XCTAssertEqual(plugin.actions.count, 1)
  }

  /// Asked for once by Dart when it is a tap that starts the app, told of
  /// later ones.
  func testATapOnAPushOpensItsChat() throws {
    let dart = DartSpy()
    WeftTaps.register(messenger: dart)
    func tap(_ info: [String: Any], action: String = UNNotificationDefaultActionIdentifier) throws {
      let done = expectation(description: "done")
      try delegate().userNotificationCenter?(center, didReceive: response(info, action: action)) {
        done.fulfill()
      }
      wait(for: [done], timeout: 5)
    }
    try tap(push)
    XCTAssertEqual(dart.told.count, 0)
    XCTAssertEqual(dart.ask("getInitialIntent"), ["type": "push", "roomId": "!a:example.org"])
    XCTAssertNil(dart.ask("getInitialIntent"))

    try tap(push)
    try tap(text)
    // Neither names a chat to open.
    try tap(["event_id": "$a"])
    try tap(["room_id": ""])
    try tap(push, action: UNNotificationDismissActionIdentifier)
    XCTAssertEqual(
      dart.told,
      [["type": "push", "roomId": "!a:example.org"], ["type": "link", "url": "weft://chat/a"]])
  }

  /// A row of the chat widget, the link in a reminder, "Message" in Contacts.
  func testOwnLinksAndTextLinksAreForDart() throws {
    for (link, taken) in [
      ("weft://chat/a", true), ("WEFT://models", true), ("sms:+15550100", true),
      ("https://example.org/", false),
    ] {
      XCTAssertEqual(WeftLinks.takes(try XCTUnwrap(URL(string: link))), taken, link)
    }
  }

  /// The buttons of a push, with a folder of their own in place of the app's.
  private func withPushActions(_ body: (WeftPushActions, URL) throws -> Void) rethrows {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let app = WeftPushActions.shared
    let actions = WeftPushActions(folder: folder)
    WeftPushActions.shared = actions
    defer {
      actions.clear()
      WeftPushActions.shared = app
    }
    try body(actions, folder)
  }

  private func notices() -> [UNNotificationRequest] {
    let asked = expectation(description: "asked")
    var found: [UNNotificationRequest] = []
    center.getPendingNotificationRequests { requests in
      found = requests.filter { $0.identifier.hasPrefix(WeftPushActions.noticePrefix) }
      asked.fulfill()
    }
    wait(for: [asked], timeout: 5)
    return found
  }

  func testAReplyOnAPushIsKeptUntilDartIsDone() throws {
    try withPushActions { actions, folder in
      let dart = DartSpy()
      actions.register(messenger: dart)
      var keptWhenTold: [WeftPushActions.Press] = []
      dart.onCall = { method in
        if method == "pressed" { keptWhenTold = actions.pending() }
      }
      var done = 0
      try delegate().userNotificationCenter?(
        center, didReceive: response(push, action: "weft.reply", text: "on my way")
      ) { done += 1 }

      let press = try XCTUnwrap(keptWhenTold.first)
      XCTAssertEqual(press.action, "weft.reply")
      XCTAssertEqual(press.roomId, "!a:example.org")
      XCTAssertEqual(press.eventId, "$a")
      XCTAssertEqual(press.text, "on my way")
      XCTAssertEqual(done, 0, "iOS may stop the app once this is called")

      // The app was stopped: the next start finds the same.
      XCTAssertEqual(WeftPushActions(folder: folder).pending(), [press])
      let backup = try folder.resourceValues(forKeys: [.isExcludedFromBackupKey])
      XCTAssertEqual(backup.isExcludedFromBackup, true)

      // Until it is sent iOS has a notice to show, which names nobody.
      let notice = try XCTUnwrap(notices().first?.content)
      XCTAssertFalse(notice.title.isEmpty)
      XCTAssertFalse((notice.title + notice.body).contains("on my way"))

      XCTAssertEqual((dart.call("pending") as? [[String: Any]])?.first?["text"] as? String, "on my way")
      dart.call("settled", ["id": press.id, "sent": true])
      XCTAssertEqual(actions.pending(), [])
      XCTAssertEqual(done, 1)
      XCTAssertEqual(notices().count, 0)
    }
  }

  func testAReplyThatIsNotOutKeepsItsNotice() throws {
    try withPushActions { actions, _ in
      let dart = DartSpy()
      actions.register(messenger: dart)
      try delegate().userNotificationCenter?(
        center, didReceive: response(push, action: "weft.reply", text: "on my way")) {}
      dart.call("settled", ["id": try XCTUnwrap(actions.pending().first).id, "sent": false])
      XCTAssertEqual(actions.pending(), [])
      XCTAssertEqual(notices().count, 1)
      // Signing out takes it along.
      dart.call("clear")
      let gone = expectation(
        for: NSPredicate { [self] _, _ in notices().isEmpty }, evaluatedWith: nil)
      wait(for: [gone], timeout: 5)
    }
  }

  func testWhenTheTimeIsUpThePressStays() throws {
    try withPushActions { actions, _ in
      actions.backgroundTime = 0.2
      let done = expectation(description: "done")
      try delegate().userNotificationCenter?(
        center, didReceive: response(push, action: "weft.mark_read")
      ) { done.fulfill() }
      wait(for: [done], timeout: 5)
      XCTAssertEqual(actions.pending().map(\.action), ["weft.mark_read"])
      XCTAssertEqual(notices().count, 0, "only a reply can be lost")
    }
  }

  func testPressesAreKeptInOrderAndOnlySennitsOwn() throws {
    try withPushActions { actions, _ in
      for action in ["weft.reply", "weft.mark_read", UNNotificationDismissActionIdentifier, "other"] {
        try delegate().userNotificationCenter?(
          center, didReceive: response(push, action: action, text: "a")) {}
        Thread.sleep(forTimeInterval: 0.01)
      }
      XCTAssertEqual(actions.pending().map(\.action), ["weft.reply", "weft.mark_read"])
    }
  }

  /// A plugin that registers its buttons leaves everybody else's alone.
  func testRegisteringCategoriesKeepsTheOthers() async {
    func category(_ id: String, _ button: String) -> UNNotificationCategory {
      let action = UNNotificationAction(identifier: button, title: button)
      return UNNotificationCategory(identifier: id, actions: [action], intentIdentifiers: [])
    }
    func buttons(_ id: String) async -> [String]? {
      await center.notificationCategories().first { $0.identifier == id }?.actions.map(\.identifier)
    }
    center.setNotificationCategories([category("test.a", "one")])
    center.setNotificationCategories([category("test.b", "two")])
    var a = await buttons("test.a")
    let b = await buttons("test.b")
    XCTAssertEqual(a, ["one"])
    XCTAssertEqual(b, ["two"])
    // Registered again, the newer one counts.
    center.setNotificationCategories([category("test.a", "three")])
    a = await buttons("test.a")
    XCTAssertEqual(a, ["three"])
  }

  func testOwners() {
    func owner(_ info: [String: Any], _ category: String = "") -> WeftNotificationRouter.Owner {
      WeftNotificationRouter.owner(of: content(info, category: category))
    }
    XCTAssertEqual(owner(local, "weft.message"), .local)
    XCTAssertEqual(owner(text), .text)
    XCTAssertEqual(owner(push, "weft.message"), .push)
    XCTAssertEqual(owner(["task": "{}"], "running_with_pause"), .download)
    XCTAssertEqual(owner(["task": "{}"]), .push)
    // The plugin would never answer for it.
    XCTAssertEqual(owner(local.filter { $0.key != "payload" }), .push)
  }

  // MARK: Notifications iOS would hand over

  private func content(_ info: [String: Any], category: String) -> UNNotificationContent {
    let content = UNMutableNotificationContent()
    content.userInfo = info
    content.categoryIdentifier = category
    return content
  }

  private func notification(_ info: [String: Any], category: String = "") throws -> UNNotification {
    let notification = try XCTUnwrap(UNNotification(coder: EmptyCoder(requiringSecureCoding: false)))
    let request = UNNotificationRequest(
      identifier: "7", content: content(info, category: category), trigger: nil)
    notification.setValue(request, forKey: "request")
    return notification
  }

  private func response(
    _ info: [String: Any], action: String = UNNotificationDefaultActionIdentifier,
    text: String? = nil
  ) throws -> UNNotificationResponse {
    let coder = EmptyCoder(requiringSecureCoding: false)
    let response = try XCTUnwrap(
      text == nil
        ? UNNotificationResponse(coder: coder) : UNTextInputNotificationResponse(coder: coder))
    if let text { response.setValue(text, forKey: "userText") }
    response.setValue(try notification(info), forKey: "notification")
    response.setValue(action, forKey: "actionIdentifier")
    return response
  }
}

private final class PluginSpy: FlutterLocalNotificationsPlugin {
  var actions: [String] = []

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler done: @escaping () -> Void
  ) {
    actions.append(response.actionIdentifier)
    done()
  }
}

/// Dart's end of the method channel.
private final class DartSpy: NSObject, FlutterBinaryMessenger {
  private var handler: FlutterBinaryMessageHandler?
  private(set) var told: [[String: String]] = []
  var onCall: (String) -> Void = { _ in }

  @discardableResult
  func call(_ method: String, _ arguments: Any? = nil) -> Any? {
    let codec = FlutterStandardMethodCodec.sharedInstance()
    var answer: Any?
    handler?(codec.encode(FlutterMethodCall(methodName: method, arguments: arguments))) { reply in
      answer = reply.flatMap { codec.decodeEnvelope($0) }
    }
    return answer
  }

  func ask(_ method: String) -> [String: String]? {
    call(method) as? [String: String]
  }

  func send(onChannel channel: String, message: Data?) {
    let call = message.map { FlutterStandardMethodCodec.sharedInstance().decodeMethodCall($0) }
    if let call { onCall(call.method) }
    if let intent = call?.arguments as? [String: String] { told.append(intent) }
  }
  func send(onChannel channel: String, message: Data?, binaryReply: FlutterBinaryReply?) {
    send(onChannel: channel, message: message)
  }
  func setMessageHandlerOnChannel(
    _ channel: String, binaryMessageHandler handler: FlutterBinaryMessageHandler?
  ) -> FlutterBinaryMessengerConnection {
    self.handler = handler
    return 0
  }
  func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {}
}

/// iOS makes notifications itself and offers no initializer but `NSCoding`'s.
private final class EmptyCoder: NSKeyedArchiver {
  override func decodeObject(forKey key: String) -> Any? { nil }
  override func decodeInt64(forKey key: String) -> Int64 { 0 }
  override func decodeBool(forKey key: String) -> Bool { false }
}
