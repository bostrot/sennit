import CommonCrypto
import CryptoKit
import Foundation

/// Megolm decryption, read-only, for the notification service extension.
///
/// The extension cannot run the app's Matrix client: it lives in a second
/// process with a memory limit of about 24 MB, and the client is a Flutter
/// engine with vodozemac behind it. What it can do is the one operation a
/// notification needs — decrypt a single `m.megolm.v1.aes-sha2` room message —
/// from a room key the app has already received and exported for it
/// (`WeftNotificationShare`). That is the whole of the cryptography here.
///
/// **Why this is safe to do outside the app.** An inbound Megolm session is a
/// hash ratchet that can only be read forwards from the index it was exported
/// at; decrypting message 57 copies the ratchet, advances the copy to 57 and
/// throws it away. Nothing is written back and nothing the app relies on moves.
/// Olm — the to-device channel whose ratchets *do* advance on every message,
/// and which the app must stay the only reader of — is never touched: room keys
/// that arrive while the app is closed are simply not here yet, and the
/// notification falls back to its generic text.
///
/// The format is the one libolm and vodozemac write; see the Megolm spec,
/// `docs/megolm.md` in libolm. Both the MAC and the sender's Ed25519 signature
/// are checked before anything is decrypted.
enum Megolm {
  enum Failure: Error, Equatable {
    case malformedExport
    case malformedMessage
    case unknownIndex
    case badMac
    case badSignature
    case badPadding
  }

  /// A room key as `InboundGroupSession.exportAtFirstKnownIndex` writes it:
  /// version 1, the index, the four ratchet parts, the signing key.
  struct InboundSession {
    let index: UInt32
    let ratchet: [Data]
    let signingKey: Data

    init(export base64: String) throws {
      guard let data = Megolm.decodeBase64(base64), data.count == 1 + 4 + 128 + 32,
        data[data.startIndex] == 0x01
      else { throw Failure.malformedExport }
      let bytes = [UInt8](data)
      index = bytes[1..<5].reduce(0) { $0 << 8 | UInt32($1) }
      ratchet = (0..<4).map { Data(bytes[(5 + $0 * 32)..<(5 + ($0 + 1) * 32)]) }
      signingKey = Data(bytes[133..<165])
    }

    /// The session id: the signing key, unpadded base64. A key is only ever
    /// used for the session the event names.
    var sessionId: String { Megolm.encodeBase64(signingKey) }

    /// Decrypts one `ciphertext` from an `m.room.encrypted` event.
    func decrypt(_ ciphertext: String) throws -> (plaintext: Data, index: UInt32) {
      guard let raw = Megolm.decodeBase64(ciphertext) else { throw Failure.malformedMessage }
      let message = try Message(raw)
      guard message.index >= index else { throw Failure.unknownIndex }

      let key = try Curve25519.Signing.PublicKey(rawRepresentation: signingKey)
      guard key.isValidSignature(message.signature, for: message.signed) else {
        throw Failure.badSignature
      }

      let parts = Megolm.advance(ratchet, from: index, to: message.index)
      let keys = HKDF<SHA256>.deriveKey(
        inputKeyMaterial: SymmetricKey(data: parts.reduce(Data(), +)),
        info: Data("MEGOLM_KEYS".utf8),
        outputByteCount: 80
      ).withUnsafeBytes { Data($0) }
      let aesKey = keys.prefix(32)
      let macKey = keys.dropFirst(32).prefix(32)
      let iv = keys.suffix(16)

      let mac = HMAC<SHA256>.authenticationCode(
        for: message.authenticated, using: SymmetricKey(data: macKey))
      guard Data(mac).prefix(8) == message.mac else { throw Failure.badMac }

      return (try Megolm.aesCbcDecrypt(message.ciphertext, key: aesKey, iv: iv), message.index)
    }
  }

  /// A Megolm message: version 3, a protobuf-style body (index, ciphertext),
  /// an 8-byte truncated MAC, then a 64-byte Ed25519 signature.
  struct Message {
    let index: UInt32
    let ciphertext: Data
    let mac: Data
    let signature: Data
    /// Version and body: what the MAC covers.
    let authenticated: Data
    /// Everything but the signature: what the signature covers.
    let signed: Data

    init(_ data: Data) throws {
      let bytes = [UInt8](data)
      guard bytes.count > 1 + 8 + 64, bytes[0] == 0x03 else { throw Failure.malformedMessage }
      let bodyEnd = bytes.count - 64 - 8
      var position = 1
      var index: UInt32?
      var ciphertext: Data?
      while position < bodyEnd {
        let tag = bytes[position]
        position += 1
        switch tag {
        case 0x08:
          var value: UInt64 = 0
          var shift: UInt64 = 0
          while true {
            guard position < bodyEnd, shift < 35 else { throw Failure.malformedMessage }
            let byte = bytes[position]
            position += 1
            value |= UInt64(byte & 0x7f) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
          }
          guard value <= UInt64(UInt32.max) else { throw Failure.malformedMessage }
          index = UInt32(value)
        case 0x12:
          var length = 0
          var shift = 0
          while true {
            guard position < bodyEnd, shift < 35 else { throw Failure.malformedMessage }
            let byte = bytes[position]
            position += 1
            length |= Int(byte & 0x7f) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
          }
          guard length <= bodyEnd - position else { throw Failure.malformedMessage }
          ciphertext = Data(bytes[position..<(position + length)])
          position += length
        default:
          throw Failure.malformedMessage
        }
      }
      guard let index, let ciphertext, !ciphertext.isEmpty else { throw Failure.malformedMessage }
      self.index = index
      self.ciphertext = ciphertext
      authenticated = Data(bytes[0..<bodyEnd])
      mac = Data(bytes[bodyEnd..<(bodyEnd + 8)])
      signed = Data(bytes[0..<(bodyEnd + 8)])
      signature = Data(bytes[(bodyEnd + 8)...])
    }
  }

  /// Advances a copy of [ratchet] from index [from] to [to], as libolm's
  /// `megolm_advance_to` does: part `j` is rehashed once per step of its byte
  /// of the counter, and on its last step reseeds every part after it.
  static func advance(_ ratchet: [Data], from: UInt32, to: UInt32) -> [Data] {
    var parts = ratchet
    var counter = from
    for j in 0..<4 {
      let shift = UInt32((3 - j) * 8)
      let mask: UInt32 = shift == 32 ? 0 : ~UInt32(0) << shift
      var steps = Int(((to >> shift) &- (counter >> shift)) & 0xff)
      if steps == 0 { continue }
      while steps > 1 {
        parts[j] = rehash(parts[j], seed: UInt8(j))
        steps -= 1
      }
      for k in stride(from: 3, through: j, by: -1) {
        parts[k] = rehash(parts[j], seed: UInt8(k))
      }
      counter = to & mask
    }
    return parts
  }

  private static func rehash(_ key: Data, seed: UInt8) -> Data {
    Data(HMAC<SHA256>.authenticationCode(for: Data([seed]), using: SymmetricKey(data: key)))
  }

  static func aesCbcDecrypt(_ ciphertext: Data, key: Data, iv: Data) throws -> Data {
    guard ciphertext.count % kCCBlockSizeAES128 == 0 else { throw Failure.badPadding }
    var output = Data(count: ciphertext.count + kCCBlockSizeAES128)
    var written = 0
    let capacity = output.count
    let status = output.withUnsafeMutableBytes { out in
      ciphertext.withUnsafeBytes { input in
        key.withUnsafeBytes { keyBytes in
          iv.withUnsafeBytes { ivBytes in
            CCCrypt(
              CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES),
              CCOptions(kCCOptionPKCS7Padding),
              keyBytes.baseAddress, key.count, ivBytes.baseAddress,
              input.baseAddress, ciphertext.count,
              out.baseAddress, capacity, &written)
          }
        }
      }
    }
    guard status == kCCSuccess else { throw Failure.badPadding }
    return output.prefix(written)
  }

  /// Matrix writes unpadded base64; Foundation wants padding.
  static func decodeBase64(_ string: String) -> Data? {
    var text = string.trimmingCharacters(in: .whitespacesAndNewlines)
    text = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    let remainder = text.count % 4
    if remainder == 1 { return nil }
    if remainder > 0 { text += String(repeating: "=", count: 4 - remainder) }
    return Data(base64Encoded: text)
  }

  static func encodeBase64(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "=", with: "")
  }
}
