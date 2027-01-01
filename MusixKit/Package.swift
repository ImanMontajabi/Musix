// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "MusixKit",
  platforms: [.macOS(.v27)],
  products: [.library(name: "MusixKit", targets: ["MusixKit"])],
  targets: [
    .target(name: "MusixKit"),
    .testTarget(name: "MusixKitTests", dependencies: ["MusixKit"], resources: [.copy("Fixtures")]),
  ],
  swiftLanguageModes: [.v6]
)
