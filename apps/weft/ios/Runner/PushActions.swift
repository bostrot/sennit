import Flutter
import UIKit
import UserNotifications

/// The buttons on a push: Reply, Mark as read, Mute and the reminders.
///
/// A push was posted by no plugin, so no plugin tells Dart of its buttons.
/// The press is written to disk before anything else, because iOS can stop a
/// closed app seconds later, and it stays there until Dart says it is done
/// (`lib/services/notifications/push_actions.dart`). What is left is done at
/// the next start.
///
/// Together with a reply goes a notification that it is not sent yet, due
/// after the time iOS gives. Sending takes it back; if the app does not get
/// that far, iOS shows it without the app.
final class WeftPushActions {
  static var shared = WeftPushActions()

  /// A press. The name of its file is its time and id, so the files sort
  /// oldest first.
  struct Press: Codable, Equatable {
    let id: String
    let action: String
    let roomId: String
    let eventId: String
    let text: String
    /// Milliseconds since 1970.
    let at: Int64

    var fileName: String { String(format: "%015lld-%@.json", at, id) }
  }

  static let channelName = "com.bostrot.weft/push_actions"
  static let noticePrefix = "weft.unsent."
  /// iOS gives about 30 seconds; the notice comes after them.
  static let noticeDelay: TimeInterval = 45
  var backgroundTime: TimeInterval = 27

  private let folder: URL
  /// What could not be written, a full disk: done from memory at least.
  private var unwritten: [Press] = []
  /// iOS waits for these, by the press they are of.
  private var holds: [String: () -> Void] = [:]
  private var channel: FlutterMethodChannel?
  private var background: UIBackgroundTaskIdentifier = .invalid

  init(folder: URL? = nil) {
    self.folder =
      folder
      ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("push-actions", isDirectory: true)
  }

  func register(messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: Self.channelName, binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      let arguments = call.arguments as? [String: Any] ?? [:]
      switch call.method {
      case "pending":
        result(
          self.pending().map {
            [
              "id": $0.id, "action": $0.action, "roomId": $0.roomId, "eventId": $0.eventId,
              "text": $0.text, "at": $0.at,
            ] as [String: Any]
          })
      case "settled":
        if let id = arguments["id"] as? String {
          self.settle(id, sent: arguments["sent"] as? Bool ?? true)
        }
        result(nil)
      case "clear":
        self.clear()
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }
    self.channel = channel
    // The app is open: the chats themselves say what is unsent.
    NotificationCenter.default.addObserver(
      self, selector: #selector(removeShownNotices),
      name: UIApplication.didBecomeActiveNotification, object: nil)
  }

  /// Takes [response] if it is one of Sennit's buttons. [done] is called when
  /// it is settled, or when the time is up.
  func received(_ response: UNNotificationResponse, done: @escaping () -> Void) {
    let info = response.notification.request.content.userInfo
    guard response.actionIdentifier.hasPrefix("weft."),
      let roomId = info["room_id"] as? String, !roomId.isEmpty
    else { return done() }
    let text = (response as? UNTextInputNotificationResponse)?.userText ?? ""
    let press = Press(
      id: UUID().uuidString.lowercased(), action: response.actionIdentifier, roomId: roomId,
      eventId: info["event_id"] as? String ?? "", text: text,
      at: Int64(Date().timeIntervalSince1970 * 1000))
    keep(press)
    if !text.isEmpty { scheduleNotice(for: press) }
    hold(press.id, done)
    // Nobody hears this while Dart is starting; it then asks for what is
    // pending.
    channel?.invokeMethod("pressed", arguments: nil)
  }

  // MARK: Kept

  func keep(_ press: Press) {
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      // Restored on another phone it would be sent a second time.
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      var folder = self.folder
      try? folder.setResourceValues(values)
      // Readable on the lock screen, which is where people press it.
      try JSONEncoder().encode(press).write(
        to: folder.appendingPathComponent(press.fileName),
        options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    } catch {
      NSLog("weft: a push button could not be written down: \((error as NSError).code)")
      unwritten.append(press)
    }
  }

  func pending() -> [Press] {
    let files =
      (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))
      ?? []
    let written = files.filter { $0.pathExtension == "json" }.compactMap {
      (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(Press.self, from: $0) }
    }
    return (written + unwritten).sorted { $0.fileName < $1.fileName }
  }

  func settle(_ id: String, sent: Bool) {
    for press in pending() where press.id == id {
      try? FileManager.default.removeItem(at: folder.appendingPathComponent(press.fileName))
    }
    unwritten.removeAll { $0.id == id }
    if sent { removeNotices([Self.noticePrefix + id]) }
    release(id)
  }

  func clear() {
    let all = pending()
    try? FileManager.default.removeItem(at: folder)
    unwritten = []
    removeNotices(all.map { Self.noticePrefix + $0.id })
    // Those of replies that are in the send queue by now, too.
    let center = UNUserNotificationCenter.current()
    center.getPendingNotificationRequests { [weak self] waiting in
      self?.removeNotices(waiting.map(\.identifier).filter { $0.hasPrefix(Self.noticePrefix) })
    }
    removeShownNotices()
    Array(holds.keys).forEach(release)
  }

  // MARK: Time in background

  private func hold(_ id: String, _ done: @escaping () -> Void) {
    holds[id] = done
    if background == .invalid {
      background = UIApplication.shared.beginBackgroundTask(withName: "weft.push-action") {
        [weak self] in self?.releaseAll()
      }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + backgroundTime) { [weak self] in
      self?.release(id)
    }
  }

  private func release(_ id: String) {
    holds.removeValue(forKey: id)?()
    if holds.isEmpty, background != .invalid {
      UIApplication.shared.endBackgroundTask(background)
      background = .invalid
    }
  }

  private func releaseAll() { Array(holds.keys).forEach(release) }

  // MARK: "Not sent yet"

  /// Says neither to whom nor what: a notification is read by whoever picks
  /// up the phone. A tap opens the chat, as on the push itself.
  private func scheduleNotice(for press: Press) {
    let content = UNMutableNotificationContent()
    content.title = Self.words("SennitReplyNotSentTitle")
    content.body = Self.words("SennitReplyNotSentBody")
    content.sound = .default
    content.userInfo = ["room_id": press.roomId]
    UNUserNotificationCenter.current().add(
      UNNotificationRequest(
        identifier: Self.noticePrefix + press.id, content: content,
        trigger: UNTimeIntervalNotificationTrigger(
          timeInterval: Self.noticeDelay, repeats: false)))
  }

  private static func words(_ key: String) -> String {
    Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
  }

  private func removeNotices(_ identifiers: [String]) {
    let center = UNUserNotificationCenter.current()
    center.removePendingNotificationRequests(withIdentifiers: identifiers)
    center.removeDeliveredNotifications(withIdentifiers: identifiers)
  }

  @objc private func removeShownNotices() {
    let center = UNUserNotificationCenter.current()
    center.getDeliveredNotifications { delivered in
      center.removeDeliveredNotifications(
        withIdentifiers: delivered.map(\.request.identifier).filter {
          $0.hasPrefix(Self.noticePrefix)
        })
    }
  }
}
