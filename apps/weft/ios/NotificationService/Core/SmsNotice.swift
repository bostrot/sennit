import Foundation

/// What the user's notification settings say about texts, as Dart wrote them:
/// `smsNotificationRules` in `sms_notification_rules.dart`, which Android's
/// `SmsNotificationRules.kt` reads too. Decided by the same rules as a push
/// (`PushMute`, `PushQuiet`).
struct SmsNotificationRules: Decodable, Equatable {
  struct Sound: Decodable, Equatable {
    var uri: String
  }

  struct Thread: Decodable, Equatable {
    var chat: String?
    var title: String?
    var group: Bool?
    /// Archived, and kept there.
    var quiet: Bool?
    var bypassQuiet: Bool?
    var silent: Bool?
    var mute: WeftNotificationShare.Mute?
    var sound: Sound?
  }

  var showPreviews = true
  /// "New message", in the app's language.
  var hiddenPreview: String?
  var contactNames: Bool?
  var off: Bool?
  var quiet: WeftNotificationShare.Quiet?
  /// For a number Sennit has not listed yet, like [sound].
  var mute: WeftNotificationShare.Mute?
  var sound: Sound?
  var threads: [String: Thread] = [:]
  var names: [String]?

  static let fileName = "rules.json"

  /// The rules in [file]. Never written means notify, as on Android. Written
  /// but not readable now (before the first unlock, damaged) is nil: what the
  /// user hides is not known, so nothing may be shown but that a text came.
  static func load(_ file: URL?) -> SmsNotificationRules? {
    guard let file else { return nil }
    do {
      return try JSONDecoder().decode(Self.self, from: Data(contentsOf: file))
    } catch CocoaError.fileReadNoSuchFile {
      return Self()
    } catch {
      return nil
    }
  }

  func delivery(_ threadId: String, body: String, at now: Date, in zone: TimeZone) -> PushDelivery {
    if off == true { return .nothing }
    let thread = threads[threadId]
    if thread?.quiet == true { return .nothing }
    let mentioned = PushMute.names(names ?? [], in: body)
    if let mute = thread == nil ? mute : thread?.mute,
      PushMute.silences(mute, at: now, mentioned: mentioned)
    {
      return .nothing
    }
    if let quiet, thread?.bypassQuiet != true, !(mentioned && quiet.mentions),
      PushQuiet.isActive(quiet, at: now, in: zone)
    {
      return quiet.silent ? .silent : .nothing
    }
    return thread?.silent == true ? .silent : .alert
  }
}

/// The notification for a received text, before it is a
/// `UNNotificationContent`.
struct SmsNotice: Equatable {
  /// The notification's id while a text waits for the first unlock.
  static let waitingId = "sms-waiting"

  var id: String
  /// The chat a tap opens; nil opens the app.
  var chat: String?
  var threadId: String?
  var title: String
  /// The sender, in a group.
  var subtitle = ""
  var body: String
  var silent: Bool
  /// A file in `Library/Sounds`; nil plays the default.
  var sound: String?

  /// The notice for [stored], or nil when none is wanted: muted, quiet hours,
  /// or the chat is [open] in front of the user.
  static func of(
    _ stored: WeftSmsStore.Stored, rules: SmsNotificationRules?, open: Set<String>,
    at now: Date, in zone: TimeZone, name: (String) -> String?
  ) -> SmsNotice? {
    guard let rules else { return waiting(nil, at: now, in: zone) }
    let thread = stored.thread
    let known = rules.threads[thread.id]
    let chat = known?.chat ?? "sms:thread:\(thread.id)"
    if open.contains(chat) { return nil }
    let delivery = rules.delivery(thread.id, body: stored.snippet, at: now, in: zone)
    if delivery == .nothing { return nil }

    let group = known?.group ?? (thread.addresses.count > 1)
    let sender = (rules.contactNames == true ? name(stored.address) : nil) ?? stored.address
    let title = known?.title ?? sender
    return SmsNotice(
      id: "sms-\(stored.row["id"] as? String ?? UUID().uuidString)",
      chat: chat, threadId: thread.id, title: title.isEmpty ? "SMS" : title,
      subtitle: group && sender != title ? sender : "",
      body: rules.showPreviews ? stored.snippet : rules.hiddenPreview ?? "SMS",
      silent: delivery == .silent,
      sound: (known == nil ? rules.sound : known?.sound)
        .flatMap { $0.uri.split(separator: "/").last.map(String.init) })
  }

  /// That a text came, and nothing about it: its thread, or the settings,
  /// cannot be read yet. One at a time; the real ones replace it.
  static func waiting(_ rules: SmsNotificationRules?, at now: Date, in zone: TimeZone)
    -> SmsNotice?
  {
    let delivery = rules?.delivery("", body: "", at: now, in: zone) ?? .alert
    if delivery == .nothing { return nil }
    return SmsNotice(
      id: waitingId, chat: nil, threadId: nil, title: "Sennit",
      body: rules?.hiddenPreview ?? "SMS", silent: delivery == .silent)
  }

  var link: String? {
    guard let chat else { return nil }
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-_.~")
    return chat.addingPercentEncoding(withAllowedCharacters: allowed).map { "weft://chat/\($0)" }
  }

  /// In every one of these, and in no other notification.
  static let marker = "smsNotice"
  static let linkKey = "smsLink"

  /// What `SmsChannel.swift` knows it by again: on a tap, and to clear it.
  var userInfo: [String: String] {
    var info = [Self.marker: "1"]
    info[Self.linkKey] = link
    info["smsThreadId"] = threadId
    return info
  }
}

/// Takes a received message in: stored first, then announced, all of it
/// inside one background task that ends when both are done.
struct SmsReceiver {
  var store: WeftSmsStore
  /// Starts a background task and answers how to end it.
  var begin: () -> (() -> Void)
  /// Tells the user and Dart about messages in their threads.
  var announce: ([WeftSmsStore.Stored], @escaping () -> Void) -> Void
  /// Tells the user that a text came which cannot be placed yet.
  var announceWaiting: (@escaping () -> Void) -> Void

  /// Answers when the message is stored, so the next one is not asked for
  /// before this one is safe.
  func receive(_ incoming: IncomingText) async {
    let end = begin()
    await withCheckedContinuation { (stored: CheckedContinuation<Void, Never>) in
      store.addIncoming(incoming) { receipt in
        stored.resume()
        switch receipt {
        case .stored(let own, let earlier): announce(earlier + [own], end)
        case .waiting: announceWaiting(end)
        }
      }
    }
  }

  /// Joins what waited, after the unlock or on a start.
  func retry() {
    let end = begin()
    store.retry { stored in stored.isEmpty ? end() : announce(stored, end) }
  }
}
