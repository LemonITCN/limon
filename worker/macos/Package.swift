// swift-tools-version:5.9
// Limon Worker 有头版（macOS 菜单栏应用）：界面调用 App 包里的 limon-worker 命令行（docs/client-dev.md）。
// 打包：仓库根 scripts/build-apple.sh（limon-worker 编成通用二进制放进 Contents/MacOS）。
import PackageDescription

let package = Package(
    name: "LimonWorkerApp",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(path: "../../control/apple/LimonUI"),
    ],
    targets: [
        .executableTarget(
            name: "LimonWorker",
            dependencies: [.product(name: "LimonUI", package: "LimonUI")],
            path: "Sources/LimonWorker",
            swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))],
            linkerSettings: [.linkedFramework("ApplicationServices"), .linkedFramework("ServiceManagement")]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
