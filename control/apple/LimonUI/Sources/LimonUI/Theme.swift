import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// docs/ui.md 1 的配色、圆角、字号。
public enum LC {
    public static func hex(_ v: UInt32) -> (CGFloat, CGFloat, CGFloat) {
        (CGFloat((v >> 16) & 0xFF) / 255, CGFloat((v >> 8) & 0xFF) / 255, CGFloat(v & 0xFF) / 255)
    }

    public static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        let l = hex(light), d = hex(dark)
        #if os(macOS)
        return Color(nsColor: NSColor(name: nil) { ap in
            let isDark = ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let c = isDark ? d : l
            return NSColor(srgbRed: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #else
        return Color(uiColor: UIColor { t in
            let c = t.userInterfaceStyle == .dark ? d : l
            return UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1)
        })
        #endif
    }

    public static func fixed(_ v: UInt32) -> Color {
        let c = hex(v)
        return Color(.sRGB, red: c.0, green: c.1, blue: c.2, opacity: 1)
    }

    /// 主色柠檬黄
    public static let lemon = fixed(0xFFE73C)
    /// 主色上的文字
    public static let onLemon = fixed(0x1F2328)
    /// 强调色：浅色主题用深一点的黄，深色主题用主色
    public static let accent = dyn(0xC9A800, 0xFFE73C)
    public static let green = fixed(0x5AD94C)
    public static let danger = fixed(0xE5484D)
    public static let warning = fixed(0xF5A524)
    public static let bg = dyn(0xFFFFFF, 0x141618)
    public static let bg2 = dyn(0xF5F6F7, 0x1C1F22)
    public static let separator = dyn(0xE6E8EB, 0x2A2E33)
    public static let text = dyn(0x1F2328, 0xEDEEF0)
    public static let text2 = dyn(0x6B7280, 0x9BA1A8)

    public static let cardRadius: CGFloat = 12
    public static let controlRadius: CGFloat = 10
    public static let bubbleRadius: CGFloat = 16

    #if os(macOS)
    public static let bodySize: CGFloat = 14
    #else
    public static let bodySize: CGFloat = 15
    #endif
    public static let titleSize: CGFloat = 17
    public static let smallSize: CGFloat = 12
}

extension Font {
    public static var lcBody: Font { .system(size: LC.bodySize) }
    public static var lcSmall: Font { .system(size: LC.smallSize) }
    public static var lcTitle: Font { .system(size: LC.titleSize, weight: .semibold) }
}

/// 主按钮：柠檬黄底、深色字。
public struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) var enabled
    public init() {}
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: LC.bodySize, weight: .semibold))
            .foregroundColor(LC.onLemon)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(RoundedRectangle(cornerRadius: LC.controlRadius).fill(LC.lemon.opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.45)))
            .contentShape(Rectangle())
    }
}

/// 次按钮：次级背景。
public struct SecondaryButtonStyle: ButtonStyle {
    var danger = false
    public init(danger: Bool = false) { self.danger = danger }
    public func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: LC.bodySize, weight: .medium))
            .foregroundColor(danger ? LC.danger : LC.text)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(RoundedRectangle(cornerRadius: LC.controlRadius).fill(LC.bg2.opacity(configuration.isPressed ? 0.7 : 1)))
            .overlay(RoundedRectangle(cornerRadius: LC.controlRadius).stroke(LC.separator, lineWidth: 1))
            .contentShape(Rectangle())
    }
}

/// 输入框外观。
public struct FieldBox: ViewModifier {
    public init() {}
    public func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(.lcBody)
            .padding(.horizontal, 12)
            .frame(minHeight: 40)
            .background(RoundedRectangle(cornerRadius: LC.controlRadius).fill(LC.bg2))
            .overlay(RoundedRectangle(cornerRadius: LC.controlRadius).stroke(LC.separator, lineWidth: 1))
    }
}

extension View {
    public func fieldBox() -> some View { modifier(FieldBox()) }
}
