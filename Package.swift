// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "KPORT",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "KPORT", targets: ["KPORT"]),
        .library(name: "KPortCore", targets: ["KPortCore"]),
    ],
    targets: [
        .target(name: "KPortCore"),
        .executableTarget(name: "KPORT", dependencies: ["KPortCore"]),
        .testTarget(name: "KPortCoreTests", dependencies: ["KPortCore"]),
    ]
)
