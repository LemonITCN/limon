// swift-tools-version:5.9
// Limon（control）Apple 端公共包：Mac 与 iOS 共用的模型、接口封装、状态与界面。
//
//   LimonCore  Rust 内核（crates/limon-client）的 uniffi Swift 绑定 + Vendor/LimonCore.xcframework（C 模块 limon_clientFFI）
//   LimonKit   数据模型、接口封装、全局状态、会话页（对话区是 WKWebView 里的 renderer.html）、各页面与通用视图
//
// 内核产物不入库，由仓库根的 scripts/build-ffi-apple.sh [--ios] 生成；对话渲染器 renderer.html 由各 App 打进自己的资源。
import PackageDescription

let package = Package(
    name: "LimonKit",
    defaultLocalization: "zh-Hans",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "LimonKit", targets: ["LimonKit"]),
    ],
    dependencies: [
        .package(path: "../LimonUI"),
    ],
    targets: [
        .binaryTarget(name: "limon_clientFFI", path: "Vendor/LimonCore.xcframework"),
        .target(
            name: "LimonCore",
            dependencies: ["limon_clientFFI"],
            path: "Sources/LimonCore",
            linkerSettings: [
                // Rust 静态库用到的系统框架与库
                .linkedFramework("CoreFoundation"),
                .linkedFramework("SystemConfiguration"),
                .linkedFramework("Security"),
                .linkedLibrary("resolv"),
                .linkedLibrary("iconv"),
            ]
        ),
        .target(
            name: "LimonKit",
            dependencies: ["LimonCore", .product(name: "LimonUI", package: "LimonUI")],
            path: "Sources/LimonKit",
            resources: [.copy("Resources/limon-mascot-256.png"), .copy("Resources/limon-mascot-512.png"), .copy("Resources/limon-agent.js")],
            linkerSettings: [
                .linkedFramework("WebKit"),
                .linkedFramework("LocalAuthentication"),
                .linkedFramework("UserNotifications"),
            ]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
