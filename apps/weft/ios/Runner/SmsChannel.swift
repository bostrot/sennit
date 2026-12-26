import Contacts
import Flutter
import Foundation
import UIKit
import UniformTypeIdentifiers
import UserNotifications

#if canImport(TelephonyMessagingKit)
  import TelephonyMessagingKit
#endif

/// `com.bostrot.weft/sms` on iPhone: SMS, MMS and RCS through
/// TelephonyMessagingKit, when the user picked Sennit as the default carrier
/// messaging app (iOS 26 or later, in the EU).
///
/// The same channel, the same methods and the same maps as Android's
/// `SmsBridge.kt`, so `SmsPlatform` and `SmsChatRepository` in Dart do not know
/// which phone they run on.
///
/// The one difference is where messages live. Android has a system message
/// store the default app writes into; iOS has none. TelephonyMessagingKit hands
/// each message over once, so the app has to keep it, and it keeps it here, in
/// `WeftSmsStore` (`SmsStore.swift`): files in the app's own container, on this iPhone only. Not
/// sent to any server, bridge or AI, and left out of iCloud and device
/// backups.
///
/// Incoming messages can wake the app in the background with no Flutter
/// engine. [start] therefore runs from `didFinishLaunching`, stores what
/// arrives and posts the notification itself; Dart reads the store whenever it
/// is running. Debug logs carry error codes only, never a number or a text.
///
/// Where Sennit is not the default carrier messaging app (iOS below 26, an
/// iPad, outside the EU, another app chosen) nothing here listens, asks for
/// anything or posts anything.
enum WeftSms {
  static let channelName = "com.bostrot.weft/sms"

  /// Past this many events queued for Dart the oldest are dropped. The store,
  /// not this queue, is the record, as on Android.
  private static let maxPending = 100

  private static var channel: FlutterMethodChannel?
  private static var pending: [[String: Any]] = []

  /// Whether this iPhone can carry SMS through Sennit at all: iOS 26 or later
  /// on an iPhone. Whether the user chose Sennit is [isDefault].
  static var isSupported: Bool {
    #if canImport(TelephonyMessagingKit)
      if #available(iOS 26.0, *) {
        return UIDevice.current.userInterfaceIdiom == .phone
      }
    #endif
    return false
  }

  /// Whether Sennit is the default carrier messaging app right now.
  static var isDefault: Bool {
    #if canImport(TelephonyMessagingKit)
      if #available(iOS 26.0, *), isSupported {
        return WeftTelephony.isConfigured
      }
    #endif
    return false
  }

  private static let folder = FileManager.default
    .urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
    .appendingPathComponent("sms", isDirectory: true)

  static let store = WeftSmsStore(directory: folder)

  static let receiver = SmsReceiver(
    store: store, begin: beginBackgroundTask, announce: WeftSmsNotifications.announce,
    announceWaiting: WeftSmsNotifications.announceWaiting)

  /// The chats on screen, as Dart last named them. Main thread only.
  fileprivate static var openChats: Set<String> = []

  fileprivate static var rulesFile: URL? {
    folder?.appendingPathComponent(SmsNotificationRules.fileName)
  }

  /// Called on every launch, before the Flutter engine, because a message can
  /// be what launched the app.
  static func start() {
    guard isSupported else { return }
    listen()
    // Sennit may be chosen in Settings while it runs, and iOS answers "not
    // chosen" when it cannot tell yet: asked again whenever the user comes
    // back, and after the first unlock, when the files can be read as well.
    for name in [
      UIApplication.didBecomeActiveNotification,
      UIApplication.protectedDataDidBecomeAvailableNotification,
    ] {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
        listen()
      }
    }
    // A text may have launched Sennit just now, with nobody coming back.
    for delay in [2.0, 5.0] {
      DispatchQueue.main.asyncAfter(deadline: .now() + delay) { listen() }
    }
  }

  /// Listens when Sennit is the default app, and only then.
  private static func listen() {
    guard isDefault else { return }
    WeftSmsTaps.install()
    #if canImport(TelephonyMessagingKit)
      if #available(iOS 26.0, *) { WeftTelephony.shared.start() }
    #endif
    receiver.retry()
  }

  /// Keeps iOS from suspending Sennit; call the answer when done. It ends by
  /// itself when the time is up, as iOS would otherwise end the app.
  static func beginBackgroundTask() -> () -> Void {
    let lock = NSLock()
    var task = UIBackgroundTaskIdentifier.invalid
    var ended = false
    let end = {
      lock.lock()
      let running = task
      task = .invalid
      ended = true
      lock.unlock()
      if running != .invalid { UIApplication.shared.endBackgroundTask(running) }
    }
    let started = UIApplication.shared.beginBackgroundTask(
      withName: "sms", expirationHandler: end)
    lock.lock()
    if !ended { task = started }
    let late = ended
    lock.unlock()
    if late, started != .invalid { UIApplication.shared.endBackgroundTask(started) }
    return end
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName, binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler(handle)
    self.channel = channel
    WeftSmsTaps.register(with: registrar)
  }

  // MARK: Events for Dart

  static func deliverReceived(_ row: [String: Any]) { deliver("onSmsReceived", row) }

  /// A status change for a message Dart has seen. Never queued: the store
  /// already holds the new state, so a missed one is re-read with the thread.
  static func deliverStatus(_ row: [String: Any]) {
    DispatchQueue.main.async { channel?.invokeMethod("onSmsStatus", arguments: row) }
  }

  private static func deliver(_ method: String, _ payload: [String: Any]) {
    DispatchQueue.main.async {
      if let channel {
        channel.invokeMethod(method, arguments: payload)
        return
      }
      if pending.count >= maxPending { pending.removeFirst() }
      pending.append(["event": method, "payload": payload])
    }
  }

  // MARK: Calls from Dart

  private static func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]
    let limit = (args["limit"] as? NSNumber)?.intValue ?? WeftSmsStore.defaultLimit
    switch call.method {
    case "getStatus":
      result(status())

    case "requestRole":
      // iOS has no dialog for this: the user picks the app in Settings. The
      // screen offers that instead, so a request here was never shown.
      result(isDefault ? "granted" : "unavailable")

    case "openDefaultAppSettings":
      openDefaultAppSettings(result)

    case "getThreads":
      guard isDefault else { return result([]) }
      store.threads(limit: limit) { rows in
        let answer: Any =
          rows ?? FlutterError(code: "unreadable", message: "the texts cannot be read", details: nil)
        DispatchQueue.main.async { result(answer) }
      }

    case "getMessages":
      guard let threadId = args["threadId"] as? String else {
        return result(FlutterError(code: "bad_args", message: "threadId is required", details: nil))
      }
      guard isDefault else { return result([]) }
      store.messages(threadId: threadId, limit: limit) { rows in
        DispatchQueue.main.async { result(rows) }
      }

    case "sendMessage":
      guard let address = args["address"] as? String, let body = args["body"] as? String else {
        return result(
          FlutterError(code: "bad_args", message: "address and body are required", details: nil))
      }
      guard isDefault else {
        return result(
          FlutterError(code: "not_default", message: "Sennit is not the default SMS app", details: nil))
      }
      send(address: address, body: body, result: result)

    case "markThreadRead":
      guard let threadId = args["threadId"] as? String else {
        return result(FlutterError(code: "bad_args", message: "threadId is required", details: nil))
      }
      guard isDefault else { return result(0) }
      store.markRead(threadId: threadId) { count in
        DispatchQueue.main.async { result(count) }
        WeftSmsNotifications.clear(threadId: threadId)
      }

    // The notification settings, for a text that arrives with Sennit closed.
    // Null when nobody is signed in any more.
    case "setNotificationRules":
      result(!isSupported || setRules(args["rules"] as? String))

    case "setOpenChats":
      openChats = Set(args["chats"] as? [String] ?? [])
      result(true)

    case "getPending":
      let drained = pending
      pending.removeAll()
      result(drained)

    default:
      result(FlutterMethodNotImplemented)
    }
  }

  /// Kept on every iPhone that could carry SMS, so a preview hidden before
  /// Sennit was chosen stays hidden for the first text.
  private static func setRules(_ json: String?) -> Bool {
    guard let folder, let file = rulesFile else { return false }
    do {
      guard let json else {
        if FileManager.default.fileExists(atPath: file.path) {
          try FileManager.default.removeItem(at: file)
        }
        return true
      }
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: WeftSmsStore.protection)
      try Data(json.utf8).write(
        to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
      return true
    } catch {
      NSLog("weft: sms notification rules not written: \((error as NSError).code)")
      return false
    }
  }

  /// The same map Android's `SmsRole.status` answers, plus two keys only an
  /// iPhone sets: the choice is made in Settings, and RCS comes with it.
  static func status() -> [String: Any] {
    let supported = isSupported
    let isDefault = supported && self.isDefault
    var carriesRcs = false
    #if canImport(TelephonyMessagingKit)
      if #available(iOS 26.0, *), isDefault {
        carriesRcs = WeftTelephony.rcsViable
        // Dart asks for the status right after the switch in Settings.
        WeftTelephony.shared.start()
      }
    #endif
    return [
      "supported": supported,
      "isDefault": isDefault,
      "canRequestRole": false,
      "roleAvailable": supported,
      "hasPermissions": isDefault,
      "roleInSettings": true,
      "carriesRcs": carriesRcs,
    ]
  }

  private static func openDefaultAppSettings(_ result: @escaping FlutterResult) {
    var target = UIApplication.openSettingsURLString
    if #available(iOS 18.3, *) {
      target = UIApplication.openDefaultApplicationsSettingsURLString
    }
    guard let url = URL(string: target) else { return result(false) }
    UIApplication.shared.open(url, options: [:]) { result($0) }
  }

  private static func send(address: String, body: String, result: @escaping FlutterResult) {
    #if canImport(TelephonyMessagingKit)
      if #available(iOS 26.0, *) {
        // Until the outcome is stored: the user may leave right after Send.
        let end = beginBackgroundTask()
        store.addOutgoing(address: address, body: body) { row in
          DispatchQueue.main.async { result(row) }
          guard let row else { return end() }
          WeftTelephony.shared.send(row: row, address: address, body: body, done: end)
        }
        return
      }
    #endif
    result(nil)
  }
}

#if canImport(TelephonyMessagingKit)
  /// The TelephonyMessagingKit half: listens for SMS, MMS and RCS and sends.
  @available(iOS 26.0, *)
  final class WeftTelephony: @unchecked Sendable {
    static let shared = WeftTelephony()

    private enum Transport: CaseIterable { case sms, mms, rcs }

    private let lock = NSLock()
    private var listening = Set<Transport>()

    static var session: TelephonyMessagingSession { TelephonyMessagingSession.shared }

    static var isConfigured: Bool { session.isConfiguredForCarrierMessaging }

    static var serviceIDs: [CellularServiceID] {
      ((try? session.cellularServices) ?? []).map(\.id)
    }

    static var rcsViable: Bool {
      serviceIDs.contains { session.rcsService.isViable(for: $0) }
    }

    /// Starts the listeners that are not running. One that stopped is started
    /// again by the next call. Only to be called while [isConfigured].
    func start() {
      for transport in Transport.allCases {
        lock.lock()
        let fresh = listening.insert(transport).inserted
        lock.unlock()
        guard fresh else { continue }
        Task.detached {
          do {
            switch transport {
            case .sms: try await Self.listenForSms()
            case .mms: try await Self.listenForMms()
            case .rcs: try await Self.listenForRcs()
            }
          } catch {
            NSLog("weft: \(transport) listener stopped: \(Self.code(error))")
          }
          self.stopped(transport)
        }
      }
    }

    private func stopped(_ transport: Transport) {
      lock.lock()
      listening.remove(transport)
      lock.unlock()
    }

    private static func listenForSms() async throws {
      for await note in try session.smsService.incomingMessageNotifications {
        let message = note.message
        await WeftSms.receiver.receive(
          IncomingText(
            address: message.handle.phoneNumber, body: message.content.body, transport: "sms"))
      }
    }

    private static func listenForMms() async throws {
      for await note in try session.mmsService.incomingMessageNotifications {
        if #available(iOS 26.1, *) {
          await WeftSms.receiver.receive(incoming(mms: note.message.content))
          continue
        }
        // iOS 26.0 announces the message and has it fetched.
        let end = WeftSms.beginBackgroundTask()
        defer { end() }
        do {
          let message = try await session.mmsService.receiveMessage(
            using: note.cellularServiceID, messageID: note.messageID)
          await WeftSms.receiver.receive(incoming(mms: message.content))
        } catch {
          NSLog("weft: mms fetch failed: \(code(error))")
        }
      }
    }

    private static func listenForRcs() async throws {
      for await note in try session.rcsService.incomingMessageNotifications {
        guard let incoming = incoming(rcs: note) else { continue }
        await WeftSms.receiver.receive(incoming)
      }
    }

    /// Sends [body] by RCS when the other side has it, otherwise by SMS, and
    /// updates the stored row with the outcome.
    func send(row: [String: Any], address: String, body: String, done: @escaping () -> Void) {
      guard let id = row["id"] as? String else { return done() }
      Task.detached {
        let sent = await Self.deliver(address: address, body: body)
        WeftSms.store.updateOutgoing(id: id, sent: sent) { updated in
          if let updated { WeftSms.deliverStatus(updated) }
          done()
        }
      }
    }

    private static func deliver(address: String, body: String) async -> Bool {
      let session = self.session
      guard session.isConfiguredForCarrierMessaging else { return false }
      let services = serviceIDs
      if let service = services.first(where: { session.rcsService.isViable(for: $0) }),
        let handle = RCSHandle.phoneNumber(address)
      {
        let request = RCSService.RemoteCapabilitiesRequest(
          cellularServiceID: service, handle: handle, cachePolicy: .cacheOrRemote)
        let capabilities = try? await session.rcsService.remoteCapabilities(for: request)
        if let capabilities, capabilities.supportsChat, capabilities.availability != .unavailable {
          do {
            try await session.rcsService.sendMessage(
              RCSMessage.Text(body: body), to: handle, using: service,
              messageID: RCSMessageID(rawValue: UUID().uuidString))
            return true
          } catch {
            // Falls back to SMS below, as the Messages app does.
            NSLog("weft: rcs send failed, trying sms: \(code(error))")
          }
        }
      }
      guard let service = services.first(where: { session.smsService.isViable(for: $0) }) else {
        NSLog("weft: sms send: no viable cellular service")
        return false
      }
      do {
        let message = SMSMessage(
          cellularServiceID: service, handle: SMSHandle(phoneNumber: address),
          messageID: SMSMessageID(rawValue: UInt32.random(in: 1...UInt32.max)),
          content: SMSContent(body: body))
        try await session.smsService.sendMessage(message)
        return true
      } catch {
        NSLog("weft: sms send failed: \(code(error))")
        return false
      }
    }

    static func incoming(mms content: MMSContent) -> IncomingText {
      var texts: [String] = []
      var attachment: (Data, String, String)?
      for part in content.parts {
        let type = part.contentType
        let isText =
          type.map { $0.conforms(to: .plainText) || ($0.conforms(to: .text) && !$0.conforms(to: .xml)) }
          ?? false
        if isText {
          if let text = String(data: part.data, encoding: .utf8), !text.isEmpty {
            texts.append(text)
          }
        } else if attachment == nil, let type,
          type.conforms(to: .image) || type.conforms(to: .movie) || type.conforms(to: .audio)
            || type.conforms(to: .vCard) || type.conforms(to: .pdf)
        {
          attachment = (
            part.data, type.preferredMIMEType ?? "application/octet-stream",
            type.preferredFilenameExtension ?? "bin"
          )
        }
      }
      let from = content.from?.phoneNumber ?? ""
      let others = content.recipients.map(\.phoneNumber)
      return IncomingText(
        address: from,
        // A message to more than one number is a group: its thread is the
        // whole set, so a reply cannot quietly go to the sender alone.
        participants: others.count > 1 ? others : [],
        body: texts.joined(separator: "\n"),
        subject: content.subject,
        transport: "mms",
        attachment: attachment)
    }

    static func incoming(rcs note: RCSService.IncomingMessageNotification) -> IncomingText? {
      let message = note.message
      guard let body = body(of: message.content) else { return nil }
      return IncomingText(
        address: address(of: message.handle),
        participants: [],
        group: note.groupContext.map { address(of: .group($0.handle)) },
        body: body, transport: "rcs")
    }

    /// The text of an RCS message, "📎" for one Sennit cannot show yet, so the
    /// thread says that something arrived; nil for what is not a message.
    private static func body(of content: RCSMessage.Content) -> String? {
      if #available(iOS 27.0, *) {
        switch content {
        case .reply(let reply):
          if case .text(let text) = reply.content { return text.body }
          return "📎"
        case .reaction, .customReaction: return nil
        default: break
        }
      }
      switch content {
      case .text(let text): return text.body
      case .dispositionNotification, .composingIndicator: return nil
      default: return "📎"
      }
    }

    /// The phone number in an RCS handle, `tel:+49…` or `sip:+49…@host`.
    static func address(of handle: RCSHandle) -> String {
      switch handle {
      case .uri(let uri):
        var value = uri.rawValue
        for scheme in ["tel:", "sip:", "sips:"] where value.lowercased().hasPrefix(scheme) {
          value = String(value.dropFirst(scheme.count))
        }
        if let cut = value.firstIndex(where: { $0 == "@" || $0 == ";" }) {
          value = String(value[..<cut])
        }
        return value
      case .group(let group):
        return group.conversationID
      @unknown default:
        return ""
      }
    }

    /// An error's case name: never a number or a text.
    static func code(_ error: Error) -> String {
      let error = error as NSError
      return "\(error.domain) \(error.code)"
    }
  }
#endif

/// The notification for a received text. iOS shows nothing for a carrier
/// messaging app on its own, so Sennit posts it, on the device. What it says,
/// and whether there is one, is `SmsNotice`.
enum WeftSmsNotifications {
  /// Tells Dart and the user about [stored], and calls [done] when iOS has
  /// the notifications.
  static func announce(_ stored: [WeftSmsStore.Stored], _ done: @escaping () -> Void) {
    stored.forEach { WeftSms.deliverReceived($0.row) }
    DispatchQueue.main.async {
      let front = UIApplication.shared.applicationState == .active
      let open = front ? WeftSms.openChats : []
      // The address book is read off the main thread.
      DispatchQueue.global(qos: .userInitiated).async {
        UNUserNotificationCenter.current()
          .removeDeliveredNotifications(withIdentifiers: [SmsNotice.waitingId])
        let rules = SmsNotificationRules.load(WeftSms.rulesFile)
        post(
          stored.compactMap {
            SmsNotice.of($0, rules: rules, open: open, at: Date(), in: .current, name: name)
          }, done)
      }
    }
  }

  static func announceWaiting(_ done: @escaping () -> Void) {
    let rules = SmsNotificationRules.load(WeftSms.rulesFile)
    post([SmsNotice.waiting(rules, at: Date(), in: .current)].compactMap { $0 }, done)
  }

  private static func post(_ notices: [SmsNotice], _ done: @escaping () -> Void) {
    let group = DispatchGroup()
    for notice in notices {
      group.enter()
      UNUserNotificationCenter.current().add(
        UNNotificationRequest(identifier: notice.id, content: content(notice), trigger: nil)
      ) { error in
        // Refused when the user has not allowed notifications.
        if let error { NSLog("weft: sms notification not posted: \((error as NSError).code)") }
        group.leave()
      }
    }
    group.notify(queue: .main, execute: done)
  }

  private static func content(_ notice: SmsNotice) -> UNNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = notice.title
    content.subtitle = notice.subtitle
    content.body = notice.body
    content.userInfo = notice.userInfo
    if let chat = notice.chat { content.threadIdentifier = chat }
    if notice.silent {
      content.interruptionLevel = .passive
    } else {
      content.sound = notice.sound.map { UNNotificationSound(named: .init($0)) } ?? .default
    }
    return content
  }

  static func isOurs(_ notification: UNNotification) -> Bool {
    notification.request.content.userInfo[SmsNotice.marker] != nil
  }

  static func clear(threadId: String) {
    let center = UNUserNotificationCenter.current()
    center.getDeliveredNotifications { delivered in
      let ids = delivered
        .filter { $0.request.content.userInfo["smsThreadId"] as? String == threadId }
        .map(\.request.identifier)
      if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }
  }

  /// The address book's name for [number], when Sennit may read it already;
  /// this never asks.
  private static func name(for number: String) -> String? {
    let status = CNContactStore.authorizationStatus(for: .contacts)
    var allowed = status == .authorized
    if #available(iOS 18.0, *) { allowed = allowed || status == .limited }
    guard allowed, !number.isEmpty else { return nil }
    let predicate = CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: number))
    let keys = [CNContactFormatter.descriptorForRequiredKeys(for: .fullName)]
    guard
      let contact = try? CNContactStore().unifiedContacts(matching: predicate, keysToFetch: keys)
        .first
    else { return nil }
    return CNContactFormatter.string(from: contact, style: .fullName)
  }
}

/// Shows Sennit's SMS notifications while it is in front, and opens the chat
/// of the one that is tapped.
///
/// firebase_messaging makes itself the notification centre's delegate and
/// shows nothing it did not post, so these need a delegate of their own.
/// Installed once Sennit is the default app, never before; whatever is not a
/// text goes to the delegate that was there.
final class WeftSmsTaps: NSObject, UNUserNotificationCenterDelegate {
  private static let shared = WeftSmsTaps()
  private static var installed = false

  /// `com.bostrot.weft/intents`, by which Android opens links: Dart asks once
  /// for the one that started the app, and is told of any later one. Nothing
  /// else on it is answered here, as if the channel were not there.
  private static var channel: FlutterMethodChannel?
  private static var asked = false
  private static var tapped: String?

  /// Strong: the notification centre lets go of it.
  private var next: UNUserNotificationCenterDelegate?

  static func register(with registrar: FlutterPluginRegistrar) {
    asked = false
    let channel = FlutterMethodChannel(
      name: "com.bostrot.weft/intents", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      guard call.method == "getInitialIntent" else { return result(FlutterMethodNotImplemented) }
      asked = true
      guard let link = tapped else { return result(FlutterMethodNotImplemented) }
      tapped = nil
      result(["type": "link", "url": link])
    }
    self.channel = channel
  }

  /// Once only: a delegate set later passes on to this one, and wrapping that
  /// in turn would go round in circles.
  static func install() {
    guard !installed else { return }
    installed = true
    let center = UNUserNotificationCenter.current()
    shared.next = center.delegate
    center.delegate = shared
  }

  private static func open(_ link: String) {
    if asked, let channel {
      channel.invokeMethod("onIntent", arguments: ["type": "link", "url": link])
    } else {
      tapped = link
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
    withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if WeftSmsNotifications.isOurs(notification) {
      let silent = notification.request.content.sound == nil
      return done(silent ? [.list] : [.banner, .list, .sound])
    }
    if next?.userNotificationCenter?(center, willPresent: notification, withCompletionHandler: done)
      == nil
    {
      done([])
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
    withCompletionHandler done: @escaping () -> Void
  ) {
    if WeftSmsNotifications.isOurs(response.notification) {
      if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
        let link = response.notification.request.content.userInfo[SmsNotice.linkKey] as? String
      {
        Self.open(link)
      }
      return done()
    }
    if next?.userNotificationCenter?(center, didReceive: response, withCompletionHandler: done)
      == nil
    {
      done()
    }
  }

  func userNotificationCenter(
    _ center: UNUserNotificationCenter, openSettingsFor notification: UNNotification?
  ) {
    next?.userNotificationCenter?(center, openSettingsFor: notification)
  }
}
