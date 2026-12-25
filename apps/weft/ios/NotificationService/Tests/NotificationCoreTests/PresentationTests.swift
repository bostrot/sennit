import Foundation
import XCTest

@testable import NotificationCore

final class PresentationTests: XCTestCase {
  typealias Share = WeftNotificationShare

  let labels = Share.Labels(
    hiddenPreview: "Neue Nachricht", image: "Foto", video: "Video", audio: "Audio",
    voice: "Sprachnachricht", file: "Datei", location: "Standort", sticker: "Sticker",
    poll: "Umfrage")

  func directory(showPreviews: Bool = true, rooms: [String: Share.Room] = [:]) -> Share.Directory {
    Share.Directory(showPreviews: showPreviews, labels: labels, rooms: rooms)
  }

  func message(_ content: [String: Any], type: String = "m.room.message") -> [String: Any] {
    ["type": type, "sender": "@anna:example.org", "content": content]
  }

  func make(
    event: [String: Any], decrypted: [String: Any]? = nil,
    member: PushPresentation.Member? = .init(displayName: "Anna B", avatar: "mxc://x/anna"),
    room: Share.Room? = nil, roomName: String? = nil, roomAvatar: String? = nil,
    directory: Share.Directory?
  ) -> PushPresentation {
    PushPresentation.make(
      roomId: "!r:example.org", event: event, decrypted: decrypted, member: member, room: room,
      roomName: roomName, roomAvatar: roomAvatar, directory: directory, fallbackBody: "New message")
  }

  func testADirectChatIsTitledAndPicturedAsTheAppShowsThePerson() {
    let room = Share.Room(chat: "merged:c1", title: "Anna", avatar: "https://hs/thumb/anna", group: false)
    let p = make(event: message(["msgtype": "m.text", "body": "Hi"]), room: room, directory: directory())
    XCTAssertEqual(p.title, "Anna")
    XCTAssertEqual(p.senderName, "Anna")
    XCTAssertEqual(p.senderAvatar, "https://hs/thumb/anna")
    XCTAssertEqual(p.threadId, "merged:c1")
    XCTAssertEqual(p.body, "Hi")
    XCTAssertFalse(p.isGroup)
    XCTAssertNil(p.groupAvatar)
  }

  func testAMergedContactInAGroupIsWhoTheUserKnows() {
    let room = Share.Room(chat: "g", title: "Garden", avatar: nil, group: true)
    var listed = directory()
    let html = #"Hi <a href="https://matrix.to/#/@mara:example.org">marasample</a>!"#
    let event = message(["msgtype": "m.text", "body": "Hi marasample!", "formatted_body": html])

    var p = make(event: event, room: room, directory: listed)
    XCTAssertEqual(p.senderName, "Anna B")
    XCTAssertEqual(p.body, "Hi marasample!")

    listed.people = [
      "@anna:example.org": Share.Person(name: "Anna", avatar: "https://hs/thumb/anna"),
      "@mara:example.org": Share.Person(name: "Mara"),
    ]
    p = make(event: event, room: room, directory: listed)
    XCTAssertEqual(p.title, "Garden")
    XCTAssertEqual(p.senderName, "Anna")
    XCTAssertEqual(p.senderAvatar, "https://hs/thumb/anna")
    XCTAssertEqual(p.body, "Hi Mara!")
  }

  func testTheChatsOwnSoundIsCarriedThrough() {
    var room = Share.Room(chat: "c", title: "Anna", avatar: nil, group: false)
    XCTAssertNil(make(event: message(["msgtype": "m.text", "body": "Hi"]), room: room, directory: directory()).sound)
    room.sound = "bell-1a2b3c4d.wav"
    let p = make(event: message(["msgtype": "m.text", "body": "Hi"]), room: room, directory: directory())
    XCTAssertEqual(p.sound, "bell-1a2b3c4d.wav")
  }

  func testASoundIsPlayedOnlyWhenItsFileIsThere() throws {
    let folder = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data([1, 2, 3]).write(to: folder.appendingPathComponent("bell-1a2b3c4d.wav"))

    XCTAssertEqual(Share.playableSound("bell-1a2b3c4d.wav", in: folder), "bell-1a2b3c4d.wav")
    XCTAssertNil(Share.playableSound("gone-00000000.wav", in: folder))
    XCTAssertNil(Share.playableSound("../bell-1a2b3c4d.wav", in: folder))
    XCTAssertNil(Share.playableSound(nil, in: folder))
    XCTAssertNil(Share.playableSound("bell-1a2b3c4d.wav", in: nil))
  }

  func testARoomWithoutASoundStillDecodes() throws {
    let json = #"{"chat":"c","title":"Anna","group":false}"#
    let room = try JSONDecoder().decode(Share.Room.self, from: Data(json.utf8))
    XCTAssertNil(room.sound)
  }

  func testAGroupShowsTheMemberAndTheGroupPicture() {
    let room = Share.Room(chat: "!r:example.org", title: "Climbing", avatar: "https://hs/g", group: true)
    let p = make(event: message(["msgtype": "m.text", "body": "Tonight?"]), room: room, directory: directory())
    XCTAssertEqual(p.title, "Climbing")
    XCTAssertEqual(p.senderName, "Anna B")
    XCTAssertEqual(p.senderAvatar, "mxc://x/anna")
    XCTAssertEqual(p.groupAvatar, "https://hs/g")
    XCTAssertTrue(p.isGroup)
  }

  func testAnUnlistedRoomFallsBackToRoomStateAndTheMember() {
    let named = make(
      event: message(["body": "x", "msgtype": "m.text"]), roomName: "Team",
      roomAvatar: "mxc://x/team", directory: nil)
    XCTAssertTrue(named.isGroup)
    XCTAssertEqual(named.title, "Team")
    XCTAssertEqual(named.groupAvatar, "mxc://x/team")
    XCTAssertEqual(named.threadId, "!r:example.org")
    // No directory: the generic text, never the message.
    XCTAssertEqual(named.body, "New message")

    let direct = make(event: message(["body": "x"]), member: nil, directory: nil)
    XCTAssertFalse(direct.isGroup)
    XCTAssertEqual(direct.title, "anna")
  }

  func testPreviewsOffKeepTheNamesAndPicturesAndHideTheText() {
    let room = Share.Room(chat: "c", title: "Anna", avatar: "https://hs/a", group: false)
    let p = make(
      event: message(["msgtype": "m.text", "body": "secret"]), room: room,
      directory: directory(showPreviews: false))
    XCTAssertEqual(p.body, "Neue Nachricht")
    XCTAssertEqual(p.title, "Anna")
    XCTAssertEqual(p.senderAvatar, "https://hs/a")
  }

  func testAnEncryptedEventShowsItsPlaintextOrTheGenericText() {
    let encrypted = message(["algorithm": "m.megolm.v1.aes-sha2"], type: "m.room.encrypted")
    let plain: [String: Any] = ["type": "m.room.message", "content": ["msgtype": "m.text", "body": "decrypted"]]
    XCTAssertEqual(make(event: encrypted, decrypted: plain, directory: directory()).body, "decrypted")
    XCTAssertEqual(make(event: encrypted, decrypted: nil, directory: directory()).body, "New message")
  }

  func testRendersEachKindLikeTheApp() {
    func render(_ content: [String: Any], type: String = "m.room.message") -> String? {
      PushPresentation.render(["type": type, "content": content], labels: labels)
    }
    XCTAssertEqual(render(["msgtype": "m.image", "body": "beach.jpg"]), "Foto · beach.jpg")
    XCTAssertEqual(render(["msgtype": "m.video", "body": ""]), "Video")
    XCTAssertEqual(render(["msgtype": "m.audio", "body": "a.ogg", "org.matrix.msc3245.voice": [:]]), "Sprachnachricht")
    XCTAssertEqual(render(["msgtype": "m.audio", "body": "song.mp3"]), "Audio · song.mp3")
    XCTAssertEqual(render(["msgtype": "m.location", "body": "geo:1,2"]), "Standort")
    XCTAssertEqual(render(["body": "wave"], type: "m.sticker"), "Sticker · wave")
    XCTAssertEqual(
      render(["org.matrix.msc3381.poll.start": ["question": ["body": "Lunch?"]]], type: "org.matrix.msc3381.poll.start"),
      "📊 Lunch?")
    XCTAssertEqual(
      render(["msgtype": "m.text", "body": "* fixed", "m.new_content": ["msgtype": "m.text", "body": "fixed"],
              "m.relates_to": ["rel_type": "m.replace"]]),
      "fixed")
    XCTAssertEqual(
      render(["msgtype": "m.text", "body": "> <@bob:x> question\n> more\n\nanswer"]), "answer")
    XCTAssertNil(render(["membership": "join"], type: "m.room.member"))
  }

  func testTruncatesLongBodies() {
    let long = String(repeating: "a", count: 500)
    let p = make(event: message(["msgtype": "m.text", "body": long]), directory: directory())
    XCTAssertEqual(p.body.count, PushPresentation.maxBodyLength)
    XCTAssertTrue(p.body.hasSuffix("…"))
  }
}

final class ShareTests: XCTestCase {
  func testSealedFilesOpenOnlyWithTheirKey() throws {
    let key = WeftNotificationShare.newFileKey()
    let keys = WeftNotificationShare.RoomKeys(keys: ["s": .init(room: "!r:x", key: "AQ")])
    let sealed = try WeftNotificationShare.seal(keys, key: key)
    XCTAssertNil(sealed.range(of: Data("!r:x".utf8)), "nothing in the clear")
    XCTAssertEqual(try WeftNotificationShare.open(WeftNotificationShare.RoomKeys.self, from: sealed, key: key), keys)
    XCTAssertThrowsError(
      try WeftNotificationShare.open(
        WeftNotificationShare.RoomKeys.self, from: sealed, key: WeftNotificationShare.newFileKey()))
  }

  func testAnUnexpandedKeychainGroupIsNone() {
    XCTAssertNil(WeftNotificationShare.keychainGroup(bundle: Bundle(for: ShareTests.self)))
  }
}
