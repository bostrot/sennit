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
    _ info: [String: Any], action: String = UNNotificationDefaultActionIdentifier
  ) throws -> UNNotificationResponse {
    let response = try XCTUnwrap(UNNotificationResponse(coder: EmptyCoder(requiringSecureCoding: false)))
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

/// iOS makes notifications itself and offers no initializer but `NSCoding`'s.
private final class EmptyCoder: NSKeyedArchiver {
  override func decodeObject(forKey key: String) -> Any? { nil }
  override func decodeInt64(forKey key: String) -> Int64 { 0 }
  override func decodeBool(forKey key: String) -> Bool { false }
}
