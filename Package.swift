// swift-tools-version:5.10
import PackageDescription

let package = Package(
    name: "sitehours",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(name: "sitehours", path: "Sources/sitehours"),
    ]
)
