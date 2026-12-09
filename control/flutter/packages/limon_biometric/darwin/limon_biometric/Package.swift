// swift-tools-version: 5.9
// Flutter 开了 Swift Package Manager 时用这份；没开时用上一级的 limon_biometric.podspec（同一份源码）。
import PackageDescription

let package = Package(
    name: "limon_biometric",
    platforms: [
        .iOS("15.0"),
        .macOS("12.0"),
    ],
    products: [
        .library(name: "limon-biometric", targets: ["limon_biometric"])
    ],
    dependencies: [],
    targets: [
        .target(name: "limon_biometric", dependencies: [], resources: [])
    ]
)
