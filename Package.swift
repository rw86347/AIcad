// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "AIcad",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "AIcad", targets: ["AIcad"])
    ],
    targets: [
        .executableTarget(
            name: "AIcad",
            path: "Sources/AIcad"
        ),
        .testTarget(
            name: "AIcadTests",
            dependencies: ["AIcad"],
            path: "Tests/AIcadTests"
        )
    ]
)
