// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Tokenring",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "TokenringCore", targets: ["TokenringCore"]),
        .executable(name: "tokenring-probe", targets: ["tokenring-probe"]),
        .executable(name: "Tokenring", targets: ["TokenringApp"]),
    ],
    targets: [
        .target(name: "TokenringCore"),
        .executableTarget(name: "tokenring-probe", dependencies: ["TokenringCore"]),
        .executableTarget(name: "TokenringApp", dependencies: ["TokenringCore"]),
        .testTarget(
            name: "TokenringCoreTests",
            dependencies: ["TokenringCore"],
            exclude: ["Fixtures"]
        ),
    ]
)
