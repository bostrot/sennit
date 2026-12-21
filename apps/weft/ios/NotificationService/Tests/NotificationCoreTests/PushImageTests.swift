import CryptoKit
import Foundation
import XCTest

@testable import NotificationCore

final class PushImageTests: XCTestCase {
  let key = Data((0..<32).map { UInt8($0) })
  let iv = Data((0..<8).map { UInt8($0 + 100) } + Array(repeating: UInt8(0), count: 8))

  func b64(_ data: Data) -> String { Megolm.encodeBase64(data) }

  func encryptedFile(_ url: String, hash: Data = Data(repeating: 7, count: 32)) -> [String: Any] {
    [
      "url": url, "iv": b64(iv), "hashes": ["sha256": b64(hash)],
      "key": ["kty": "oct", "alg": "A256CTR", "k": b64(key).replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_"), "ext": true],
    ]
  }

  func testAPlainPhotoIsScaledByTheHomeserverFromItsThumbnail() {
    let content: [String: Any] = [
      "msgtype": "m.image", "body": "beach.jpg", "url": "mxc://hs/full",
      "info": ["thumbnail_url": "mxc://hs/thumb", "size": 5_000_000],
    ]
    XCTAssertEqual(
      PushImage.source(type: "m.room.message", content: content, showImages: true),
      .plain(mxc: "mxc://hs/thumb"))
    // No thumbnail: the homeserver thumbnails the photo itself.
    XCTAssertEqual(
      PushImage.source(
        type: "m.room.message", content: ["msgtype": "m.image", "url": "mxc://hs/full"],
        showImages: true),
      .plain(mxc: "mxc://hs/full"))
  }

  func testAnEncryptedPhotoUsesItsEncryptedThumbnail() {
    let content: [String: Any] = [
      "msgtype": "m.image", "file": encryptedFile("mxc://hs/full"),
      "info": ["thumbnail_file": encryptedFile("mxc://hs/thumb"), "size": 5_000_000],
    ]
    guard case .encrypted(let mxc, let k, let i, _)? =
      PushImage.source(type: "m.room.message", content: content, showImages: true)
    else { return XCTFail("no source") }
    XCTAssertEqual(mxc, "mxc://hs/thumb")
    XCTAssertEqual(k, key)
    XCTAssertEqual(i, iv)
  }

  func testAnEncryptedPhotoWithoutThumbnailIsFetchedOnlyWhenSmall() {
    func content(size: Int) -> [String: Any] {
      ["msgtype": "m.image", "file": encryptedFile("mxc://hs/full"), "info": ["size": size]]
    }
    XCTAssertNotNil(
      PushImage.source(type: "m.room.message", content: content(size: 40_000), showImages: true))
    XCTAssertNil(
      PushImage.source(type: "m.room.message", content: content(size: 9_000_000), showImages: true))
  }

  func testStickersAndGifsShowButVideosAndFilesDoNot() {
    XCTAssertNotNil(
      PushImage.source(type: "m.sticker", content: ["url": "mxc://hs/s"], showImages: true))
    let gif: [String: Any] = [
      "msgtype": "m.video", "url": "mxc://hs/v",
      "info": ["fi.mau.gif": true, "thumbnail_url": "mxc://hs/frame"],
    ]
    XCTAssertEqual(
      PushImage.source(type: "m.room.message", content: gif, showImages: true),
      .plain(mxc: "mxc://hs/frame"))
    let video: [String: Any] = [
      "msgtype": "m.video", "url": "mxc://hs/v", "info": ["thumbnail_url": "mxc://hs/frame"],
    ]
    XCTAssertNil(PushImage.source(type: "m.room.message", content: video, showImages: true))
    XCTAssertNil(
      PushImage.source(
        type: "m.room.message", content: ["msgtype": "m.file", "url": "mxc://hs/f"],
        showImages: true))
  }

  func testNothingWhenPicturesAreOffOrTheSenderHidItAsASpoiler() {
    let photo: [String: Any] = ["msgtype": "m.image", "url": "mxc://hs/full"]
    XCTAssertNil(PushImage.source(type: "m.room.message", content: photo, showImages: false))
    var spoiler = photo
    spoiler["page.codeberg.everypizza.msc4193.spoiler"] = true
    XCTAssertNil(PushImage.source(type: "m.room.message", content: spoiler, showImages: true))
  }

  func testDecryptsAesCtrAndRefusesAFileWithTheWrongHash() {
    let plain = Data([0xff, 0xd8, 0xff, 0xe0] + (0..<1000).map { UInt8($0 % 251) })
    // CTR is its own inverse: "decrypting" the plaintext encrypts it.
    let cipher = PushImage.decrypt(
      plain, key: key, iv: iv, sha256: Data(SHA256.hash(data: plain)))!
    XCTAssertNotEqual(cipher, plain)
    XCTAssertEqual(
      PushImage.decrypt(cipher, key: key, iv: iv, sha256: Data(SHA256.hash(data: cipher))), plain)
    XCTAssertNil(PushImage.decrypt(cipher, key: key, iv: iv, sha256: Data(repeating: 0, count: 32)))
  }

  func testReadsThePictureTypeFromTheBytes() {
    XCTAssertEqual(PushImage.fileExtension(Data([0xff, 0xd8, 0xff, 0xe0])), "jpg")
    XCTAssertEqual(PushImage.fileExtension(Data([0x89, 0x50, 0x4e, 0x47, 0x0d])), "png")
    XCTAssertEqual(PushImage.fileExtension(Data("GIF89a".utf8)), "gif")
    XCTAssertEqual(PushImage.fileExtension(Data("RIFF\0\0\0\0WEBPVP8 ".utf8)), "webp")
    XCTAssertNil(PushImage.fileExtension(Data("<html>".utf8)))
  }

  func testAnOlderDirectoryWithoutTheFlagShowsNoPictures() throws {
    let json = #"{"showPreviews":true,"labels":{"hiddenPreview":"x","image":"x","video":"x","audio":"x","voice":"x","file":"x","location":"x","sticker":"x","poll":"x"},"rooms":{}}"#
    let directory = try JSONDecoder().decode(
      WeftNotificationShare.Directory.self, from: Data(json.utf8))
    XCTAssertNil(directory.showImages)
  }
}
