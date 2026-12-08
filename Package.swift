// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Zarez",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Zarez",
            path: "Sources/Zarez"
        )
    ]
)
