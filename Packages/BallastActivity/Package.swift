// swift-tools-version: 6.2
import PackageDescription

let sources = [
    "AppFocusSource", "WindowTitleSource", "BrowserSource", "WorkFolderSource", "GitSource", "CalendarSource",
    "IdleSource",
]
let core = Target.Dependency.product(name: "BallastCore", package: "BallastCore")

let package = Package(
    name: "BallastActivity",
    platforms: [.macOS(.v26)],
    products: [
        .library(
            name: "BallastActivity",
            targets: ["ActivityKit", "ActivityStore", "Permissions", "Summarization"] + sources)
    ],
    dependencies: [
        .package(path: "../BallastCore"),
        .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.11.1"),
    ],
    targets: [
        // The core: events, the source protocol and registry, attribution, the rules. Knows no source.
        .target(name: "ActivityKit", dependencies: [core]),
        .target(
            name: "ActivityStore", dependencies: ["ActivityKit", core, .product(name: "GRDB", package: "GRDB.swift")]),
        .target(name: "Permissions", dependencies: ["ActivityKit"]),
        .target(name: "Summarization", dependencies: ["ActivityKit", core]),
        // What the sources on macOS share: the app in front, presence (lock, sleep), the last input.
        .target(name: "SourceSupport", dependencies: ["ActivityKit"]),
        .testTarget(name: "ActivityKitTests", dependencies: ["ActivityKit"]),
        .testTarget(name: "ActivityStoreTests", dependencies: ["ActivityStore"]),
    ]
        + sources.map { name in
            // The browser source checks its Apple Events permission before each read, never prompting.
            let extra: [Target.Dependency] = name == "BrowserSource" ? ["Permissions"] : []
            return .target(name: name, dependencies: ["ActivityKit", "SourceSupport"] + extra)
        }
)
