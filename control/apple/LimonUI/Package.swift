// swift-tools-version:5.9
// Limon 三个 Apple 应用（Limon、Limon Worker、Limon Server）共用的界面基础：配色、字号、线条图标（Lucide 形状）。
// 不依赖 Rust 内核，菜单栏应用也能直接用。
import PackageDescription

let package = Package(
    name: "LimonUI",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [.library(name: "LimonUI", targets: ["LimonUI"])],
    targets: [.target(name: "LimonUI", path: "Sources/LimonUI")],
    swiftLanguageVersions: [.v5]
)
