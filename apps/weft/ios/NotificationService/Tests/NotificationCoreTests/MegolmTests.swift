import Foundation
import XCTest

@testable import NotificationCore

/// Against keys and messages vodozemac made (`make_megolm_vectors.py`).
final class MegolmTests: XCTestCase {
  struct Vectors: Decodable {
    let session_id: String
    let export0: String
    let export5: String
    let export300: String
    let messages: [String: String]
  }

  private func vectors() throws -> Vectors {
    let url = try XCTUnwrap(Bundle.module.url(forResource: "megolm_vectors", withExtension: "json"))
    return try JSONDecoder().decode(Vectors.self, from: Data(contentsOf: url))
  }

  private func body(_ plaintext: Data) throws -> String {
    let event = try XCTUnwrap(JSONSerialization.jsonObject(with: plaintext) as? [String: Any])
    let content = try XCTUnwrap(event["content"] as? [String: Any])
    return try XCTUnwrap(content["body"] as? String)
  }

  func testDecryptsEveryIndexFromTheFirst() throws {
    let v = try vectors()
    let session = try Megolm.InboundSession(export: v.export0)
    XCTAssertEqual(session.index, 0)
    XCTAssertEqual(session.sessionId, v.session_id)
    for (index, ciphertext) in v.messages {
      let result = try session.decrypt(ciphertext)
      XCTAssertEqual(result.index, UInt32(index))
      XCTAssertEqual(try body(result.plaintext), "Hallo \(index) 👋")
    }
  }

  func testDecryptsFromALaterExport() throws {
    let v = try vectors()
    let session = try Megolm.InboundSession(export: v.export300)
    XCTAssertEqual(session.index, 300)
    for index in ["65536", "69999"] {
      let result = try session.decrypt(try XCTUnwrap(v.messages[index]))
      XCTAssertEqual(try body(result.plaintext), "Hallo \(index) 👋")
    }
    let five = try Megolm.InboundSession(export: v.export5)
    XCTAssertEqual(try body(five.decrypt(try XCTUnwrap(v.messages["256"])).plaintext), "Hallo 256 👋")
  }

  func testRefusesAMessageBeforeTheKnownIndex() throws {
    let v = try vectors()
    let session = try Megolm.InboundSession(export: v.export300)
    XCTAssertThrowsError(try session.decrypt(try XCTUnwrap(v.messages["299"]))) {
      XCTAssertEqual($0 as? Megolm.Failure, .unknownIndex)
    }
  }

  func testRefusesATamperedMessage() throws {
    let v = try vectors()
    let session = try Megolm.InboundSession(export: v.export0)
    var raw = try XCTUnwrap(Megolm.decodeBase64(try XCTUnwrap(v.messages["1"])))
    raw[raw.count - 64 - 8 - 3] ^= 0x01
    XCTAssertThrowsError(try session.decrypt(Megolm.encodeBase64(raw))) {
      XCTAssertEqual($0 as? Megolm.Failure, .badSignature)
    }
  }

  func testRefusesAKeyFromAnotherSession() throws {
    let v = try vectors()
    let session = try Megolm.InboundSession(export: v.export0)
    var raw = try XCTUnwrap(Megolm.decodeBase64(v.export0))
    raw[raw.count - 1] ^= 0x01
    let other = try Megolm.InboundSession(export: Megolm.encodeBase64(raw))
    XCTAssertNotEqual(other.sessionId, session.sessionId)
    XCTAssertThrowsError(try other.decrypt(try XCTUnwrap(v.messages["0"])))
  }

  func testRefusesGarbage() {
    XCTAssertThrowsError(try Megolm.InboundSession(export: "AAAA"))
    XCTAssertThrowsError(try Megolm.Message(Data([0x03, 0x08])))
  }
}
