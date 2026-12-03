// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DropsCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "DropsCore", targets: ["DropsCore"])],
    targets: [.target(name: "DropsCore"), .testTarget(name: "DropsCoreTests", dependencies: ["DropsCore"])]
)
