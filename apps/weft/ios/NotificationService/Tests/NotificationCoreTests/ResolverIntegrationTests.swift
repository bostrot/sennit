import CommonCrypto
import CryptoKit
import Foundation
import XCTest

@testable import NotificationCore

/// `PushResolver` against a real homeserver: the event fetched, decrypted, the
/// member and the room looked up, the pictures downloaded and cached.
///
/// Skipped unless `SENNIT_NSE_HOMESERVER` names a throwaway Synapse with open
/// registration — the one `tooling/docker` starts for the integration tests:
///
///     SENNIT_NSE_HOMESERVER=http://localhost:8008 swift test
///
/// The room key is made here and the message encrypted with it by the small
/// encryptor below. That is not circular: the decryptor is pinned to vodozemac
/// by `MegolmTests`; this checks the rest of the path around it.
final class ResolverIntegrationTests: XCTestCase {
  var homeserver: String!

  override func setUpWithError() throws {
    guard let server = ProcessInfo.processInfo.environment["SENNIT_NSE_HOMESERVER"] else {
      throw XCTSkip("SENNIT_NSE_HOMESERVER is not set")
    }
    homeserver = server
  }

  // MARK: The homeserver

  func api(
    _ method: String, _ path: String, token: String? = nil, body: Any? = nil,
    data: Data? = nil, contentType: String = "application/json"
  ) async throws -> [String: Any] {
    var request = URLRequest(url: URL(string: homeserver + path)!)
    request.httpMethod = method
    if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    if let body {
      request.httpBody = try JSONSerialization.data(withJSONObject: body)
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    } else if let data {
      request.httpBody = data
      request.setValue(contentType, forHTTPHeaderField: "Content-Type")
    }
    let (out, response) = try await URLSession.shared.data(for: request)
    let status = (response as! HTTPURLResponse).statusCode
    XCTAssert(status == 200, "\(method) \(path): \(status) \(String(decoding: out, as: UTF8.self))")
    return (try? JSONSerialization.jsonObject(with: out) as? [String: Any]) ?? [:]
  }

  func register(_ name: String) async throws -> (id: String, token: String) {
    let user = "\(name)\(UInt32.random(in: 0...UInt32.max))"
    let out = try await api(
      "POST", "/_matrix/client/v3/register",
      body: [
        "username": user, "password": UUID().uuidString,
        "auth": ["type": "m.login.dummy"], "inhibit_login": false,
      ])
    return (out["user_id"] as! String, out["access_token"] as! String)
  }

  func path(_ segment: String) -> String {
    segment.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
  }

  func send(_ room: String, _ type: String, _ content: [String: Any], token: String) async throws
    -> String
  {
    try await api(
      "PUT", "/_matrix/client/v3/rooms/\(path(room))/send/\(type)/\(UUID().uuidString)",
      token: token, body: content)["event_id"] as! String
  }

  /// A 2x2 PNG.
  let png = Data(
    base64Encoded:
      "iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAFklEQVQI12P8z8DAwMDAxMDAwMDAAAANHQEDasKb6QAAAABJRU5ErkJggg=="
  )!

  // MARK: The test

  func testResolvesAGroupMessageWithItsKeyAndPictures() async throws {
    let me = try await register("me")
    let anna = try await register("anna")

    let mxc = try await api(
      "POST", "/_matrix/media/v3/upload?filename=a.png", token: anna.token, data: png,
      contentType: "image/png")["content_uri"] as! String
    _ = try await api(
      "PUT", "/_matrix/client/v3/profile/\(path(anna.id))/displayname", token: anna.token,
      body: ["displayname": "Anna B"])
    _ = try await api(
      "PUT", "/_matrix/client/v3/profile/\(path(anna.id))/avatar_url", token: anna.token,
      body: ["avatar_url": mxc])

    let room = try await api(
      "POST", "/_matrix/client/v3/createRoom", token: me.token,
      body: ["name": "Climbing", "invite": [anna.id], "initial_state": [
        ["type": "m.room.avatar", "state_key": "", "content": ["url": mxc]]
      ]])["room_id"] as! String
    _ = try await api(
      "POST", "/_matrix/client/v3/join/\(path(room))", token: anna.token, body: [:])

    let outbound = TestOutboundSession()
    let plaintext: [String: Any] = [
      "type": "m.room.message", "room_id": room,
      "content": ["msgtype": "m.text", "body": "Tonight at 7?"],
    ]
    let encrypted = try await send(
      room, "m.room.encrypted",
      [
        "algorithm": "m.megolm.v1.aes-sha2", "sender_key": "x", "device_id": "D",
        "session_id": outbound.sessionId,
        "ciphertext": try outbound.encrypt(JSONSerialization.data(withJSONObject: plaintext)),
      ], token: anna.token)
    let plain = try await send(
      room, "m.room.message", ["msgtype": "m.image", "body": "wall.jpg"], token: anna.token)

    let labels = WeftNotificationShare.Labels(
      hiddenPreview: "New message", image: "Photo", video: "Video", audio: "Audio",
      voice: "Voice message", file: "File", location: "Location", sticker: "Sticker", poll: "Poll")
    var showPreviews = true
    let cache = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString, isDirectory: true)
    defer { try? FileManager.default.removeItem(at: cache) }
    let resolver = PushResolver(
      session: .init(
        homeserver: homeserver, userId: me.id, accessToken: me.token,
        fileKey: WeftNotificationShare.newFileKey()),
      directory: { .init(showPreviews: showPreviews, labels: labels, rooms: [:]) },
      roomKeys: { .init(keys: [outbound.sessionId: .init(room: room, key: outbound.export)]) },
      avatarCache: cache)

    let decryptedResult = await resolver.resolve(roomId: room, eventId: encrypted, fallbackBody: "fallback")
    let decrypted = try XCTUnwrap(decryptedResult)
    XCTAssertEqual(decrypted.presentation.body, "Tonight at 7?")
    XCTAssertEqual(decrypted.presentation.title, "Climbing")
    XCTAssertEqual(decrypted.presentation.senderName, "Anna B")
    XCTAssertTrue(decrypted.presentation.isGroup)
    XCTAssertEqual(decrypted.senderImage?.isEmpty, false)
    XCTAssertEqual(decrypted.groupImage?.isEmpty, false)
    XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: cache.path).count, 1,
      "one picture, fetched once, cached once")

    let imageResult = await resolver.resolve(roomId: room, eventId: plain, fallbackBody: "fallback")
    let image = try XCTUnwrap(imageResult)
    XCTAssertEqual(image.presentation.body, "Photo · wall.jpg")

    // Previews off: the names and pictures stay, the words go.
    showPreviews = false
    let hiddenResult = await resolver.resolve(roomId: room, eventId: encrypted, fallbackBody: "fallback")
    let hidden = try XCTUnwrap(hiddenResult)
    XCTAssertEqual(hidden.presentation.body, "New message")
    XCTAssertEqual(hidden.presentation.senderName, "Anna B")
    XCTAssertNotNil(hidden.senderImage)

    // A key that is not here: the generic text, still with the sender.
    showPreviews = true
    let keyless = PushResolver(
      session: .init(
        homeserver: homeserver, userId: me.id, accessToken: me.token,
        fileKey: WeftNotificationShare.newFileKey()),
      directory: { .init(showPreviews: true, labels: labels, rooms: [:]) },
      roomKeys: { nil }, avatarCache: nil)
    let genericResult = await keyless.resolve(roomId: room, eventId: encrypted, fallbackBody: "fallback")
    let generic = try XCTUnwrap(genericResult)
    XCTAssertEqual(generic.presentation.body, "fallback")
    XCTAssertEqual(generic.presentation.senderName, "Anna B")

    // An expired or revoked token: nothing resolved, and the caller shows its
    // fallback rather than nothing.
    let signedOut = PushResolver(
      session: .init(
        homeserver: homeserver, userId: me.id, accessToken: "revoked",
        fileKey: WeftNotificationShare.newFileKey()),
      directory: { nil }, roomKeys: { nil }, avatarCache: nil)
    let none = await signedOut.resolve(roomId: room, eventId: encrypted, fallbackBody: "x")
    XCTAssertNil(none)
  }
}

/// Just enough of a Megolm sender to put one message on a homeserver.
struct TestOutboundSession {
  let ratchet = (0..<4).map { _ in Data((0..<32).map { _ in UInt8.random(in: 0...255) }) }
  let signing = Curve25519.Signing.PrivateKey()

  var sessionId: String { Megolm.encodeBase64(signing.publicKey.rawRepresentation) }

  /// `exportAtFirstKnownIndex` at index 0.
  var export: String {
    Megolm.encodeBase64(
      Data([0x01, 0, 0, 0, 0]) + ratchet.reduce(Data(), +) + signing.publicKey.rawRepresentation)
  }

  func encrypt(_ plaintext: Data, index: UInt32 = 0) throws -> String {
    let parts = Megolm.advance(ratchet, from: 0, to: index)
    let keys = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: parts.reduce(Data(), +)),
      info: Data("MEGOLM_KEYS".utf8), outputByteCount: 80
    ).withUnsafeBytes { Data($0) }
    var ciphertext = Data(count: plaintext.count + kCCBlockSizeAES128)
    var written = 0
    let capacity = ciphertext.count
    let key = keys.prefix(32)
    let iv = keys.suffix(16)
    _ = ciphertext.withUnsafeMutableBytes { out in
      plaintext.withUnsafeBytes { input in
        key.withUnsafeBytes { k in
          iv.withUnsafeBytes { v in
            CCCrypt(
              CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
              k.baseAddress, 32, v.baseAddress, input.baseAddress, plaintext.count,
              out.baseAddress, capacity, &written)
          }
        }
      }
    }
    ciphertext = ciphertext.prefix(written)
    func varint(_ value: Int) -> Data {
      var value = value
      var out = Data()
      repeat {
        var byte = UInt8(value & 0x7f)
        value >>= 7
        if value > 0 { byte |= 0x80 }
        out.append(byte)
      } while value > 0
      return out
    }
    var message = Data([0x03, 0x08]) + varint(Int(index)) + Data([0x12])
    message += varint(ciphertext.count) + ciphertext
    let mac = Data(
      HMAC<SHA256>.authenticationCode(
        for: message, using: SymmetricKey(data: keys.dropFirst(32).prefix(32)))
    ).prefix(8)
    message += mac
    message += try signing.signature(for: message)
    return Megolm.encodeBase64(message)
  }
}
