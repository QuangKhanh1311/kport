// swift-tools-version:5.10
// Tests are a plain harness compiled together with the core sources: run them with `make test`.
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
    ]
)
