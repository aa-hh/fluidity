// swift-tools-version: 6.0
import PackageDescription

// AA-547 spike. Pinned to the FluidAudio copy the Fluid Speech Pro branch uses (AA-470, ADR 0005).
let package = Package(
    name: "LiveWordsRevisions",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/altic-dev/FluidAudio.git", revision: "386f7195670b77f2954c7ee143ec63fcb50b6c3b"),
    ],
    targets: [
        .executableTarget(
            name: "LiveWordsRevisions",
            dependencies: [.product(name: "FluidAudio", package: "FluidAudio")],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
