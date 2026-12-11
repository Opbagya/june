// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "JUNE",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "JUNE", targets: ["JUNE"])
    ],
    targets: [
        .executableTarget(name: "JUNE", path: "Sources/JUNE")
    ]
)
