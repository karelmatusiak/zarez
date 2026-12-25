// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "Zarez",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Zarez",
            path: "Sources/Zarez",
            // Ladicí sestavení (swift build, swift test) má vývojové pomůcky pro testy vykreslení.
            // Vydání se sestavuje v konfiguraci release, takže se do něj nedostanou.
            swiftSettings: [.define("ZAREZ_DEV", .when(configuration: .debug))]
        ),
        .testTarget(
            name: "ZarezTests",
            dependencies: ["Zarez"],
            path: "Tests/ZarezTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
