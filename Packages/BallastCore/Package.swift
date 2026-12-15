// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BallastCore",
    platforms: [.macOS(.v26)],
    products: [.library(name: "BallastCore", targets: ["BallastCore"])],
    dependencies: [.package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.11.1")],
    targets: [
        .target(name: "BallastCore", dependencies: [.product(name: "GRDB", package: "GRDB.swift")]),
        .testTarget(
            name: "BallastCoreTests",
            dependencies: ["BallastCore", .product(name: "GRDB", package: "GRDB.swift")]),
    ]
)
