// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "rojson",
    platforms: [.iOS(.v15), .macOS(.v12), .tvOS(.v15), .watchOS(.v8), .visionOS(.v1)],
    products: [
        .library(name: "Rojson", targets: ["Rojson"]),
    ],
    targets: [
        .systemLibrary(name: "CZlib", providers: [.apt(["zlib1g-dev"]), .yum(["zlib-devel"])]),
        .target(name: "Rojson", dependencies: ["CZlib"]),
        .target(name: "TestSupport", dependencies: ["Rojson"], path: "Tests/Support"),
        .executableTarget(name: "cross", dependencies: ["Rojson", "TestSupport"], path: "Tests/Cross"),
        .testTarget(name: "RojsonTests", dependencies: ["Rojson", "TestSupport"]),
    ]
)
