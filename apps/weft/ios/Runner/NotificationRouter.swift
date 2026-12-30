import Flutter
import UserNotifications
import background_downloader
import flutter_local_notifications

/// The one delegate of the notification centre: hands each notification to
/// whoever posted it.
///
/// iOS knows one delegate and asks it two things: how to show a notification
/// while Sennit is in front, and what to do with a tap. firebase_messaging
/// takes that place when nobody holds it, shows nothing and drops every tap
/// that is not its own, and on iOS nothing is: pushes come from APNs
/// directly. So this one is installed before any plugin runs.
/// firebase_messaging still puts itself in front, but passes everything on
/// to the delegate it found.
///
/// The plugins are asked directly rather than through `FlutterAppDelegate`,
/// which asks all of them at once: each would answer for the others'
/// notifications too, firebase_messaging with "do not show".
final class WeftNotificationRouter: NSObject, UNUserNotificationCenterDelegate {
  static let shared = WeftNotificationRouter()

  enum Owner: Hashable {
    /// Posted by `SmsChannel.swift`.
    case text
    /// Posted through flutter_local_notifications: messages, reminders and
    /// every other notice Dart makes.
    case local
    /// The progress of a model download, by background_downloader.
    case download
    /// A push. The app posts the message itself while it is in front, so
    /// iOS shows nothing then; a tap opens the chat of the room it names,
    /// and `PushActions.swift` takes its buttons.
    case push
  }

  /// What flutter_local_notifications looks for before it answers. It never
  /// calls back for a notification that misses one of them.
  private static let localKeys = [
    "NotificationId", "presentAlert", "presentSound", "presentBadge", "payload",
  ]
  private static let downloadCategories: Set<String> = [
    "running_with_pause", "running_without_pause", "paused", "complete", "error", "canceled",
  ]

  private struct WeakDelegate { weak var value: UNUserNotificationCenterDelegate? }
  private var plugins: [Owner: WeakDelegate] = [:]
  /// Taps that came before their plugin: one of them can start the app.
  private var waiting: [Owner: [(UNUserNotificationCenterDelegate) -> Void]] = [:]

  static func install() {
    UNUserNotificationCenter.current().delegate = shared
  }

  static func owner(of content: UNNotificationContent) -> Owner {
    let info = content.userInfo
    if info[SmsNotice.marker] != nil { return .text }
    if localKeys.allSatisfy({ info[$0] != nil }) { return .local }
    if info["task"] != nil, downloadCategories.contains(content.categoryIdentifier) {
      return .download
    }
    return .push
  }

  /// A plugin registered with the app; kept if it posts notifications.
  func attach(_ plugin: AnyObject) {
    let owner: Owner
    switch plugin {
    case is FlutterLocalNotificationsPlugin: owner = .local
    case is BDPlugin: owner = .download
    default: return
    }
    guard let delegate = plugin as? UNUserNotificationCenterDelegate else { return }
    plugins[owner] = WeakDelegate(value: delegate)
    waiting.removeValue(forKey: owner)?.forEach { $0(delegate) }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let owner = Self.owner(of: notification.request.content)
    if owner == .text { return done(WeftSmsNotifications.presentation(of: notification)) }
    if plugins[owner]?.value?.userNotificationCenter?(
      center, willPresent: notification, withCompletionHandler: done) == nil
    {
      done([])
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler done: @escaping () -> Void
  ) {
    let owner = Self.owner(of: response.notification.request.content)
    switch owner {
    case .push where response.actionIdentifier != UNNotificationDefaultActionIdentifier:
      WeftPushActions.shared.received(response, done: done)
    case .text, .push:
      WeftTaps.received(response)
      done()
    case .local, .download:
      let deliver = { (plugin: UNUserNotificationCenterDelegate) in
        if plugin.userNotificationCenter?(
          center, didReceive: response, withCompletionHandler: done) == nil
        {
          done()
        }
      }
      if let plugin = plugins[owner]?.value {
        deliver(plugin)
      } else {
        waiting[owner, default: []].append(deliver)
      }
    }
  }
}

/// The chat of a tapped text or push, or an opened link, for Dart to open.
/// No plugin posted these, so none tells Dart of the tap.
enum WeftTaps {
  /// `com.bostrot.weft/intents`, by which Android opens links: Dart asks once
  /// for the one that started the app, and is told of any later one. Nothing
  /// else on it is answered here, as if the channel were not there.
  private static var channel: FlutterMethodChannel?
  private static var asked = false
  private static var tapped: [String: String]?

  static func register(messenger: FlutterBinaryMessenger) {
    asked = false
    let channel = FlutterMethodChannel(
      name: "com.bostrot.weft/intents", binaryMessenger: messenger)
    channel.setMethodCallHandler { call, result in
      guard call.method == "getInitialIntent" else { return result(FlutterMethodNotImplemented) }
      asked = true
      guard let intent = tapped else { return result(FlutterMethodNotImplemented) }
      tapped = nil
      result(intent)
    }
    self.channel = channel
  }

  static func received(_ response: UNNotificationResponse) {
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier,
      let intent = intent(of: response.notification.request.content.userInfo)
    else { return }
    deliver(intent)
  }

  /// A link another app opened, such as "Message" in Phone or Contacts.
  static func opened(_ url: URL) {
    deliver(["type": "link", "url": url.absoluteString])
  }

  private static func deliver(_ intent: [String: String]) {
    if asked, let channel {
      channel.invokeMethod("onIntent", arguments: intent)
    } else {
      tapped = intent
    }
  }

  /// A push names its room, as the homeserver sent it; the service extension
  /// leaves that in place.
  private static func intent(of info: [AnyHashable: Any]) -> [String: String]? {
    if let link = info[SmsNotice.linkKey] as? String { return ["type": "link", "url": link] }
    if let roomId = info["room_id"] as? String, !roomId.isEmpty {
      return ["type": "push", "roomId": roomId]
    }
    return nil
  }
}

/// Takes the links Dart opens: `sms:`, which iOS gives to the app chosen for
/// text messages, and Sennit's own `weft:` from its widgets and reminders.
///
/// Asked before Flutter, which would push the link as a route: Sennit has no
/// such route, and the error it logs would carry the number. Its own handling
/// is off (`FlutterDeepLinkingEnabled`), so nobody else opens them.
final class WeftLinks: NSObject, FlutterSceneLifeCycleDelegate {
  /// Flutter keeps only a weak reference.
  private static let shared = WeftLinks()

  static func register(with registrar: FlutterPluginRegistrar) {
    registrar.addSceneDelegate(shared)
  }

  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    open(connectionOptions?.urlContexts ?? [])
  }

  func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) -> Bool {
    open(URLContexts)
  }

  static func takes(_ url: URL) -> Bool {
    ["sms", "weft"].contains(url.scheme?.lowercased())
  }

  private func open(_ contexts: Set<UIOpenURLContext>) -> Bool {
    guard let url = contexts.map(\.url).first(where: Self.takes)
    else { return false }
    WeftTaps.opened(url)
    return true
  }
}

/// Keeps one plugin from taking away another's notification buttons.
///
/// `setNotificationCategories` replaces everything registered before.
/// flutter_local_notifications registers Reply and the others at every
/// start, background_downloader its own with its first notification, and each
/// knows only of its own: after a model download Reply was gone until the
/// next start. So whatever is registered here is added to what there is; a
/// category of the same name is replaced.
enum WeftNotificationCategories {
  private static let lock = NSLock()
  private static var known: [String: UNNotificationCategory] = [:]
  private static var installed = false

  /// Before any plugin registers. Categories of an earlier run count too: a
  /// download can outlive the app, and so can its Cancel button.
  static func install() {
    guard !installed,
      let original = class_getInstanceMethod(
        UNUserNotificationCenter.self,
        #selector(UNUserNotificationCenter.setNotificationCategories(_:))),
      let merging = class_getInstanceMethod(
        UNUserNotificationCenter.self,
        #selector(UNUserNotificationCenter.weftSetMergedCategories(_:)))
    else { return }
    installed = true
    let center = UNUserNotificationCenter.current()
    center.getNotificationCategories { earlier in
      lock.lock()
      let registered = !known.isEmpty
      for category in earlier where known[category.identifier] == nil {
        known[category.identifier] = category
      }
      lock.unlock()
      // Somebody was faster than the answer.
      if registered { center.setNotificationCategories([]) }
    }
    method_exchangeImplementations(original, merging)
  }

  fileprivate static func adding(_ categories: Set<UNNotificationCategory>)
    -> Set<UNNotificationCategory>
  {
    lock.lock()
    defer { lock.unlock() }
    for category in categories { known[category.identifier] = category }
    return Set(known.values)
  }
}

extension UNUserNotificationCenter {
  /// Takes the place of `setNotificationCategories`; under this name is then
  /// iOS's own.
  @objc fileprivate dynamic func weftSetMergedCategories(
    _ categories: Set<UNNotificationCategory>
  ) {
    weftSetMergedCategories(WeftNotificationCategories.adding(categories))
  }
}
