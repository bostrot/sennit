// swift-tools-version:5.9
// The extension's pure parts — Megolm, the sealed share, the presentation —
// as a package, so `swift test` runs their tests on a Mac without Xcode, a
// simulator or signing. Xcode does not read this file: the NotificationService
// target compiles `Core/` itself, and Runner compiles NotificationShare.swift.
import PackageDescription

let package = Package(
  name: "NotificationCore",
  platforms: [.macOS(.v13), .iOS(.v16)],
  products: [.library(name: "NotificationCore", targets: ["NotificationCore"])],
  targets: [
    .target(name: "NotificationCore", path: "Core"),
    .testTarget(
      name: "NotificationCoreTests",
      dependencies: ["NotificationCore"],
      path: "Tests/NotificationCoreTests",
      exclude: ["make_megolm_vectors.py"],
      resources: [.copy("megolm_vectors.json"), .copy("quiet_cases.json")]
    ),
  ]
)
