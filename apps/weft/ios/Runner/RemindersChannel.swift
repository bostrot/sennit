import EventKit
import Foundation

#if canImport(FlutterMacOS)
  import AppKit
  import FlutterMacOS
#else
  import Flutter
  import UIKit
#endif

/// Apple Reminders for the to-do list: `com.bostrot.weft/reminders`.
///
/// Everything here is about the one list Dart names. EventKit gives an app
/// all lists or none, so the restriction is kept in this file: `lists`
/// answers names only, `reminders` reads with a predicate for that list, and
/// `write` checks of every reminder that it is still in it. What to change is
/// decided in Dart (`planReminders`); nothing is logged here, because an
/// EventKit error can quote a title.
///
/// One file for iOS and macOS, a member of both `Runner` targets, like
/// `TextRecognitionChannel.swift`.
final class WeftRemindersChannel {
  static let channelName = "com.bostrot.weft/reminders"
  private static var shared: WeftRemindersChannel?

  private let channel: FlutterMethodChannel
  /// Made on first use: a store of an app that never asked is a daemon
  /// connection for nothing.
  private lazy var store = makeStore()
  private var observer: NSObjectProtocol?

  static func register(with registrar: FlutterPluginRegistrar) {
    #if canImport(FlutterMacOS)
      let messenger = registrar.messenger
    #else
      let messenger = registrar.messenger()
    #endif
    shared = WeftRemindersChannel(
      channel: FlutterMethodChannel(name: channelName, binaryMessenger: messenger))
  }

  private init(channel: FlutterMethodChannel) {
    self.channel = channel
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(nil) }
      do {
        try self.handle(call, result)
      } catch {
        result(Self.failure(error))
      }
    }
  }

  private func makeStore() -> EKEventStore {
    let store = EKEventStore()
    observer = NotificationCenter.default.addObserver(
      forName: .EKEventStoreChanged, object: store, queue: .main
    ) { [weak self] _ in
      self?.channel.invokeMethod("changed", arguments: nil)
    }
    return store
  }

  /// The kind of error and its number, without its words.
  private static func failure(_ error: Error) -> FlutterError {
    let error = error as NSError
    return FlutterError(
      code: "reminders", message: "\(error.domain) \(error.code)", details: nil)
  }

  private func handle(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) throws {
    let arguments = call.arguments as? [String: Any] ?? [:]
    switch call.method {
    case "access":
      result(Self.access())
    case "requestAccess":
      requestAccess(result)
    case "openSettings":
      openSettings()
      result(nil)
    case "lists":
      result(
        store.calendars(for: .reminder)
          .filter(\.allowsContentModifications)
          .map(Self.map(list:)))
    case "createList":
      result(Self.map(list: try createList(arguments["title"] as? String ?? "")))
    case "reminders":
      reminders(in: arguments["list"] as? String ?? "", result)
    case "write":
      try write(
        arguments["changes"] as? [[String: Any]] ?? [],
        to: arguments["list"] as? String ?? "")
      result(nil)
    case "deleteListIfEmpty":
      deleteListIfEmpty(arguments["list"] as? String ?? "", result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: Access

  private static func access() -> String {
    let status = EKEventStore.authorizationStatus(for: .reminder)
    if #available(iOS 17.0, macOS 14.0, *), status == .fullAccess { return "full" }
    switch status {
    case .notDetermined: return "notAsked"
    // Before iOS 17 there is one kind of access, and it is full.
    case .authorized: return "full"
    default: return "denied"
    }
  }

  private func requestAccess(_ result: @escaping FlutterResult) {
    let done: (Bool, Error?) -> Void = { [weak self] _, _ in
      DispatchQueue.main.async {
        // A store from before the answer keeps showing nothing.
        self?.store.reset()
        result(Self.access())
      }
    }
    if #available(iOS 17.0, macOS 14.0, *) {
      store.requestFullAccessToReminders(completion: done)
    } else {
      store.requestAccess(to: .reminder, completion: done)
    }
  }

  private func openSettings() {
    #if canImport(FlutterMacOS)
      if let url = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")
      {
        NSWorkspace.shared.open(url)
      }
    #else
      if let url = URL(string: UIApplication.openSettingsURLString) {
        UIApplication.shared.open(url)
      }
    #endif
  }

  // MARK: Lists

  private static func map(list: EKCalendar) -> [String: Any?] {
    ["id": list.calendarIdentifier, "title": list.title, "account": list.source?.title]
  }

  /// The list [id], only while it takes reminders and can be changed.
  private func list(_ id: String) -> EKCalendar? {
    store.calendars(for: .reminder)
      .first { $0.calendarIdentifier == id && $0.allowsContentModifications }
  }

  /// A new list in the account new reminders go to, so it reaches the user's
  /// other devices whenever their reminders do; else in the first that takes
  /// one.
  private func createList(_ title: String) throws -> EKCalendar {
    let usual = store.defaultCalendarForNewReminders()?.source
    let others = store.sources
      .filter { $0.sourceType == .calDAV || $0.sourceType == .local }
      .sorted { $0.sourceType == .calDAV && $1.sourceType != .calDAV }
    var last: Error = EKError(.calendarHasNoSource)
    for source in [usual].compactMap({ $0 }) + others {
      let list = EKCalendar(for: .reminder, eventStore: store)
      list.title = title
      list.source = source
      do {
        try store.saveCalendar(list, commit: true)
        return list
      } catch {
        store.reset()
        last = error
      }
    }
    throw last
  }

  private func deleteListIfEmpty(_ id: String, _ result: @escaping FlutterResult) {
    guard let list = list(id) else { return result(nil) }
    store.fetchReminders(matching: store.predicateForReminders(in: [list])) { [weak self] found in
      let empty = found?.isEmpty ?? false
      DispatchQueue.main.async {
        guard let self, empty, let list = self.list(id) else { return result(nil) }
        do {
          try self.store.removeCalendar(list, commit: true)
          result(nil)
        } catch {
          result(Self.failure(error))
        }
      }
    }
  }

  // MARK: Reminders

  private func reminders(in id: String, _ result: @escaping FlutterResult) {
    // Nil says "no such list", which Dart must never take for an empty one.
    guard let list = list(id) else { return result(nil) }
    store.fetchReminders(matching: store.predicateForReminders(in: [list])) { found in
      guard let found else {
        DispatchQueue.main.async {
          result(FlutterError(code: "reminders", message: "fetch", details: nil))
        }
        return
      }
      let rows = found.map(Self.map(reminder:))
      DispatchQueue.main.async { result(rows) }
    }
  }

  private static func milliseconds(_ date: Date?) -> Int? {
    date.map { Int(($0.timeIntervalSince1970 * 1000).rounded(.down)) }
  }

  private static func map(reminder: EKReminder) -> [String: Any?] {
    let link = ownLink(reminder)
    return [
      "id": reminder.calendarItemIdentifier,
      "externalId": reminder.calendarItemExternalIdentifier,
      "title": reminder.title ?? "",
      "due": dueDay(reminder).map {
        String(format: "%04d-%02d-%02d", $0.year ?? 0, $0.month ?? 0, $0.day ?? 0)
      },
      "done": reminder.isCompleted,
      "doneAt": milliseconds(reminder.completionDate),
      "created": milliseconds(reminder.creationDate),
      "modified": milliseconds(reminder.lastModifiedDate),
      "link": link,
      "linkable": reminder.url == nil || isOwn(reminder.url),
      "repeating": reminder.hasRecurrenceRules,
      "priority": reminder.priority,
    ]
  }

  // MARK: The link

  private static let linkPrefix = "weft://todo/"

  private static func isOwn(_ url: URL?) -> Bool {
    url?.absoluteString.hasPrefix(linkPrefix) ?? false
  }

  /// Sennit's link, from the URL or else from the notes. Both hold it on a
  /// reminder Sennit made: Reminders shows only the notes, and a user may
  /// clear those. Nothing else of the notes leaves this function.
  private static func ownLink(_ reminder: EKReminder) -> String? {
    if isOwn(reminder.url) { return reminder.url?.absoluteString }
    guard let notes = reminder.notes,
      let found = notes.range(
        of: "weft://todo/[A-Za-z0-9%._~!*'()-]+", options: .regularExpression)
    else { return nil }
    return String(notes[found])
  }

  // MARK: The day

  private static let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .autoupdatingCurrent
    return calendar
  }()

  /// The day a reminder is due where the user is now.
  private static func dueDay(_ reminder: EKReminder) -> DateComponents? {
    guard let due = reminder.dueDateComponents else { return nil }
    if due.hour != nil, due.timeZone != nil, let date = date(of: due) {
      return calendar.dateComponents([.year, .month, .day], from: date)
    }
    guard due.year != nil, due.month != nil, due.day != nil else { return nil }
    return due
  }

  private static func date(of components: DateComponents) -> Date? {
    var gregorian = components.calendar ?? calendar
    gregorian.timeZone = components.timeZone ?? .autoupdatingCurrent
    return gregorian.date(from: components)
  }

  /// Moves [reminder] to [day] (`YYYY-MM-DD`), or takes its day away when
  /// that is empty. The time of day and the alarms the user set move along;
  /// Sennit adds no alarm of its own.
  private static func setDue(_ day: String, of reminder: EKReminder) {
    let parts = day.split(separator: "-").compactMap { Int($0) }
    let old = reminder.dueDateComponents
    let oldDay = dueDay(reminder)
    // A start left behind on a later day would make the reminder invalid.
    reminder.startDateComponents = nil
    guard parts.count == 3 else {
      reminder.dueDateComponents = nil
      for alarm in reminder.alarms ?? [] where alarm.structuredLocation == nil {
        reminder.removeAlarm(alarm)
      }
      return
    }
    var next = DateComponents()
    next.year = parts[0]
    next.month = parts[1]
    next.day = parts[2]
    guard let old, let oldDay,
      let from = calendar.date(
        from: DateComponents(year: oldDay.year, month: oldDay.month, day: oldDay.day)),
      let to = calendar.date(from: next),
      let days = calendar.dateComponents([.day], from: from, to: to).day
    else {
      reminder.dueDateComponents = next
      return
    }
    if old.hour != nil, let date = date(of: old) {
      var own = old.calendar ?? calendar
      own.timeZone = old.timeZone ?? .autoupdatingCurrent
      if let moved = own.date(byAdding: .day, value: days, to: date) {
        next = own.dateComponents([.year, .month, .day, .hour, .minute, .second], from: moved)
        next.timeZone = old.timeZone
      }
    }
    reminder.dueDateComponents = next
    for alarm in reminder.alarms ?? [] {
      guard let date = alarm.absoluteDate,
        let moved = calendar.date(byAdding: .day, value: days, to: date)
      else { continue }
      reminder.removeAlarm(alarm)
      reminder.addAlarm(EKAlarm(absoluteDate: moved))
    }
  }

  // MARK: Writing

  private func write(_ changes: [[String: Any]], to id: String) throws {
    guard let list = list(id) else { throw EKError(.noCalendar) }
    do {
      for change in changes {
        try apply(change, to: list)
      }
      try store.commit()
    } catch {
      // Drops what was not committed, so half a round is never saved later.
      store.reset()
      throw error
    }
  }

  private func apply(_ change: [String: Any], to list: EKCalendar) throws {
    let link = change["link"] as? String
    if change["op"] as? String == "create" {
      let reminder = EKReminder(eventStore: store)
      reminder.calendar = list
      reminder.title = change["title"] as? String ?? ""
      if let due = change["due"] as? String { Self.setDue(due, of: reminder) }
      if let priority = change["priority"] as? Int { reminder.priority = priority }
      reminder.url = link.flatMap(URL.init(string:))
      reminder.notes = link
      try store.save(reminder, commit: false)
      return
    }

    guard let id = change["id"] as? String,
      let reminder = store.calendarItem(withIdentifier: id) as? EKReminder,
      reminder.calendar?.calendarIdentifier == list.calendarIdentifier
    else { return }
    if change["op"] as? String == "delete" {
      try store.remove(reminder, commit: false)
      return
    }
    if let title = change["title"] as? String { reminder.title = title }
    if let due = change["due"] as? String { Self.setDue(due, of: reminder) }
    // Shown in Reminders and nothing more: no alarm comes with it.
    if let priority = change["priority"] as? Int { reminder.priority = priority }
    if let done = change["done"] as? Bool {
      if done {
        let at = (change["doneAt"] as? NSNumber)?.doubleValue
        reminder.completionDate = at.map { Date(timeIntervalSince1970: $0 / 1000) } ?? Date()
      } else {
        reminder.isCompleted = false
      }
    }
    if let link, reminder.url == nil || Self.isOwn(reminder.url) {
      reminder.url = URL(string: link)
    }
    try store.save(reminder, commit: false)
  }
}
