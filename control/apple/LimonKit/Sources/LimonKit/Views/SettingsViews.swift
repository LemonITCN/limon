import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import LimonCore

/// 设置（docs/ui.md 3.9）。
struct SettingsView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var prefs = Prefs.shared
    @State var editAccount = false
    @State var changePassword = false
    @State var totpSetup = false
    @State var totpDisable = false
    @State var busy = false
    @State var confirmLogout = false

    var me: Me? { store.me }
    var sec: SecurityInfo? { me?.security }

    var body: some View {
        PageScroll {
            account
            security
            Card("智能体与记忆") {
                NavigationLink { AgentsView() } label: { CardRow(icon: .bot, title: "智能体", subtitle: "选一个开新会话，或自己定制") { Chevron() } }.buttonStyle(.plain)
                RowDivider()
                NavigationLink { SkillsView() } label: { CardRow(icon: .sparkle, title: "Skills", subtitle: "可复用的做事说明") { Chevron() } }.buttonStyle(.plain)
                RowDivider()
                NavigationLink { MemoriesView() } label: { CardRow(icon: .brain, title: "记忆") { Chevron() } }.buttonStyle(.plain)
                RowDivider()
                NavigationLink { InstructionsView() } label: { CardRow(icon: .file, title: "指令", subtitle: "每次对话都会带上") { Chevron() } }.buttonStyle(.plain)
            }
            Card("MCP 插件") {
                NavigationLink { MyMcpView() } label: { CardRow(icon: .puzzle, title: "MCP 插件", subtitle: "服务器提供的与我的") { Chevron() } }
                    .buttonStyle(.plain)
            }
            BrowserSettingsCard(browser: store.browser)
            LocationSettingsCard(location: store.location)
            Card("网站密码") {
                NavigationLink { SavedCredentialsView() } label: { CardRow(icon: .key, title: "已保存的网站密码") { Chevron() } }
                    .buttonStyle(.plain)
            }
            notifications
            appearance
            about
            Button { confirmLogout = true } label: { HStack(spacing: 8) { Icon(.logOut, size: 16); Text("退出登录") } }
                .buttonStyle(SecondaryButtonStyle(danger: true))
        }
        .navigationTitle("设置")
        .task { await refreshMe() }
        .sheet(isPresented: $editAccount) { AccountEditSheet() }
        .sheet(isPresented: $changePassword) {
            NavigationStack {
                ScrollView { ChangePasswordView(forced: false) { changePassword = false }.padding(20) }
                    .lcPage()
                    .navigationTitle("修改密码")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { changePassword = false } } }
            }
            #if os(macOS)
            .frame(minWidth: 420, minHeight: 340)
            #endif
        }
        .sheet(isPresented: $totpSetup) { TotpSetupSheet { Task { await refreshMe() } } }
        .sheet(isPresented: $totpDisable) { TotpDisableSheet { Task { await refreshMe() } } }
        .alert("退出登录", isPresented: $confirmLogout) {
            Button("取消", role: .cancel) {}
            Button("退出", role: .destructive) { store.logout() }
        } message: { Text("退出后需要重新输入密码登录。") }
    }

    func refreshMe() async {
        if let m: Me = try? await store.api?.get("/api/me") { store.me = m }
    }

    // MARK: 账号

    var account: some View {
        Card("账号") {
            Button { editAccount = true } label: {
                CardRow(icon: .user, title: me?.user.displayName.isEmpty == false ? me!.user.displayName : (me?.user.username ?? ""), subtitle: [me?.user.username, me?.user.email].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")) { Chevron() }
            }
            .buttonStyle(.plain)
            RowDivider()
            Button { changePassword = true } label: { CardRow(icon: .key, title: "修改密码") { Chevron() } }
                .buttonStyle(.plain)
        }
    }

    // MARK: 安全

    var security: some View {
        Card("安全") {
            CardRow(icon: .shieldCheck, title: "两步验证", subtitle: sec?.totpEnabled == true ? "已启用" : "未启用") {
                if sec?.totpEnabled == true {
                    Button("停用") { totpDisable = true }.buttonStyle(.plain).foregroundColor(LC.danger).font(.lcBody)
                } else {
                    Button("启用") { totpSetup = true }.buttonStyle(.plain).foregroundColor(LC.accent).font(.system(size: LC.bodySize, weight: .semibold))
                }
            }
            RowDivider()
            CardRow(icon: .lock, title: "验证时机") {
                Picker("", selection: Binding(get: { sec?.twofaMode ?? "off" }, set: { setSecurity(mode: $0) })) {
                    Text("关闭").tag("off")
                    Text("登录时").tag("login")
                    Text("每次进入 App").tag("launch")
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
                .disabled(sec?.totpEnabled != true || busy)
            }
            if sec?.twofaMode == "launch" {
                RowDivider()
                CardRow(icon: Biometric.kind == .touchID ? .fingerprint : .scanFace, title: "进入 App 的验证方式") {
                    if !Biometric.available { InfoButton(text: Biometric.unavailableReason) }
                    Picker("", selection: Binding(get: { sec?.launchMethod ?? "totp" }, set: { setMethod($0) })) {
                        Text("验证码").tag("totp")
                        Text(Biometric.name).tag("biometric")
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .disabled(busy || (!Biometric.available && sec?.launchMethod != "biometric"))
                }
                RowDivider()
                CardRow(icon: .clock, title: "离开多久后要重新验证") {
                    Picker("", selection: Binding(get: { sec?.lockAfterS ?? 300 }, set: { setSecurity(lockAfter: $0) })) {
                        Text("1 分钟").tag(Int64(60))
                        Text("5 分钟").tag(Int64(300))
                        Text("15 分钟").tag(Int64(900))
                        Text("60 分钟").tag(Int64(3600))
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                    .disabled(busy)
                }
            }
            RowDivider()
            NavigationLink { DevicesView() } label: { CardRow(icon: .smartphone, title: "登录的设备") { Chevron() } }
                .buttonStyle(.plain)
        }
    }

    func setSecurity(mode: String? = nil, method: String? = nil, lockAfter: Int64? = nil) {
        guard let api = store.api, let s = sec else { return }
        let body: [String: Any] = ["twofa_mode": mode ?? s.twofaMode, "launch_method": method ?? s.launchMethod, "lock_after_s": lockAfter ?? s.lockAfterS]
        busy = true
        Task {
            defer { busy = false }
            do {
                let m: Me = try await api.call("PUT", "/api/me/security", body)
                store.me = m
            } catch { store.showToast(APIError.from(error).message) }
        }
    }

    /// 切到生物识别：在 Secure Enclave 生成密钥、试签一次、把公钥交给服务器。切回验证码：删掉密钥。
    func setMethod(_ method: String) {
        guard let api = store.api, method != sec?.launchMethod else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                if method == "biometric" {
                    await store.ensureTokenId()
                    guard store.creds?.tokenId != nil else { throw APIError(status: 0, code: "invalid", message: "取不到本机的登录信息，请稍后再试") }
                    let (data, pub) = try Biometric.createKey()
                    _ = try await Biometric.sign(Data("limon-check".utf8), keyData: data, reason: "开启 \(Biometric.name) 解锁")
                    struct K: Decodable { var keyId: String }
                    let k: K = try await api.call("POST", "/api/me/biometric-keys", ["public_key": pub.base64EncodedString(), "label": ClientInfo.deviceName])
                    if let old = store.creds?.bioKeyId { try? await api.send("DELETE", "/api/me/biometric-keys/\(old)") }
                    store.updateCreds {
                        $0.bioKeyId = k.keyId
                        $0.bioKeyData = data
                    }
                } else if let old = store.creds?.bioKeyId {
                    try? await api.send("DELETE", "/api/me/biometric-keys/\(old)")
                    store.updateCreds {
                        $0.bioKeyId = nil
                        $0.bioKeyData = nil
                    }
                }
                guard let s = sec else { return }
                let m: Me = try await api.call("PUT", "/api/me/security", ["twofa_mode": s.twofaMode, "launch_method": method, "lock_after_s": s.lockAfterS] as [String: Any])
                store.me = m
            } catch {
                if let a = error as? APIError { store.showToast(a.message) } else if let msg = Biometric.describe(error) { store.showToast(msg) }
            }
        }
    }

    // MARK: 通知

    var notifications: some View {
        Card("通知") {
            CardRow(icon: .bell, title: "系统通知") {
                Toggle("", isOn: Binding(get: { prefs.systemNotify }, set: { v in
                    prefs.systemNotify = v
                    if v { store.notifier.requestIfNeeded(enabled: true) }
                })).labelsHidden().toggleStyle(.switch).tint(LC.accent)
            }
            RowDivider()
            NavigationLink { NotifyPrefsView() } label: { CardRow(icon: .mail, title: "邮件通知") { Chevron() } }
                .buttonStyle(.plain)
        }
    }

    // MARK: 外观

    var appearance: some View {
        Card("外观") {
            CardRow(icon: .sun, title: "主题") {
                Picker("", selection: $prefs.appearance) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            #if os(macOS)
            RowDivider()
            CardRow(icon: .keyboard, title: "发送消息") {
                Picker("", selection: $prefs.sendKey) {
                    Text("Enter 发送，Shift+Enter 换行").tag("enter")
                    Text("⌘Enter 发送，Enter 换行").tag("cmdEnter")
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            #endif
        }
    }

    // MARK: 关于

    var about: some View {
        Card("关于") {
            HStack(spacing: 12) {
                Mascot(size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Limon").font(.system(size: LC.bodySize, weight: .semibold)).foregroundColor(LC.text)
                    Text("版本 \(ClientInfo.version)（内核 \(ClientInfo.coreVer)）").font(.lcSmall).foregroundColor(LC.text2).textSelection(.enabled)
                }
                Spacer(minLength: 8)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            RowDivider()
            CardRow(icon: .server, title: "服务器", subtitle: (store.creds?.server ?? "") + (store.serverVersion.isEmpty ? "" : " · 版本 \(store.serverVersion)"))
            #if os(macOS)
            RowDivider()
            UpdateRow()
            #endif
            RowDivider()
            NavigationLink { LicensesView() } label: { CardRow(icon: .file, title: "开源许可") { Chevron() } }
                .buttonStyle(.plain)
        }
    }
}

// MARK: 账号编辑

struct AccountEditSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    @State var name = ""
    @State var email = ""
    @State var busy = false
    @State var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("显示名").font(.system(size: 13, weight: .medium)).foregroundColor(LC.text2)
                    TextField("显示名", text: $name).fieldBox()
                    Text("邮箱").font(.system(size: 13, weight: .medium)).foregroundColor(LC.text2)
                    TextField("用于接收邮件通知", text: $email).fieldBox().lcNoAutocap()
                        #if os(iOS)
                        .keyboardType(.emailAddress)
                        #endif
                    if let error { ErrorBar(text: error) }
                }
                .padding(20)
            }
            .lcPage()
            .navigationTitle("账号")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { save() }.disabled(busy) }
            }
        }
        #if os(macOS)
        .frame(minWidth: 400, minHeight: 280)
        #endif
        .onAppear {
            name = store.me?.user.displayName ?? ""
            email = store.me?.user.email ?? ""
        }
    }

    func save() {
        guard let api = store.api else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await api.send("PATCH", "/api/me", ["display_name": name, "email": email.trimmingCharacters(in: .whitespaces)])
                if let m: Me = try? await api.get("/api/me") { store.me = m }
                dismiss()
            } catch { self.error = APIError.from(error).message }
        }
    }
}

// MARK: 两步验证

enum QR {
    static func image(_ s: String) -> Image? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(s.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(out, from: out.extent) else { return nil }
        return Image(decorative: cg, scale: 1).interpolation(.none)
    }
}

struct TotpSetupSheet: View {
    @EnvironmentObject var store: AppStore
    var done: () -> Void
    @Environment(\.dismiss) var dismiss
    @State var secret = ""
    @State var url = ""
    @State var code = ""
    @State var codes: [String] = []
    @State var busy = false
    @State var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    if codes.isEmpty {
                        Text("用两步验证 App（如 Google Authenticator、1Password）扫描二维码，或手动输入密钥。").font(.lcBody).foregroundColor(LC.text2).multilineTextAlignment(.center)
                        if let img = QR.image(url), !url.isEmpty {
                            img.resizable().scaledToFit().frame(width: 200, height: 200).padding(10).background(Color.white).clipShape(RoundedRectangle(cornerRadius: 12))
                        } else {
                            Spinner(size: 20).frame(height: 200)
                        }
                        if !secret.isEmpty {
                            HStack {
                                Text(secret).font(.system(size: 14, design: .monospaced)).textSelection(.enabled).foregroundColor(LC.text)
                                Button { Platform.copy(secret); store.showToast("已复制") } label: { Icon(.copy, size: 15) }.iconButton()
                            }
                        }
                        CodeField(code: $code) { enable() }
                        Button { enable() } label: { if busy { Spinner(size: 16) } else { Text("启用") } }
                            .buttonStyle(PrimaryButtonStyle()).disabled(busy || code.count < 6)
                    } else {
                        Text("请保存这 10 个恢复码。手机丢了时可以用它们登录，每个只能用一次。").font(.lcBody).foregroundColor(LC.text2).multilineTextAlignment(.center)
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                            ForEach(codes, id: \.self) { c in
                                Text(c).font(.system(size: 15, design: .monospaced)).foregroundColor(LC.text).textSelection(.enabled)
                            }
                        }
                        .padding(14)
                        .background(RoundedRectangle(cornerRadius: LC.cardRadius).fill(LC.bg2))
                        Button { Platform.copy(codes.joined(separator: "\n")); store.showToast("已复制") } label: { HStack(spacing: 6) { Icon(.copy, size: 14); Text("复制全部") } }
                            .buttonStyle(SecondaryButtonStyle())
                        Button("我已保存") {
                            done()
                            dismiss()
                        }
                        .buttonStyle(PrimaryButtonStyle())
                    }
                    if let error { ErrorBar(text: error) }
                }
                .padding(20)
                .frame(maxWidth: 420)
                .frame(maxWidth: .infinity)
            }
            .lcPage()
            .navigationTitle("启用两步验证")
            .toolbar {
                if codes.isEmpty { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
            }
        }
        .interactiveDismissDisabled(!codes.isEmpty)
        #if os(macOS)
        .frame(minWidth: 440, minHeight: 560)
        #endif
        .task {
            guard secret.isEmpty, let api = store.api else { return }
            struct S: Decodable { var secret: String; var otpauthUrl: String }
            do {
                let s: S = try await api.call("POST", "/api/me/totp/setup")
                secret = s.secret
                url = s.otpauthUrl
            } catch { self.error = APIError.from(error).message }
        }
    }

    func enable() {
        guard code.count == 6, let api = store.api, !busy else { return }
        busy = true
        error = nil
        Task {
            defer { busy = false }
            struct R: Decodable { var recoveryCodes: [String] }
            do {
                let r: R = try await api.call("POST", "/api/me/totp/enable", ["code": code])
                codes = r.recoveryCodes
            } catch {
                code = ""
                self.error = APIError.from(error).message
            }
        }
    }
}

struct TotpDisableSheet: View {
    @EnvironmentObject var store: AppStore
    var done: () -> Void
    @Environment(\.dismiss) var dismiss
    @State var password = ""
    @State var code = ""
    @State var busy = false
    @State var error: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    Text("停用后登录只需要密码，「每次进入 App」验证也会关闭。").font(.lcBody).foregroundColor(LC.text2)
                    SecureField("密码", text: $password).fieldBox()
                    TextField("验证码", text: $code).fieldBox()
                        #if os(iOS)
                        .keyboardType(.numberPad)
                        #endif
                    if let error { ErrorBar(text: error) }
                    Button { submit() } label: { if busy { Spinner(size: 16) } else { Text("停用两步验证") } }
                        .buttonStyle(SecondaryButtonStyle(danger: true)).disabled(busy)
                }
                .padding(20)
            }
            .lcPage()
            .navigationTitle("停用两步验证")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 300)
        #endif
    }

    func submit() {
        guard let api = store.api else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await api.send("POST", "/api/me/totp/disable", ["password": password, "code": code])
                done()
                dismiss()
            } catch { self.error = APIError.from(error).message }
        }
    }
}

// MARK: 登录的设备

struct DevicesView: View {
    @EnvironmentObject var store: AppStore
    @State var list: [TokenInfo] = []
    @State var revoking: TokenInfo?

    var body: some View {
        PageScroll {
            Card {
                if list.isEmpty { Text("正在加载…").font(.lcBody).foregroundColor(LC.text2).padding(14) }
                ForEach(Array(list.enumerated()), id: \.element.id) { i, t in
                    if i > 0 { RowDivider() }
                    CardRow(icon: t.platform == "ios" || t.platform == "android" || t.platform == "harmony" ? .smartphone : .laptop,
                            title: t.deviceName.isEmpty ? t.platform : t.deviceName,
                            subtitle: "\(t.platform) · \(t.lastIp) · " + Fmt.dateTime(t.lastSeen)) {
                        if t.current { Tag(text: "本机", color: LC.accent) } else {
                            Button("注销") { revoking = t }.buttonStyle(.plain).foregroundColor(LC.danger).font(.lcBody)
                        }
                    }
                }
            }
        }
        .navigationTitle("登录的设备")
        .task { await load() }
        .refreshable { await load() }
        .alert("注销设备", isPresented: Binding(get: { revoking != nil }, set: { if !$0 { revoking = nil } })) {
            Button("取消", role: .cancel) { revoking = nil }
            Button("注销", role: .destructive) {
                if let t = revoking { revoke(t) }
                revoking = nil
            }
        } message: { Text("「\(revoking?.deviceName ?? "")」需要重新登录。") }
    }

    func load() async {
        guard let api = store.api else { return }
        do { list = try await api.get("/api/me/tokens") } catch { store.showToast(APIError.from(error).message) }
    }

    func revoke(_ t: TokenInfo) {
        guard let api = store.api else { return }
        Task {
            do {
                try await api.send("DELETE", "/api/me/tokens/\(t.id)")
                await load()
            } catch { store.showToast(APIError.from(error).message) }
        }
    }
}

// MARK: 邮件通知

struct NotifyPrefsView: View {
    @EnvironmentObject var store: AppStore
    @State var prefs: EmailPrefs?

    var body: some View {
        PageScroll {
            if (store.me?.user.email ?? "").isEmpty {
                HStack(spacing: 8) {
                    Icon(.mail, size: 16).foregroundColor(LC.warning)
                    Text("还没有邮箱，收不到邮件。请在「账号」里填写，或联系管理员。").font(.lcBody).foregroundColor(LC.text2)
                }
            }
            if let p = prefs {
                Card("发邮件的情况") {
                    row("定时任务完成", p.taskDone) { prefs?.taskDone = $0 }
                    RowDivider()
                    row("定时任务失败", p.taskFailed) { prefs?.taskFailed = $0 }
                    RowDivider()
                    row("需要确认", p.confirm) { prefs?.confirm = $0 }
                    RowDivider()
                    row("会话出错", p.sessionError) { prefs?.sessionError = $0 }
                }
            } else {
                Spinner().foregroundColor(LC.text2)
            }
        }
        .navigationTitle("邮件通知")
        .task {
            if let p: NotifyPrefs = try? await store.api?.get("/api/me/notify-prefs") { prefs = p.email }
        }
    }

    func row(_ t: String, _ v: Bool, _ set: @escaping (Bool) -> Void) -> some View {
        Toggle(t, isOn: Binding(get: { v }, set: { nv in
            set(nv)
            save()
        }))
        .toggleStyle(.switch).tint(LC.accent).font(.lcBody)
        .padding(.horizontal, 14).padding(.vertical, 8)
    }

    func save() {
        guard let p = prefs, let api = store.api else { return }
        Task {
            do { try await api.send("PUT", "/api/me/notify-prefs", NotifyPrefs(email: p)) } catch { store.showToast(APIError.from(error).message) }
        }
    }
}

// MARK: 开源许可

struct LicensesView: View {
    let items: [(String, String)] = [
        ("Limon", "MIT"),
        ("uniffi-rs", "MPL-2.0"),
        ("tokio", "MIT"),
        ("reqwest", "MIT / Apache-2.0"),
        ("rustls", "MIT / Apache-2.0 / ISC"),
        ("tokio-tungstenite", "MIT"),
        ("ring", "ISC 风格"),
        ("serde / serde_json", "MIT / Apache-2.0"),
        ("markdown-it", "MIT"),
        ("KaTeX", "MIT"),
        ("highlight.js", "BSD-3-Clause"),
        ("DOMPurify", "MPL-2.0 / Apache-2.0"),
        ("Lucide 图标", "ISC"),
    ]
    var body: some View {
        PageScroll {
            Card {
                ForEach(Array(items.enumerated()), id: \.offset) { i, it in
                    if i > 0 { RowDivider() }
                    CardRow(title: it.0) { Text(it.1).font(.lcSmall).foregroundColor(LC.text2) }
                }
            }
        }
        .navigationTitle("开源许可")
    }
}
