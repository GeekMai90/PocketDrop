// swift-tools-version: 6.2
import PackageDescription

let package = Package(
  name: "PocketDrop", platforms: [.macOS(.v26)],
  targets: [
    .executableTarget(name: "PocketDrop", resources: [.copy("Resources")]),
    .testTarget(name: "PocketDropTests", dependencies: ["PocketDrop"]),
  ])
