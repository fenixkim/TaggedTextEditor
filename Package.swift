// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TaggedTextEditor",
    defaultLocalization: "en",
    platforms: [
        .macOS("26.0")
    ],
    products: [
        .library(name: "TaggedTextEditor", targets: ["TaggedTextEditor"])
    ],
    targets: [
        .target(
            name: "TaggedTextEditor",
            path: "TaggedText/Sources/TaggedTextEditor",
            exclude: [
                "Localizable.xcstrings"
            ],
            resources: [
                .process("Resources")
            ],
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .testTarget(
            name: "TaggedTextEditorTests",
            dependencies: ["TaggedTextEditor"],
            path: "Tests/TaggedTextEditorTests",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        )
    ]
)
