// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Win11USBCreator",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Win11USBCreator", targets: ["Win11USBCreator"])
    ],
    targets: [
        .executableTarget(
            name: "Win11USBCreator",
            path: "Sources/Win11USBCreator"
        )
    ]
)
