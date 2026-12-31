// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "shop",
    platforms: [.iOS(.v15), .macOS(.v12)],
    dependencies: [
        .package(url: "https://github.com/rojson-org/rojson-swift", from: "0.5.0"),
    ],
    targets: [
        .executableTarget(name: "Client", dependencies: [.product(name: "Rojson", package: "rojson-swift")]),
    ]
)
