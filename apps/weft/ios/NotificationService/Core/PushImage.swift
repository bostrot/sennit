import CommonCrypto
import CryptoKit
import Foundation

/// The picture a photo, sticker or GIF notification shows, as Android shows it
/// (`notificationShowsImage` in `notification_images.dart`): the message's
/// thumbnail, decrypted on the device for an encrypted room.
///
/// Pure apart from nothing: what to fetch is decided from the event alone, and
/// decrypting is a function of bytes, so both are tested without a network.
enum PushImage {
  /// Largest picture a notification carries; a thumbnail is tens of kilobytes.
  static let maxBytes = 1024 * 1024

  /// Where the picture is.
  enum Source: Equatable {
    /// Unencrypted media: the homeserver scales it, by `mxc://` URI.
    case plain(mxc: String)
    /// An encrypted file (`EncryptedFile`): fetched whole and decrypted here.
    case encrypted(mxc: String, key: Data, iv: Data, sha256: Data)
  }

  /// What to fetch for [content] — the decrypted content of an encrypted
  /// event, the plain one otherwise — or nil when the notification shows no
  /// picture: not a photo, sticker or GIF, previews or pictures off, or the
  /// sender marked it as a spoiler.
  static func source(type: String?, content: [String: Any]?, showImages: Bool) -> Source? {
    guard showImages, var content else { return nil }
    // An edit notifies with what the message says now.
    if let relation = content["m.relates_to"] as? [String: Any],
      relation["rel_type"] as? String == "m.replace",
      let replacement = content["m.new_content"] as? [String: Any]
    {
      content = replacement
    }
    if content["page.codeberg.everypizza.msc4193.spoiler"] as? Bool == true
      || content["m.spoiler"] as? Bool == true
    {
      return nil
    }
    let info = content["info"] as? [String: Any] ?? [:]
    let isPicture: Bool
    switch (type, content["msgtype"] as? String) {
    case ("m.sticker", _), ("m.room.message", "m.image"):
      isPicture = true
    case ("m.room.message", "m.video"):
      // A GIF sent as a looping video (WhatsApp's way): its thumbnail is a
      // frame of it. A real video is not shown.
      isPicture =
        info["fi.mau.gif"] as? Bool == true
        || (info["fi.mau.loop"] as? Bool == true && info["fi.mau.autoplay"] as? Bool == true)
    default:
      isPicture = false
    }
    guard isPicture else { return nil }

    // The thumbnail first; the file itself only when it is a picture and
    // small enough to be one.
    let fileIsSmall = (info["size"] as? Int).map { $0 <= maxBytes } ?? false
    let fileIsPicture = (content["msgtype"] as? String) != "m.video"
    if let file = info["thumbnail_file"] as? [String: Any], let source = encrypted(file) {
      return source
    }
    if let url = info["thumbnail_url"] as? String, url.hasPrefix("mxc://") {
      return .plain(mxc: url)
    }
    if let file = content["file"] as? [String: Any] {
      return fileIsPicture && fileIsSmall ? encrypted(file) : nil
    }
    if let url = content["url"] as? String, url.hasPrefix("mxc://"), fileIsPicture {
      // The homeserver makes the thumbnail.
      return .plain(mxc: url)
    }
    return nil
  }

  private static func encrypted(_ file: [String: Any]) -> Source? {
    guard let url = file["url"] as? String, url.hasPrefix("mxc://"),
      let jwk = file["key"] as? [String: Any], let k = jwk["k"] as? String,
      let key = Megolm.decodeBase64(k), key.count == 32,
      let ivText = file["iv"] as? String, let iv = Megolm.decodeBase64(ivText), iv.count == 16,
      let hashes = file["hashes"] as? [String: Any], let hashText = hashes["sha256"] as? String,
      let hash = Megolm.decodeBase64(hashText)
    else { return nil }
    return .encrypted(mxc: url, key: key, iv: iv, sha256: hash)
  }

  /// [ciphertext] decrypted with AES-256-CTR, after checking it is the file
  /// the sender hashed; nil when it is not.
  static func decrypt(_ ciphertext: Data, key: Data, iv: Data, sha256: Data) -> Data? {
    guard Data(SHA256.hash(data: ciphertext)) == sha256 else { return nil }
    var cryptor: CCCryptorRef?
    let created = key.withUnsafeBytes { keyBytes in
      iv.withUnsafeBytes { ivBytes in
        CCCryptorCreateWithMode(
          CCOperation(kCCDecrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
          CCPadding(ccNoPadding), ivBytes.baseAddress, keyBytes.baseAddress, key.count,
          nil, 0, 0, CCModeOptions(kCCModeOptionCTR_BE), &cryptor)
      }
    }
    guard created == kCCSuccess, let cryptor else { return nil }
    defer { CCCryptorRelease(cryptor) }
    var output = Data(count: ciphertext.count)
    var written = 0
    let status = output.withUnsafeMutableBytes { out in
      ciphertext.withUnsafeBytes { input in
        CCCryptorUpdate(
          cryptor, input.baseAddress, ciphertext.count, out.baseAddress, ciphertext.count,
          &written)
      }
    }
    guard status == kCCSuccess, written == ciphertext.count else { return nil }
    return output
  }

  /// The file extension iOS needs to recognise [data] as a picture, read from
  /// its first bytes; nil when it is not one.
  static func fileExtension(_ data: Data) -> String? {
    let bytes = [UInt8](data.prefix(12))
    func starts(_ magic: [UInt8], at offset: Int = 0) -> Bool {
      bytes.count >= offset + magic.count && Array(bytes[offset..<offset + magic.count]) == magic
    }
    if starts([0xff, 0xd8, 0xff]) { return "jpg" }
    if starts([0x89, 0x50, 0x4e, 0x47]) { return "png" }
    if starts([0x47, 0x49, 0x46, 0x38]) { return "gif" }
    if starts([0x52, 0x49, 0x46, 0x46]), starts([0x57, 0x45, 0x42, 0x50], at: 8) { return "webp" }
    return nil
  }
}
