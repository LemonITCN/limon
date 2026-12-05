import SwiftUI

struct StatusDot: View {
    var color: Color
    var size: CGFloat = 8
    var body: some View { Circle().fill(color).frame(width: size, height: size) }
}

enum OSIcon {
    static func of(_ os: String) -> IconName {
        switch os.lowercased() {
        case let s where s.contains("mac") || s.contains("darwin"): return .laptop
        case let s where s.contains("win"): return .monitor
        default: return .terminalSquare
        }
    }

    static func label(_ os: String) -> String {
        switch os.lowercased() {
        case let s where s.contains("mac") || s.contains("darwin"): return "macOS"
        case let s where s.contains("win"): return "Windows"
        case let s where s.contains("linux"): return "Linux"
        default: return os
        }
    }
}

/// 小标签（看图 / 画图 / 本机 等）。
struct Tag: View {
    var text: String
    var color: Color = LC.text2
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(Capsule().stroke(color.opacity(0.5), lineWidth: 1))
    }
}

/// (i) 图标，点开显示说明（docs/ui.md：说明放在弹出说明里，不堆小字）。
struct InfoButton: View {
    var text: String
    @State var show = false
    var body: some View {
        Button { show.toggle() } label: {
            Icon(.info, size: 15).foregroundColor(LC.text2)
        }
        .buttonStyle(.plain)
        .popover(isPresented: $show) {
            Text(text)
                .font(.lcBody)
                .foregroundColor(LC.text)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 260, alignment: .leading)
                .padding(14)
                .lcPopoverCompact()
        }
    }
}

extension View {
    @ViewBuilder func lcPopoverCompact() -> some View {
        if #available(iOS 16.4, macOS 13.3, *) {
            self.presentationCompactAdaptation(.popover)
        } else {
            self
        }
    }

    /// 列表行的图标按钮。
    func iconButton() -> some View {
        self.buttonStyle(.plain).foregroundColor(LC.text2).contentShape(Rectangle())
    }
}

/// 吉祥物柠檬宝宝（透明底，assets/brand/limon-mascot-256/512.png 的拷贝，scripts/build-apple.sh 构建时同步）。
/// 小尺寸用 256 像素的图，大尺寸用 512 像素的图；图只读一次。
struct Mascot: View {
    var size: CGFloat
    /// 轻轻上下浮动（等待中），与对话区「思考中」头像的跳动呼应
    var bouncing = false
    @State var up = false

    static let small = load("limon-mascot-256")
    static let large = load("limon-mascot-512")

    static func load(_ name: String) -> PlatformImage? {
        guard let u = Bundle.module.url(forResource: name, withExtension: "png"), let d = try? Data(contentsOf: u) else { return nil }
        return ImageUtil.image(d)
    }

    var body: some View {
        Group {
            if let i = (size * 3 <= 256 ? Self.small : Self.large) ?? Self.small {
                ImageUtil.swiftUI(i).resizable().interpolation(.high).antialiased(true).scaledToFit()
            } else {
                Circle().fill(LC.lemon).padding(size * 0.12)
            }
        }
        .frame(width: size, height: size)
        .offset(y: bouncing && up ? -size * 0.05 : 0)
        .animation(bouncing ? .easeInOut(duration: 0.7).repeatForever(autoreverses: true) : .default, value: up)
        .onAppear { if bouncing { up = true } }
        .accessibilityLabel("Limon")
    }
}

/// 空状态：图标或柠檬宝宝 + 一句话。
struct EmptyHint: View {
    var icon: IconName?
    var text: String
    var size: CGFloat = 64
    /// 没有内容时的空状态用柠檬宝宝；找不到之类的提示用图标
    init(icon: IconName, text: String) {
        self.icon = icon
        self.text = text
    }
    init(mascot text: String, size: CGFloat = 64) {
        self.icon = nil
        self.text = text
        self.size = size
    }
    var body: some View {
        VStack(spacing: 12) {
            if let icon {
                Icon(icon, size: 28, weight: 1.5).foregroundColor(LC.text2.opacity(0.7))
            } else {
                Mascot(size: size)
            }
            Text(text).font(.lcBody).foregroundColor(LC.text2).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(32)
    }
}

/// 转圈（运行中）。
struct Spinner: View {
    var size: CGFloat = 14
    @State var spin = false
    var body: some View {
        Icon(.loader, size: size)
            .rotationEffect(.degrees(spin ? 360 : 0))
            .animation(.linear(duration: 0.9).repeatForever(autoreverses: false), value: spin)
            .onAppear { spin = true }
    }
}

/// 键值对列表编辑（环境变量、请求头）。
struct KVEditor: View {
    @Binding var items: [KeyValue]
    var keyPlaceholder: String
    var valuePlaceholder: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach($items) { $kv in
                HStack(spacing: 8) {
                    TextField(keyPlaceholder, text: $kv.key).fieldBox().lcNoAutocap()
                    TextField(valuePlaceholder, text: $kv.value).fieldBox().lcNoAutocap()
                    Button { items.removeAll { $0.id == kv.id } } label: { Icon(.x, size: 16) }.iconButton()
                }
            }
            Button { items.append(KeyValue(key: "", value: "")) } label: {
                HStack(spacing: 6) { Icon(.plus, size: 14); Text("添加") }.font(.lcBody)
            }
            .buttonStyle(.plain)
            .foregroundColor(LC.accent)
        }
    }
}

extension View {
    @ViewBuilder func lcNoAutocap() -> some View {
        #if os(iOS)
        self.textInputAutocapitalization(.never).autocorrectionDisabled(true)
        #else
        self.autocorrectionDisabled(true)
        #endif
    }

    /// 页面背景。
    func lcPage() -> some View {
        self.background(LC.bg.ignoresSafeArea())
    }
}

/// 设置类页面的分组卡片。
struct Card<Content: View>: View {
    var title: String?
    var trailing: AnyView?
    @ViewBuilder var content: Content
    init(_ title: String? = nil, trailing: AnyView? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.trailing = trailing
        self.content = content()
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if title != nil || trailing != nil {
                HStack {
                    if let title { Text(title).font(.system(size: 13, weight: .semibold)).foregroundColor(LC.text2) }
                    Spacer()
                    trailing
                }
                .padding(.horizontal, 4)
            }
            VStack(alignment: .leading, spacing: 0) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: LC.cardRadius).fill(LC.bg2))
                .overlay(RoundedRectangle(cornerRadius: LC.cardRadius).stroke(LC.separator, lineWidth: 1))
        }
    }
}

/// 卡片里的一行。
struct CardRow<Trailing: View>: View {
    var icon: IconName?
    var title: String
    var subtitle: String?
    var danger = false
    @ViewBuilder var trailing: Trailing
    init(icon: IconName? = nil, title: String, subtitle: String? = nil, danger: Bool = false, @ViewBuilder trailing: () -> Trailing) {
        self.icon = icon
        self.title = title
        self.subtitle = subtitle
        self.danger = danger
        self.trailing = trailing()
    }
    var body: some View {
        HStack(spacing: 12) {
            if let icon { Icon(icon, size: 18).foregroundColor(danger ? LC.danger : LC.text2) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.lcBody).foregroundColor(danger ? LC.danger : LC.text)
                if let subtitle, !subtitle.isEmpty { Text(subtitle).font(.lcSmall).foregroundColor(LC.text2).lineLimit(2) }
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .frame(minHeight: 46)
        .contentShape(Rectangle())
    }
}

extension CardRow where Trailing == EmptyView {
    init(icon: IconName? = nil, title: String, subtitle: String? = nil, danger: Bool = false) {
        self.init(icon: icon, title: title, subtitle: subtitle, danger: danger) { EmptyView() }
    }
}

struct RowDivider: View {
    var body: some View { Rectangle().fill(LC.separator).frame(height: 1).padding(.leading, 14) }
}

struct Chevron: View {
    var body: some View { Icon(.chevronRight, size: 14).foregroundColor(LC.text2.opacity(0.7)) }
}

/// 可滚动的设置页容器。
struct PageScroll<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) { content }
                .padding(16)
                .frame(maxWidth: 720)
                .frame(maxWidth: .infinity)
        }
        .lcPage()
    }
}

/// 顶部提示条。
struct ToastView: View {
    var text: String
    var body: some View {
        Text(text)
            .font(.lcBody)
            .foregroundColor(LC.bg)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(Capsule().fill(LC.text.opacity(0.92)))
            .shadow(color: .black.opacity(0.15), radius: 8, y: 2)
            .padding(.top, 12)
            .transition(.move(edge: .top).combined(with: .opacity))
    }
}

/// 错误提示条。
struct ErrorBar: View {
    var text: String
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Icon(.alertCircle, size: 16).foregroundColor(LC.danger)
            Text(text).font(.lcBody).foregroundColor(LC.danger).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: LC.controlRadius).fill(LC.danger.opacity(0.08)))
    }
}

/// 全屏看图（可缩放、保存）。
struct ImageViewer: View {
    @EnvironmentObject var store: AppStore
    var ref: ImageRef
    @Environment(\.dismiss) var dismiss
    @State var data: Data?
    @State var scale: CGFloat = 1
    @State var base: CGFloat = 1
    @State var offset: CGSize = .zero
    @State var lastOffset: CGSize = .zero

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let data, let img = ImageUtil.image(data) {
                ImageUtil.swiftUI(img)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .gesture(MagnificationGesture()
                        .onChanged { scale = max(1, min(8, base * $0)) }
                        .onEnded { _ in base = scale; if scale == 1 { offset = .zero; lastOffset = .zero } })
                    .simultaneousGesture(DragGesture()
                        .onChanged { v in if scale > 1 { offset = CGSize(width: lastOffset.width + v.translation.width, height: lastOffset.height + v.translation.height) } }
                        .onEnded { _ in lastOffset = offset })
                    .onTapGesture(count: 2) {
                        withAnimation { scale = scale > 1 ? 1 : 2.5; base = scale; if scale == 1 { offset = .zero; lastOffset = .zero } }
                    }
            } else {
                Spinner(size: 22).foregroundColor(.white)
            }
            VStack {
                HStack(spacing: 18) {
                    Text(ref.name).font(.lcBody).foregroundColor(.white.opacity(0.85)).lineLimit(1)
                    Spacer()
                    if let data {
                        Button { Platform.save(data: data, name: ref.name.isEmpty ? "图片.png" : ref.name) } label: { Icon(.download, size: 20) }
                            .buttonStyle(.plain).foregroundColor(.white)
                    }
                    Button { dismiss() } label: { Icon(.x, size: 22) }
                        .buttonStyle(.plain).foregroundColor(.white)
                        .keyboardShortcut(.cancelAction)
                }
                .padding(16)
                Spacer()
            }
        }
        #if os(macOS)
        .frame(minWidth: 720, minHeight: 520)
        #endif
        .task {
            data = try? await store.api?.download("/api/attachments/\(ref.id)")
        }
    }
}
