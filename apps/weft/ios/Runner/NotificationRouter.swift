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
    /// iOS shows nothing then; a tap only opens Sennit.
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
    if owner == .text { return done(WeftSmsTaps.presentation(of: notification)) }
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
    case .text:
      WeftSmsTaps.received(response)
      done()
    case .push:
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
