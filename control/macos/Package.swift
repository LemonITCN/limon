// swift-tools-version:5.9
// Limon（control）macOS 版的壳：窗口、菜单、自测入口；界面与逻辑都在 ../apple/LimonKit。
// 开发：swift build；打包成通用二进制 Limon.app：仓库根 scripts/build-apple.sh。
import PackageDescription

let package = Package(
    name: "LimonMac",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(path: "../apple/LimonKit"),
    ],
    targets: [
        .executableTarget(
            name: "Limon",
            dependencies: [.product(name: "LimonKit", package: "LimonKit")],
            path: "Sources/Limon",
            swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
