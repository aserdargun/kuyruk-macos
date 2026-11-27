// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Kuyruk",
    platforms: [.macOS(.v14)],
    products: [.executable(name: "Kuyruk", targets: ["Kuyruk"])],
    targets: [
        .target(name: "KuyrukCore"),
        .executableTarget(name: "Kuyruk", dependencies: ["KuyrukCore"]),
        .testTarget(name: "KuyrukCoreTests", dependencies: ["KuyrukCore", "Kuyruk"])
    ]
)
