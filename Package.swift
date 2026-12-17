// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Plumero",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "PlumeroCore"),
        .executableTarget(name: "Plumero", dependencies: ["PlumeroCore"]),
    ]
)
