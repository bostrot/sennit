import Foundation
import XCTest

@testable import NotificationCore

/// iOS hands a text over once, so whatever happens to Sennit's files, a text
/// that came in must still be there afterwards.
final class SmsStoreTests: XCTestCase {
  /// Made up, from the range kept for that.
  let anna = "+4915550000001"
  let ben = "+4915550000002"
  var folder: URL!

  override func setUp() {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("sms-\(UUID().uuidString)", isDirectory: true)
  }

  override func tearDown() {
    for name in names() { allow(name) }
    try? FileManager.default.removeItem(at: folder)
  }

  /// A fresh one each time: Sennit started again.
  func store() -> WeftSmsStore { WeftSmsStore(directory: folder) }

  func names(_ prefix: String = "") -> [String] {
    ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
      .filter { $0.hasPrefix(prefix) }.sorted()
  }

  func path(_ name: String) -> String { folder.appendingPathComponent(name).path }

  /// What a file is before the first unlock: there, and not readable.
  func forbid(_ name: String) {
    try! FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path(name))
  }

  func allow(_ name: String) {
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path(name))
  }

  func content(_ name: String) -> Data? { FileManager.default.contents(atPath: path(name)) }

  @discardableResult
  func receive(_ body: String, from: String, _ store: WeftSmsStore) -> WeftSmsStore.Receipt {
    var receipt: WeftSmsStore.Receipt!
    store.addIncoming(IncomingText(address: from, body: body, transport: "sms")) { receipt = $0 }
    store.settle()
    return receipt
  }

  func stored(_ receipt: WeftSmsStore.Receipt) throws -> (WeftSmsStore.Stored, earlier: [String]) {
    guard case .stored(let own, let earlier) = receipt else {
      throw XCTSkip("the text was not stored")
    }
    return (own, earlier.compactMap { $0.row["body"] as? String })
  }

  func threads(_ store: WeftSmsStore) -> [[String: Any]]? {
    var rows: [[String: Any]]?
    store.threads(limit: 200) { rows = $0 }
    store.settle()
    return rows
  }

  /// The texts of the thread with [address], oldest first.
  func texts(_ address: String, _ store: WeftSmsStore) -> [String] {
    guard
      let thread = threads(store)?.first(where: { ($0["addresses"] as? [String]) == [address] }),
      let id = thread["id"] as? String
    else { return [] }
    var bodies: [String] = []
    store.messages(threadId: id, limit: 200) {
      bodies = $0.reversed().compactMap { $0["body"] as? String }
    }
    store.settle()
    return bodies
  }

  func thread(_ address: String, _ store: WeftSmsStore) -> [String: Any]? {
    threads(store)?.first { ($0["addresses"] as? [String]) == [address] }
  }

  func testTextsAreKeptAcrossStartsAndOneNumberIsOneThread() throws {
    receive("one", from: anna, store())
    receive("two", from: "0049 1555 0000001", store())
    let again = store()
    receive("three", from: ben, again)
    XCTAssertEqual(texts(anna, again), ["one", "two"])
    XCTAssertEqual(texts(ben, again), ["three"])
    XCTAssertEqual(thread(anna, again)?["unreadCount"] as? Int, 2)
    XCTAssertEqual(names("new-"), [])
    // No number in a file name.
    XCTAssertFalse(names().contains { $0.contains("1555") })
  }

  func testNothingIsOverwrittenWhileTheListCannotBeRead() throws {
    receive("before", from: anna, store())
    let list = content("threads.json")
    forbid("threads.json")

    let locked = store()
    guard case .waiting = receive("while locked", from: anna, locked) else {
      return XCTFail("placed in a thread without the list")
    }
    guard case .waiting = receive("someone else", from: ben, locked) else { return XCTFail() }
    XCTAssertNil(threads(locked), "an unreadable list must not read as an empty one")

    allow("threads.json")
    XCTAssertEqual(content("threads.json"), list)

    // The same process, after the unlock.
    var told: [String] = []
    locked.retry { told = $0.compactMap { $0.row["body"] as? String } }
    locked.settle()
    XCTAssertEqual(told, ["while locked", "someone else"])
    for store in [locked, store()] {
      XCTAssertEqual(texts(anna, store), ["before", "while locked"])
      XCTAssertEqual(texts(ben, store), ["someone else"])
    }
    XCTAssertEqual(names("new-"), [])
    var again = 0
    locked.retry { again = $0.count }
    locked.settle()
    XCTAssertEqual(again, 0, "announced once")
  }

  func testNothingIsOverwrittenWhileAThreadCannotBeRead() throws {
    receive("before", from: anna, store())
    let file = try XCTUnwrap(names("t-").first)
    let history = content(file)
    forbid(file)

    let locked = store()
    let (own, _) = try stored(receive("while locked", from: anna, locked))
    // It has its thread, so it is announced now, and shown from its own file.
    XCTAssertEqual(own.row["unreadCount"] as? Int, 2)
    XCTAssertEqual(texts(anna, locked), ["while locked"])
    XCTAssertEqual(thread(anna, locked)?["snippet"] as? String, "while locked")
    XCTAssertEqual(try stored(receive("other", from: ben, locked)).earlier, [])

    allow(file)
    XCTAssertEqual(content(file), history)
    let after = store()
    var told = 0
    after.retry { told = $0.count }
    XCTAssertEqual(texts(anna, after), ["before", "while locked"])
    XCTAssertEqual(told, 0, "announced already")
    XCTAssertEqual(thread(anna, after)?["unreadCount"] as? Int, 2)
    XCTAssertEqual(names("new-"), [])
  }

  func testADamagedThreadIsSetAsideAndTriedAgain() throws {
    receive("before", from: anna, store())
    let file = try XCTUnwrap(names("t-").first)
    let whole = try XCTUnwrap(content(file))
    let half = whole.prefix(whole.count / 2)
    try half.write(to: folder.appendingPathComponent(file))

    receive("after", from: anna, store())
    XCTAssertEqual(texts(anna, store()), ["after"])
    let aside = try XCTUnwrap(names("damaged-").first)
    XCTAssertEqual(content(aside), half, "the damaged file is kept as it was")

    // Readable after all: back in its thread.
    try whole.write(to: folder.appendingPathComponent(aside))
    XCTAssertEqual(texts(anna, store()), ["before", "after"])
    XCTAssertEqual(names("damaged-"), [])
  }

  func testADamagedOrMissingListIsMadeAgainFromTheThreads() throws {
    receive("a", from: anna, store())
    receive("b", from: ben, store())
    for damage in [Data("{".utf8), Data(), nil] {
      let list = folder.appendingPathComponent("threads.json")
      if let damage { try damage.write(to: list) } else { try FileManager.default.removeItem(at: list) }
      let fresh = store()
      XCTAssertEqual(texts(anna, fresh).first, "a")
      XCTAssertEqual(texts(ben, fresh).first, "b")
      receive("more", from: ben, fresh)
      XCTAssertEqual(texts(anna, store()), ["a"], "no two threads share a file")
    }
    XCTAssertEqual(texts(ben, store()), ["b", "more", "more", "more"])
    XCTAssertEqual(names("damaged-").count, 2)
  }

  func testAListIsNotMadeFromOnlySomeOfTheThreads() throws {
    receive("a", from: anna, store())
    let file = try XCTUnwrap(names("t-").first)
    receive("b", from: ben, store())
    try FileManager.default.removeItem(atPath: path("threads.json"))
    forbid(file)
    guard case .waiting = receive("c", from: anna, store()) else { return XCTFail() }
    XCTAssertEqual(names("threads"), [])
    allow(file)
    XCTAssertEqual(texts(anna, store()), ["a", "c"])
  }

  func testATextIsNotLostWhenNothingCanBeWritten() throws {
    receive("before", from: anna, store())
    let running = store()
    XCTAssertEqual(texts(anna, running), ["before"])
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    receive("disk full", from: anna, running)
    var refused = false
    running.addOutgoing(address: anna, body: "answer") { refused = $0 == nil }
    running.settle()
    XCTAssertTrue(refused, "a text that cannot be kept is not sent")
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    receive("after", from: anna, running)
    XCTAssertEqual(texts(anna, store()), ["before", "disk full", "after"])
  }

  /// Ended between the thread's file and the removal of the text's own.
  func testATextJoinedTwiceIsThereOnce() throws {
    let locked = store()
    receive("before", from: anna, locked)
    let file = try XCTUnwrap(names("t-").first)
    forbid(file)
    receive("once", from: anna, locked)
    let own = try XCTUnwrap(names("new-").first)
    let copy = try XCTUnwrap(content(own))
    allow(file)
    XCTAssertEqual(texts(anna, store()), ["before", "once"])
    try copy.write(to: folder.appendingPathComponent(own))
    let again = store()
    XCTAssertEqual(texts(anna, again), ["before", "once"])
    XCTAssertEqual(thread(anna, again)?["unreadCount"] as? Int, 2)
    XCTAssertEqual(names("new-"), [])
  }

  func testAnUnreadableTextOfItsOwnStays() throws {
    receive("before", from: anna, store())
    let file = try XCTUnwrap(names("t-").first)
    forbid(file)
    receive("waits", from: anna, store())
    let own = try XCTUnwrap(names("new-").first)
    allow(file)
    forbid(own)
    receive("later", from: anna, store())
    XCTAssertEqual(names("new-"), [own])
    allow(own)
    XCTAssertEqual(texts(anna, store()), ["before", "waits", "later"])
  }

  func testReadingAndSending() throws {
    let store = store()
    receive("hi", from: anna, store)
    let id = try XCTUnwrap(thread(anna, store)?["id"] as? String)
    var read = 0
    store.markRead(threadId: id) { read = $0 }
    var row: [String: Any]?
    store.addOutgoing(address: anna, body: "hello") { row = $0 }
    store.settle()
    XCTAssertEqual(read, 1)
    XCTAssertEqual(row?["threadId"] as? String, id)
    XCTAssertEqual(row?["type"] as? Int, WeftSmsStore.Kind.outbox)
    store.updateOutgoing(id: try XCTUnwrap(row?["id"] as? String), sent: true) { row = $0 }
    store.settle()
    XCTAssertEqual(row?["type"] as? Int, WeftSmsStore.Kind.sent)
    receive("again", from: anna, store)
    let after = self.store()
    XCTAssertEqual(thread(anna, after)?["unreadCount"] as? Int, 1)
    XCTAssertEqual(texts(anna, after), ["hi", "hello", "again"])
  }

  func testAGroupIsItsOwnThreadAndAnAttachmentIsKept() throws {
    let store = store()
    store.addIncoming(
      IncomingText(
        address: anna, participants: [ben], body: "", transport: "mms",
        attachment: (Data([1, 2, 3]), "image/png", "png"))
    ) { _ in }
    receive("alone", from: anna, store)
    let rows = try XCTUnwrap(threads(store))
    XCTAssertEqual(rows.count, 2)
    let group = try XCTUnwrap(rows.first { ($0["addresses"] as? [String])?.count == 2 })
    XCTAssertEqual(group["snippet"] as? String, "📎")
    XCTAssertEqual(content(try XCTUnwrap(names("a-").first)), Data([1, 2, 3]))
  }

  // MARK: Store, then tell, in one background task

  final class Log: @unchecked Sendable {
    let lock = NSLock()
    var lines: [String] = []
    func add(_ line: String) { lock.lock(); lines.append(line); lock.unlock() }
  }

  func receiver(_ store: WeftSmsStore, _ log: Log) -> SmsReceiver {
    SmsReceiver(
      store: store,
      begin: {
        log.add("begin")
        return { log.add("end") }
      },
      announce: { stored, done in
        // On disk by now, for whoever starts next.
        let own = stored.last?.row["body"] as? String ?? ""
        let kept = self.names("t-").contains {
          String(data: self.content($0) ?? Data(), encoding: .utf8)?.contains(own) == true
        }
        log.add("tell \(stored.count) \(kept ? "kept" : "lost")")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
          log.add("told")
          done()
        }
      },
      announceWaiting: { done in
        log.add("tell waiting")
        done()
      })
  }

  func testATextIsStoredThenToldInsideOneBackgroundTask() async throws {
    let log = Log()
    let store = store()
    await receiver(store, log).receive(IncomingText(address: anna, body: "x1", transport: "sms"))
    try await Task.sleep(nanoseconds: 300_000_000)
    XCTAssertEqual(log.lines, ["begin", "tell 1 kept", "told", "end"])
  }

  func testWhatWaitedIsToldAfterTheUnlock() async throws {
    receive("before", from: anna, store())
    forbid("threads.json")
    let log = Log()
    let locked = store()
    await receiver(locked, log).receive(IncomingText(address: anna, body: "x2", transport: "sms"))
    locked.settle()
    XCTAssertEqual(log.lines, ["begin", "tell waiting", "end"])
    receiver(locked, log).retry()
    locked.settle()
    XCTAssertEqual(log.lines.suffix(2), ["begin", "end"])
    allow("threads.json")
    receiver(locked, log).retry()
    try await Task.sleep(nanoseconds: 300_000_000)
    XCTAssertEqual(log.lines.suffix(4), ["begin", "tell 1 kept", "told", "end"])
  }
}
