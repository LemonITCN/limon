// swift-tools-version:5.9
// Limon Server 有头版（macOS 菜单栏应用）：前台运行时启动 App 包里的 limon-server 子进程并读它的输出；
// 也能用管理员权限装成系统服务（docs/client-dev.md）。打包：仓库根 scripts/build-apple.sh。
import PackageDescription

let package = Package(
    name: "LimonServerApp",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(path: "../../control/apple/LimonUI"),
    ],
    targets: [
        .executableTarget(
            name: "LimonServer",
            dependencies: [.product(name: "LimonUI", package: "LimonUI")],
            path: "Sources/LimonServer",
            swiftSettings: [.unsafeFlags(["-Osize"], .when(configuration: .release))],
            linkerSettings: [.linkedFramework("ServiceManagement")]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
