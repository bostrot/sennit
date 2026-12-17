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
/// [WeftSmsStore]: files in the app's own container, on this iPhone only. Not
/// sent to any server, bridge or AI, and left out of iCloud and device
/// backups.
///
/// Incoming messages can wake the app in the background with no Flutter
/// engine. [start] therefore runs from `didFinishLaunching`, stores what
/// arrives and posts the notification itself; Dart reads the store whenever it
/// is running. Debug logs carry error codes only, never a number or a text.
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

  /// Starts listening for messages. Called on every launch, before the
  /// Flutter engine, because a message can be what launched the app.
  static func start() {
    #if canImport(TelephonyMessagingKit)
      if #available(iOS 26.0, *), isSupported {
        WeftTelephony.shared.start()
      }
    #endif
  }

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(
      name: channelName, binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler(handle)
    self.channel = channel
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
      WeftSmsStore.shared.threads(limit: limit) { result($0) }

    case "getMessages":
      guard let threadId = args["threadId"] as? String else {
        return result(FlutterError(code: "bad_args", message: "threadId is required", details: nil))
      }
      guard isDefault else { return result([]) }
      WeftSmsStore.shared.messages(threadId: threadId, limit: limit) { result($0) }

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
      WeftSmsStore.shared.markRead(threadId: threadId) { result($0) }

    case "getPending":
      let drained = pending
      pending.removeAll()
      result(drained)

    default:
      result(FlutterMethodNotImplemented)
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
        // Sennit may have been chosen after launch, when the listeners could
        // not start yet: Dart asks for the status right after the switch.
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
        WeftSmsStore.shared.addOutgoing(address: address, body: body) { row in
          guard let row else { return result(nil) }
          result(row)
          WeftTelephony.shared.send(row: row, address: address, body: body)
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

    private let lock = NSLock()
    private var listeners = 0

    static var session: TelephonyMessagingSession { TelephonyMessagingSession.shared }

    static var isConfigured: Bool { session.isConfiguredForCarrierMessaging }

    static var serviceIDs: [CellularServiceID] {
      ((try? session.cellularServices) ?? []).map(\.id)
    }

    static var rcsViable: Bool {
      serviceIDs.contains { session.rcsService.isViable(for: $0) }
    }

    /// Starts the three listeners unless they are running. One that stops
    /// (TelephonyMessagingKit refuses before Sennit is the default) is
    /// started again by the next call.
    func start() {
      lock.lock()
      guard listeners == 0 else {
        lock.unlock()
        return
      }
      listeners = 3
      lock.unlock()
      let session = Self.session
      Task.detached {
        defer { self.stopped() }
        do {
          for await note in try session.smsService.incomingMessageNotifications {
            let message = note.message
            WeftSmsStore.shared.addIncoming(
              IncomingText(
                address: message.handle.phoneNumber, participants: [],
                body: message.content.body, transport: "sms"))
          }
        } catch {
          NSLog("weft: sms listener stopped: \(Self.code(error))")
        }
      }
      Task.detached {
        defer { self.stopped() }
        do {
          for await note in try session.mmsService.incomingMessageNotifications {
            let message: MMSMessage
            if #available(iOS 26.1, *) {
              message = note.message
            } else {
              do {
                message = try await session.mmsService.receiveMessage(
                  using: note.cellularServiceID, messageID: note.messageID)
              } catch {
                NSLog("weft: mms fetch failed: \(Self.code(error))")
                continue
              }
            }
            WeftSmsStore.shared.addIncoming(Self.incoming(mms: message.content))
          }
        } catch {
          NSLog("weft: mms listener stopped: \(Self.code(error))")
        }
      }
      Task.detached {
        defer { self.stopped() }
        do {
          for await note in try session.rcsService.incomingMessageNotifications {
            guard let incoming = Self.incoming(rcs: note) else { continue }
            WeftSmsStore.shared.addIncoming(incoming)
          }
        } catch {
          NSLog("weft: rcs listener stopped: \(Self.code(error))")
        }
      }
    }

    private func stopped() {
      lock.lock()
      listeners = max(listeners - 1, 0)
      lock.unlock()
    }

    /// Sends [body] by RCS when the other side has it, otherwise by SMS, and
    /// updates the stored row with the outcome.
    func send(row: [String: Any], address: String, body: String) {
      guard let id = row["id"] as? String else { return }
      Task.detached {
        let sent = await Self.deliver(address: address, body: body)
        WeftSmsStore.shared.updateOutgoing(id: id, sent: sent) { updated in
          if let updated { WeftSms.deliverStatus(updated) }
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
      let body: String
      switch message.content {
      case .text(let text):
        body = text.body
      case .fileTransfer, .geolocationPush:
        // Not downloaded yet; the thread shows that something arrived.
        body = "📎"
      default:
        // Read receipts, typing, business cards: nothing to show as a message.
        return nil
      }
      return IncomingText(
        address: address(of: message.handle),
        participants: [],
        group: note.groupContext.map { address(of: .group($0.handle)) },
        body: body, transport: "rcs")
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

/// One received message, whatever the transport.
struct IncomingText {
  var address: String
  var participants: [String]
  var group: String? = nil
  var body: String
  var subject: String? = nil
  var transport: String
  var attachment: (Data, String, String)? = nil
}

/// Sennit's own message store on iPhone, because iOS keeps none for a carrier
/// messaging app.
///
/// JSON files under `Application Support/sms`: `threads.json` and one file of
/// messages per thread. Readable after the first unlock (a message can arrive
/// while the phone is locked), excluded from backups, and never sent anywhere.
/// Thread and message ids are counters, so no number ends up in an id, a file
/// name or a log line.
final class WeftSmsStore: @unchecked Sendable {
  static let shared = WeftSmsStore()
  static let defaultLimit = 200

  /// Provider type and status values, the same integers Android's rows use.
  enum Kind {
    static let inbox = 1
    static let sent = 2
    static let outbox = 4
    static let failed = 5
    static let noStatus = -1
  }

  struct Thread: Codable {
    var id: String
    var key: String
    var addresses: [String]
    var unread: Int
    var lastAt: Int64
    var snippet: String
  }

  struct Message: Codable {
    var id: String
    var threadId: String
    var address: String
    var timestamp: Int64
    var type: Int
    var status: Int
    var body: String
    var subject: String?
    var attachment: String?
    var mime: String?
    var size: Int?
    var transport: String
  }

  private struct Index: Codable {
    var nextThread = 1
    var nextMessage = 1
    var threads: [Thread] = []
  }

  private let queue = DispatchQueue(label: "com.bostrot.weft.sms-store")
  private var index: Index?

  private lazy var directory: URL? = {
    guard
      var base = try? FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    else { return nil }
    base.appendPathComponent("sms", isDirectory: true)
    try? FileManager.default.createDirectory(
      at: base, withIntermediateDirectories: true,
      attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
    var values = URLResourceValues()
    values.isExcludedFromBackup = true
    try? base.setResourceValues(values)
    return base
  }()

  // MARK: Reads

  func threads(limit: Int, _ done: @escaping ([[String: Any]]) -> Void) {
    queue.async {
      let rows = self.loadIndex().threads
        .sorted { $0.lastAt > $1.lastAt }
        .prefix(max(limit, 0))
        .map(Self.map)
      DispatchQueue.main.async { done(Array(rows)) }
    }
  }

  func messages(threadId: String, limit: Int, _ done: @escaping ([[String: Any]]) -> Void) {
    queue.async {
      let rows = self.loadMessages(threadId)
        .sorted { $0.timestamp > $1.timestamp }
        .prefix(max(limit, 0))
        .map { self.map($0) }
      DispatchQueue.main.async { done(Array(rows)) }
    }
  }

  func markRead(threadId: String, _ done: @escaping (Int) -> Void) {
    queue.async {
      var index = self.loadIndex()
      var count = 0
      if let at = index.threads.firstIndex(where: { $0.id == threadId }) {
        count = index.threads[at].unread
        index.threads[at].unread = 0
        self.save(index)
      }
      let read = count
      DispatchQueue.main.async { done(read) }
      if read > 0 { WeftSmsNotifications.clear(threadId: threadId) }
    }
  }

  // MARK: Writes

  func addIncoming(_ incoming: IncomingText) {
    queue.async {
      var index = self.loadIndex()
      let addresses: [String]
      let key: String
      if let group = incoming.group {
        key = "group:" + group
        let known = index.threads.first { $0.key == key }?.addresses ?? []
        var merged = known.filter { $0 != group }
        if !incoming.address.isEmpty, !merged.contains(incoming.address) {
          merged.append(incoming.address)
        }
        // Two entries at least, so the thread reads as a group and Dart does
        // not offer a reply that would go to one member alone.
        addresses = merged.count > 1 ? merged : merged + [group]
      } else if !incoming.participants.isEmpty {
        var all = [incoming.address] + incoming.participants
        all = all.filter { !$0.isEmpty }
        var seen = Set<String>()
        addresses = all.filter { seen.insert(Self.normalize($0)).inserted }
        key = "mms:" + addresses.map(Self.normalize).sorted().joined(separator: ",")
      } else {
        addresses = [incoming.address]
        key = Self.normalize(incoming.address)
      }
      let thread = self.thread(for: key, addresses: addresses, in: &index)

      let id = String(index.nextMessage)
      index.nextMessage += 1
      var message = Message(
        id: id, threadId: thread, address: incoming.address, timestamp: Self.now(),
        type: Kind.inbox, status: Kind.noStatus, body: incoming.body,
        subject: incoming.subject, attachment: nil, mime: nil, size: nil,
        transport: incoming.transport)
      if case let (data, mime, ext)? = incoming.attachment, let dir = self.directory {
        let name = "a-\(id).\(ext)"
        if (try? data.write(
          to: dir.appendingPathComponent(name),
          options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil
        {
          message.attachment = name
          message.mime = mime
          message.size = data.count
        }
      }
      self.append(message, to: thread)
      if let at = index.threads.firstIndex(where: { $0.id == thread }) {
        index.threads[at].unread += 1
        index.threads[at].lastAt = message.timestamp
        index.threads[at].snippet = Self.snippet(message)
      }
      self.save(index)

      let row = self.map(message)
      WeftSms.deliverReceived(row)
      WeftSmsNotifications.post(
        threadId: thread, sender: incoming.address, body: Self.snippet(message))
    }
  }

  func addOutgoing(address: String, body: String, _ done: @escaping ([String: Any]?) -> Void) {
    queue.async {
      var index = self.loadIndex()
      let thread = self.thread(
        for: Self.normalize(address), addresses: [address], in: &index)
      let id = String(index.nextMessage)
      index.nextMessage += 1
      let message = Message(
        id: id, threadId: thread, address: address, timestamp: Self.now(),
        type: Kind.outbox, status: Kind.noStatus, body: body, subject: nil,
        attachment: nil, mime: nil, size: nil, transport: "sms")
      self.append(message, to: thread)
      if let at = index.threads.firstIndex(where: { $0.id == thread }) {
        index.threads[at].lastAt = message.timestamp
        index.threads[at].snippet = Self.snippet(message)
      }
      self.save(index)
      let row = self.map(message)
      DispatchQueue.main.async { done(row) }
    }
  }

  func updateOutgoing(id: String, sent: Bool, _ done: @escaping ([String: Any]?) -> Void) {
    queue.async {
      for thread in self.loadIndex().threads {
        var messages = self.loadMessages(thread.id)
        guard let at = messages.firstIndex(where: { $0.id == id }) else { continue }
        messages[at].type = sent ? Kind.sent : Kind.failed
        self.saveMessages(messages, thread.id)
        let row = self.map(messages[at])
        DispatchQueue.main.async { done(row) }
        return
      }
      DispatchQueue.main.async { done(nil) }
    }
  }

  // MARK: Internals (on `queue`)

  private func thread(for key: String, addresses: [String], in index: inout Index) -> String {
    if let at = index.threads.firstIndex(where: { $0.key == key }) {
      if addresses.count > index.threads[at].addresses.count {
        index.threads[at].addresses = addresses
      }
      return index.threads[at].id
    }
    let id = String(index.nextThread)
    index.nextThread += 1
    index.threads.append(
      Thread(id: id, key: key, addresses: addresses, unread: 0, lastAt: Self.now(), snippet: ""))
    return id
  }

  private func append(_ message: Message, to thread: String) {
    var messages = loadMessages(thread)
    messages.append(message)
    saveMessages(messages, thread)
  }

  private func loadIndex() -> Index {
    if let index { return index }
    var loaded = Index()
    if let dir = directory,
      let data = try? Data(contentsOf: dir.appendingPathComponent("threads.json")),
      let decoded = try? JSONDecoder().decode(Index.self, from: data)
    {
      loaded = decoded
    }
    index = loaded
    return loaded
  }

  private func save(_ index: Index) {
    self.index = index
    guard let dir = directory, let data = try? JSONEncoder().encode(index) else { return }
    write(data, to: dir.appendingPathComponent("threads.json"))
  }

  private func loadMessages(_ thread: String) -> [Message] {
    guard let dir = directory,
      let data = try? Data(contentsOf: dir.appendingPathComponent("t-\(thread).json")),
      let decoded = try? JSONDecoder().decode([Message].self, from: data)
    else { return [] }
    return decoded
  }

  private func saveMessages(_ messages: [Message], _ thread: String) {
    guard let dir = directory, let data = try? JSONEncoder().encode(messages) else { return }
    write(data, to: dir.appendingPathComponent("t-\(thread).json"))
  }

  private func write(_ data: Data, to url: URL) {
    do {
      try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    } catch {
      NSLog("weft: sms store write failed")
    }
  }

  private static func map(_ thread: Thread) -> [String: Any] {
    [
      "id": thread.id,
      "addresses": thread.addresses,
      "snippet": thread.snippet,
      "unreadCount": thread.unread,
      "lastMessageAt": thread.lastAt,
      "archived": false,
    ]
  }

  private func map(_ message: Message) -> [String: Any] {
    var row: [String: Any] = [
      "id": message.id,
      "threadId": message.threadId,
      "address": message.address,
      "timestamp": message.timestamp,
      "type": message.type,
      "status": message.status,
      "body": message.body,
    ]
    if let subject = message.subject { row["subject"] = subject }
    if let name = message.attachment, let dir = directory {
      row["attachmentUri"] = dir.appendingPathComponent(name).absoluteString
      row["attachmentMimeType"] = message.mime
      row["attachmentSizeBytes"] = message.size
    }
    return row
  }

  /// Digits and a leading plus, so `+49 170 1234567` and `+491701234567` are
  /// one thread. `00` becomes `+`.
  static func normalize(_ address: String) -> String {
    var value = address.filter { $0.isNumber || $0 == "+" }
    if value.hasPrefix("00") { value = "+" + value.dropFirst(2) }
    if value.isEmpty { return address.lowercased() }
    let plus = value.hasPrefix("+")
    return (plus ? "+" : "") + value.filter(\.isNumber)
  }

  private static func snippet(_ message: Message) -> String {
    let text = message.body.isEmpty ? (message.attachment == nil ? "" : "📎") : message.body
    return String(text.prefix(200))
  }

  private static func now() -> Int64 { Int64(Date().timeIntervalSince1970 * 1000) }
}

/// The notification for a received text. iOS shows nothing for a carrier
/// messaging app on its own, so Sennit posts it, on the device, with the
/// sender's name from the address book when Sennit may read it.
enum WeftSmsNotifications {
  static func post(threadId: String, sender: String, body: String) {
    DispatchQueue.main.async {
      // In the foreground the inbox shows it already.
      if UIApplication.shared.applicationState == .active { return }
      let content = UNMutableNotificationContent()
      content.title = name(for: sender) ?? sender
      content.body = body
      content.sound = .default
      content.threadIdentifier = "sms-\(threadId)"
      content.userInfo = ["smsThreadId": threadId]
      let request = UNNotificationRequest(
        identifier: "sms-\(threadId)-\(UUID().uuidString)", content: content, trigger: nil)
      UNUserNotificationCenter.current().add(request) { error in
        if error != nil { NSLog("weft: sms notification not posted") }
      }
    }
  }

  static func clear(threadId: String) {
    let center = UNUserNotificationCenter.current()
    center.getDeliveredNotifications { delivered in
      let ids = delivered
        .filter { $0.request.content.threadIdentifier == "sms-\(threadId)" }
        .map(\.request.identifier)
      center.removeDeliveredNotifications(withIdentifiers: ids)
    }
  }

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
