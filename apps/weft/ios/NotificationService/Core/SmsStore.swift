import Foundation

/// One received message, whatever the transport.
struct IncomingText {
  var address: String
  var participants: [String] = []
  var group: String? = nil
  var body: String
  var subject: String? = nil
  var transport: String
  var attachment: (data: Data, mime: String, ext: String)? = nil
}

/// Sennit's own message store on iPhone, because iOS keeps none for a carrier
/// messaging app and hands each message over once.
///
/// A member of Runner, and of the `NotificationCore` package only so that
/// `swift test` can run its tests; Foundation only.
///
/// Files under `Application Support/sms`, on this iPhone only: `threads.json`
/// (the list) and `t-<id>.json` (one thread's messages). Readable after the
/// first unlock, excluded from backups. Ids are random, so no number ends up
/// in an id, a file name or a log line.
///
/// **A file that cannot be read is never taken for an empty one.** Each
/// message is first written to a file of its own, `new-<time>-<id>.json`, and
/// that file goes away only once the message is in its thread's file. So:
///
/// - Not readable now (before the first unlock, wrong rights): nothing is
///   written to that file. The new message waits in its own and is shown from
///   there; every later call tries again.
/// - Readable but damaged: the file is renamed to `damaged-…`, never deleted,
///   and tried again on every start. The list is made again from the threads.
///
/// Every write is atomic, and joining twice does not double a message.
final class WeftSmsStore: @unchecked Sendable {
  static let defaultLimit = 200

  /// Provider type and status values, the same integers Android's rows use.
  enum Kind {
    static let inbox = 1
    static let sent = 2
    static let outbox = 4
    static let failed = 5
    static let noStatus = -1
  }

  struct Thread: Codable, Equatable {
    var id: String
    var key: String
    var addresses: [String]
    var unread = 0
    var lastAt: Int64 = 0
    var snippet = ""
  }

  struct Message: Codable, Equatable {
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
    var read: Bool

    var isUnread: Bool { type == Kind.inbox && !read }
  }

  /// A message in its thread, as Dart and the notification need it.
  struct Stored {
    var thread: Thread
    var row: [String: Any]
    /// The text as a list shows it; "📎" for an attachment alone.
    var snippet: String
    var address: String
  }

  /// What became of a received message.
  enum Receipt {
    /// In a thread, and so were the [earlier] ones that had been waiting.
    case stored(Stored, earlier: [Stored])
    /// Kept, but the list of threads cannot be read yet. It comes back from
    /// [retry], or as `earlier` with the next one.
    case waiting
  }

  private struct Index: Codable {
    var threads: [Thread] = []
  }

  /// A thread's file. It names its thread, so the list can be made again.
  private struct History: Codable {
    var key: String
    var addresses: [String]
    var messages: [Message]
  }

  /// A message not in its thread's file yet. [Message.threadId] is empty
  /// until the list could be read; from then on it is known to Dart.
  private struct Waiting: Codable {
    var key: String
    var addresses: [String]
    var message: Message
  }

  private enum Read<Value> {
    case missing
    case value(Value)
    case unreadable
    case damaged
  }

  private struct Blocked: Error {}

  private let queue = DispatchQueue(label: "com.bostrot.weft.sms-store")
  private let folder: URL?
  private let now: () -> Date
  private var folderReady = false
  private var index: Index?
  private var triedDamaged = false
  private var lastStamp: Int64 = 0

  /// Messages no file could be written for; held until one can.
  private var unsaved: [String: Waiting] = [:]

  init(directory: URL?, now: @escaping () -> Date = Date.init) {
    folder = directory
    self.now = now
  }

  /// Returns once everything asked for before is done; for the tests.
  func settle() { queue.sync {} }

  // MARK: Reads

  /// The threads, newest first; nil when they cannot be read right now.
  func threads(limit: Int, _ done: @escaping ([[String: Any]]?) -> Void) {
    queue.async {
      self.join()
      guard let index = try? self.loadIndex() else { return done(nil) }
      let waiting = self.waiting().map(\.value)
      let rows = index.threads
        .map { thread in
          Self.with(waiting.filter { $0.message.threadId == thread.id }, thread)
        }
        .sorted { $0.lastAt > $1.lastAt }
        .prefix(max(limit, 0))
        .map(Self.map)
      done(Array(rows))
    }
  }

  /// A thread's messages, newest first. Ones that wait are among them.
  func messages(threadId: String, limit: Int, _ done: @escaping ([[String: Any]]) -> Void) {
    queue.async {
      self.join()
      var messages: [Message] = []
      if let thread = (try? self.loadIndex())?.threads.first(where: { $0.id == threadId }),
        let history = try? self.loadHistory(thread)
      {
        messages = history.messages
      }
      let known = Set(messages.map(\.id))
      messages += self.waiting().map(\.value.message)
        .filter { $0.threadId == threadId && !known.contains($0.id) }
      let rows = messages.sorted { $0.timestamp > $1.timestamp }
        .prefix(max(limit, 0)).map(self.map)
      done(Array(rows))
    }
  }

  // MARK: Writes

  func addIncoming(_ incoming: IncomingText, _ done: @escaping (Receipt) -> Void) {
    queue.async {
      let id = UUID().uuidString.lowercased()
      let (key, addresses) = self.place(incoming)
      var message = Message(
        id: id, threadId: "", address: incoming.address, timestamp: self.stamp(),
        type: Kind.inbox, status: Kind.noStatus, body: incoming.body,
        subject: incoming.subject, transport: incoming.transport, read: false)
      if let attachment = incoming.attachment {
        let name = "a-\(id).\(attachment.ext)"
        if self.write(attachment.data, name) {
          message.attachment = name
          message.mime = attachment.mime
          message.size = attachment.data.count
        }
      }
      self.keep(Waiting(key: key, addresses: addresses, message: message))
      var stored = self.join()
      guard let at = stored.firstIndex(where: { $0.row["id"] as? String == id }) else {
        return done(.waiting)
      }
      let own = stored.remove(at: at)
      done(.stored(own, earlier: stored))
    }
  }

  /// Keeps an outgoing text; nil when it could not be, and it must not go out.
  func addOutgoing(address: String, body: String, _ done: @escaping ([String: Any]?) -> Void) {
    queue.async {
      let message = Message(
        id: UUID().uuidString.lowercased(), threadId: "", address: address,
        timestamp: self.stamp(), type: Kind.outbox, status: Kind.noStatus, body: body,
        transport: "sms", read: true)
      let entry = Waiting(
        key: Self.normalize(address), addresses: [address], message: message)
      guard (try? self.loadIndex()) != nil, self.keep(entry) else {
        self.forget(message.id)
        return done(nil)
      }
      self.join()
      guard let kept = self.find(message.id)?.message, !kept.threadId.isEmpty else {
        self.forget(message.id)
        return done(nil)
      }
      done(self.map(kept))
    }
  }

  func updateOutgoing(id: String, sent: Bool, _ done: @escaping ([String: Any]?) -> Void) {
    queue.async {
      let type = sent ? Kind.sent : Kind.failed
      if var entry = self.waiting().first(where: { $0.value.message.id == id })?.value {
        entry.message.type = type
        self.keep(entry)
        return done(self.map(entry.message))
      }
      guard let (thread, message) = self.find(id), let thread,
        var history = try? self.loadHistory(thread),
        let at = history.messages.firstIndex(where: { $0.id == id })
      else { return done(nil) }
      history.messages[at].type = type
      self.save(history, thread.id)
      var updated = message
      updated.type = type
      done(self.map(updated))
    }
  }

  /// Marks a thread read and answers how many messages were not.
  func markRead(threadId: String, _ done: @escaping (Int) -> Void) {
    queue.async {
      self.join()
      var count = 0
      for var entry in self.waiting().map(\.value)
      where entry.message.threadId == threadId && entry.message.isUnread {
        entry.message.read = true
        self.keep(entry)
        count += 1
      }
      guard var index = try? self.loadIndex(),
        let at = index.threads.firstIndex(where: { $0.id == threadId })
      else { return done(count) }
      let unread = index.threads[at].unread
      if unread > 0 {
        if var history = try? self.loadHistory(index.threads[at]) {
          for i in history.messages.indices { history.messages[i].read = true }
          self.save(history, threadId)
        }
        index.threads[at].unread = 0
        self.save(index)
      }
      done(count + unread)
    }
  }

  /// Tries again to put waiting messages where they belong. Answers the
  /// received ones nobody has been told about yet.
  func retry(_ done: @escaping ([Stored]) -> Void) {
    queue.async { done(self.join()) }
  }

  // MARK: Joining (all below on `queue`)

  /// Moves every waiting message into its thread, as far as the files can be
  /// read, and answers the received ones that have a thread since this call.
  @discardableResult
  private func join() -> [Stored] {
    joinDamaged()
    let entries = waiting()
    guard !entries.isEmpty, var index = try? loadIndex() else { return [] }

    // The thread first, and saved: its id must not be given out twice.
    var placed: [Waiting] = []
    var fresh = Set<String>()
    let before = index.threads
    for (_, value) in entries {
      var entry = value
      if entry.message.threadId.isEmpty {
        entry.message.threadId = thread(for: entry.key, addresses: entry.addresses, in: &index)
        fresh.insert(entry.message.id)
      } else if !index.threads.contains(where: { $0.id == entry.message.threadId }) {
        // The list was made again without this thread.
        entry.message.threadId = thread(
          for: entry.key, addresses: entry.addresses, id: entry.message.threadId, in: &index)
      }
      placed.append(entry)
    }
    if index.threads != before, !save(index) { return [] }

    var joined: [Waiting] = []
    for (id, entries) in Dictionary(grouping: placed, by: \.message.threadId) {
      guard let at = index.threads.firstIndex(where: { $0.id == id }) else { continue }
      if var history = try? loadHistory(index.threads[at]) {
        let known = Set(history.messages.map(\.id))
        history.messages += entries.map(\.message).filter { !known.contains($0.id) }
        history.addresses = index.threads[at].addresses
        if save(history, id) {
          entries.forEach { protect($0.message.attachment) }
          Self.sum(history.messages, into: &index.threads[at])
          joined += entries
          continue
        }
      }
      // Its file cannot be read or written now: shown from their own files.
      for entry in entries where fresh.contains(entry.message.id) { keep(entry) }
    }
    if save(index) {
      joined.forEach { forget($0.message.id) }
    } else {
      // Counted again next time; that must not announce them again.
      for entry in joined where fresh.contains(entry.message.id) { keep(entry) }
    }

    let left = waiting().map(\.value)
    return placed.compactMap { entry in
      guard fresh.contains(entry.message.id), entry.message.type == Kind.inbox,
        let thread = index.threads.first(where: { $0.id == entry.message.threadId })
      else { return nil }
      let shown = Self.with(left.filter { $0.message.threadId == thread.id }, thread)
      var row = map(entry.message)
      row["unreadCount"] = shown.unread
      return Stored(
        thread: shown, row: row, snippet: Self.snippet(entry.message),
        address: entry.message.address)
    }
  }

  /// Damaged thread files that can be read after all, by a later version or
  /// after a repair, go back into their threads. Once per start.
  private func joinDamaged() {
    guard !triedDamaged, var index = try? loadIndex(), let names = list() else { return }
    triedDamaged = true
    for name in names where name.hasPrefix("damaged-") && name.contains("-t-") {
      guard case .value(let old) = read(name, as: History.self) else { continue }
      let id = thread(for: old.key, addresses: old.addresses, in: &index)
      guard save(index), let at = index.threads.firstIndex(where: { $0.id == id }),
        var history = try? loadHistory(index.threads[at])
      else { continue }
      let known = Set(history.messages.map(\.id))
      history.messages += old.messages.filter { !known.contains($0.id) }.map {
        var message = $0
        message.threadId = id
        return message
      }
      guard save(history, id) else { continue }
      Self.sum(history.messages, into: &index.threads[at])
      if save(index) { remove(name) }
    }
  }

  /// The thread's key and members for a received message.
  private func place(_ incoming: IncomingText) -> (String, [String]) {
    if let group = incoming.group {
      let key = "group:" + group
      let known = (try? loadIndex())?.threads.first { $0.key == key }?.addresses ?? []
      var members = known.filter { $0 != group }
      if !incoming.address.isEmpty, !members.contains(incoming.address) {
        members.append(incoming.address)
      }
      // Two entries at least, so the thread reads as a group and Dart does
      // not offer a reply that would go to one member alone.
      return (key, members.count > 1 ? members : members + [group])
    }
    if !incoming.participants.isEmpty {
      var seen = Set<String>()
      let members = ([incoming.address] + incoming.participants)
        .filter { !$0.isEmpty && seen.insert(Self.normalize($0)).inserted }
      return ("mms:" + members.map(Self.normalize).sorted().joined(separator: ","), members)
    }
    return (Self.normalize(incoming.address), [incoming.address])
  }

  private func thread(
    for key: String, addresses: [String], id: String? = nil, in index: inout Index
  ) -> String {
    if let at = index.threads.firstIndex(where: { $0.key == key }) {
      if addresses.count > index.threads[at].addresses.count {
        index.threads[at].addresses = addresses
      }
      return index.threads[at].id
    }
    let id = id ?? UUID().uuidString.lowercased()
    index.threads.append(Thread(id: id, key: key, addresses: addresses))
    return id
  }

  private func find(_ id: String) -> (thread: Thread?, message: Message)? {
    if let entry = waiting().first(where: { $0.value.message.id == id }) {
      return (nil, entry.value.message)
    }
    for thread in (try? loadIndex())?.threads ?? [] {
      if let message = (try? loadHistory(thread))?.messages.first(where: { $0.id == id }) {
        return (thread, message)
      }
    }
    return nil
  }

  // MARK: The files

  /// The waiting messages with their file names, oldest first.
  private func waiting() -> [(name: String?, value: Waiting)] {
    var found: [(name: String?, value: Waiting)] = []
    for name in (list() ?? []).sorted() where name.hasPrefix("new-") {
      // One that cannot be read stays where it is and is tried again.
      if case .value(let entry) = read(name, as: Waiting.self),
        unsaved[entry.message.id] == nil
      {
        found.append((name, entry))
      }
    }
    found += unsaved.values.map { (nil, $0) }
    return found.sorted { $0.value.message.timestamp < $1.value.message.timestamp }
  }

  /// Writes [entry] to its own file, or holds it until that works.
  @discardableResult
  private func keep(_ entry: Waiting) -> Bool {
    if let data = try? JSONEncoder().encode(entry), write(data, Self.name(entry.message)) {
      unsaved[entry.message.id] = nil
      return true
    }
    unsaved[entry.message.id] = entry
    return false
  }

  private func forget(_ id: String) {
    unsaved[id] = nil
    for name in list() ?? [] where name.hasPrefix("new-") && name.hasSuffix("-\(id).json") {
      remove(name)
    }
  }

  private static func name(_ message: Message) -> String {
    "new-\(message.timestamp)-\(message.id).json"
  }

  private func loadIndex() throws -> Index {
    if let index { return index }
    switch read("threads.json", as: Index.self) {
    case .value(let loaded):
      index = loaded
      return loaded
    case .unreadable:
      throw Blocked()
    case .damaged:
      guard setAside("threads.json") else { throw Blocked() }
    case .missing:
      break
    }
    // No list: made from the threads there are. All of them, or none.
    guard let names = list() else { throw Blocked() }
    var made = Index()
    for name in names where name.hasPrefix("t-") && name.hasSuffix(".json") {
      switch read(name, as: History.self) {
      case .value(let history):
        var thread = Thread(
          id: String(name.dropFirst(2).dropLast(5)), key: history.key,
          addresses: history.addresses)
        Self.sum(history.messages, into: &thread)
        made.threads.append(thread)
      case .damaged:
        guard setAside(name) else { throw Blocked() }
      case .unreadable:
        throw Blocked()
      case .missing:
        continue
      }
    }
    guard made.threads.isEmpty || save(made) else { throw Blocked() }
    index = made
    return made
  }

  private func loadHistory(_ thread: Thread) throws -> History {
    let empty = History(key: thread.key, addresses: thread.addresses, messages: [])
    let name = "t-\(thread.id).json"
    switch read(name, as: History.self) {
    case .value(let history): return history
    case .missing: return empty
    case .damaged where setAside(name): return empty
    case .damaged, .unreadable: throw Blocked()
    }
  }

  @discardableResult
  private func save(_ index: Index) -> Bool {
    guard let data = try? JSONEncoder().encode(index), write(data, "threads.json") else {
      return false
    }
    self.index = index
    return true
  }

  @discardableResult
  private func save(_ history: History, _ thread: String) -> Bool {
    guard let data = try? JSONEncoder().encode(history) else { return false }
    return write(data, "t-\(thread).json")
  }

  /// The folder, made on first use and again for as long as that fails.
  private func ready() -> URL? {
    guard var folder else { return nil }
    if folderReady { return folder }
    do {
      try FileManager.default.createDirectory(
        at: folder, withIntermediateDirectories: true, attributes: Self.protection)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try? folder.setResourceValues(values)
      folderReady = true
      return folder
    } catch {
      return nil
    }
  }

  private func list() -> [String]? {
    ready().flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) }
  }

  private func read<Value: Decodable>(_ name: String, as type: Value.Type) -> Read<Value> {
    guard let folder = ready() else { return .unreadable }
    let data: Data
    do {
      data = try Data(contentsOf: folder.appendingPathComponent(name))
    } catch CocoaError.fileReadNoSuchFile {
      return .missing
    } catch {
      NSLog("weft: sms store: a file cannot be read: \((error as NSError).code)")
      return .unreadable
    }
    guard let value = try? JSONDecoder().decode(type, from: data) else { return .damaged }
    return .value(value)
  }

  private func write(_ data: Data, _ name: String) -> Bool {
    guard let file = ready()?.appendingPathComponent(name) else { return false }
    #if os(iOS)
      // Before the first unlock only a "complete unless open" file can be
      // made, which is why a waiting message may be one.
      let options: [Data.WritingOptions] = [
        [.atomic, .completeFileProtectionUntilFirstUserAuthentication],
        [.atomic, .completeFileProtectionUnlessOpen],
      ]
      let last = name.hasPrefix("new-") || name.hasPrefix("a-") ? 2 : 1
    #else
      let options: [Data.WritingOptions] = [.atomic]
      let last = 1
    #endif
    for option in options.prefix(last) where (try? data.write(to: file, options: option)) != nil {
      return true
    }
    NSLog("weft: sms store: a file cannot be written")
    return false
  }

  /// An attachment made before the first unlock is readable only while the
  /// phone is unlocked; from here on it is like the rest.
  private func protect(_ attachment: String?) {
    guard let attachment, let folder = ready(), let protection = Self.protection else { return }
    try? FileManager.default.setAttributes(
      protection, ofItemAtPath: folder.appendingPathComponent(attachment).path)
  }

  /// Keeps a damaged file under another name.
  private func setAside(_ name: String) -> Bool {
    guard let folder = ready() else { return false }
    NSLog("weft: sms store: a damaged file was set aside")
    let to = "damaged-\(UUID().uuidString.lowercased())-\(name)"
    return
      (try? FileManager.default.moveItem(
        at: folder.appendingPathComponent(name), to: folder.appendingPathComponent(to))) != nil
  }

  private func remove(_ name: String) {
    guard let folder = ready() else { return }
    try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
  }

  static var protection: [FileAttributeKey: Any]? {
    #if os(iOS)
      return [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
    #else
      return nil
    #endif
  }

  // MARK: Values

  /// Milliseconds since 1970, never the same twice, so the order holds.
  private func stamp() -> Int64 {
    lastStamp = max(lastStamp + 1, Int64(now().timeIntervalSince1970 * 1000))
    return lastStamp
  }

  /// The list's columns for a thread, from what its file holds.
  private static func sum(_ messages: [Message], into thread: inout Thread) {
    thread.unread = messages.filter(\.isUnread).count
    guard let newest = messages.max(by: { $0.timestamp < $1.timestamp }) else { return }
    thread.lastAt = newest.timestamp
    thread.snippet = snippet(newest)
  }

  /// [thread] as it reads with the messages that wait for its file.
  private static func with(_ waiting: [Waiting], _ thread: Thread) -> Thread {
    var thread = thread
    thread.unread += waiting.filter(\.message.isUnread).count
    if let newest = waiting.map(\.message).max(by: { $0.timestamp < $1.timestamp }),
      newest.timestamp >= thread.lastAt
    {
      thread.lastAt = newest.timestamp
      thread.snippet = snippet(newest)
    }
    return thread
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
    if let name = message.attachment, let folder {
      row["attachmentUri"] = folder.appendingPathComponent(name).absoluteString
      row["attachmentMimeType"] = message.mime
      row["attachmentSizeBytes"] = message.size
    }
    return row
  }

  /// Digits and a leading plus, so a number is one thread however it is
  /// spaced. `00` becomes `+`.
  static func normalize(_ address: String) -> String {
    var value = address.filter { $0.isNumber || $0 == "+" }
    if value.hasPrefix("00") { value = "+" + value.dropFirst(2) }
    if value.isEmpty { return address.lowercased() }
    let plus = value.hasPrefix("+")
    return (plus ? "+" : "") + value.filter(\.isNumber)
  }

  private static func snippet(_ message: Message) -> String {
    let text = [message.body, message.subject ?? "", message.attachment == nil ? "" : "📎"]
      .first { !$0.isEmpty } ?? ""
    return String(text.prefix(200))
  }
}
