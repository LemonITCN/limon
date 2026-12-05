import SwiftUI
import LimonCore

struct Logo: View {
    var size: CGFloat = 64
    var body: some View {
        Group {
            if let u = Bundle.module.url(forResource: "limon-logo", withExtension: "png"), let d = try? Data(contentsOf: u), let i = ImageUtil.image(d) {
                ImageUtil.swiftUI(i).resizable().interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: size * 0.22).fill(LC.lemon)
            }
        }
        .frame(width: size, height: size)
    }
}

/// 认证类页面的居中容器。
struct AuthContainer<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ScrollView {
            VStack(spacing: 18) { content }
                .padding(24)
                .frame(maxWidth: 400)
                .frame(maxWidth: .infinity)
                .padding(.top, 48)
        }
        .scrollDismissesKeyboard(.interactively)
        .lcPage()
    }
}

// MARK: 登录

@MainActor
final class LoginModel: ObservableObject {
    enum Step { case password, code }
    @Published var server = ""
    @Published var username = ""
    @Published var password = ""
    @Published var code = ""
    @Published var recovery = false
    @Published var step: Step = .password
    @Published var busy = false
    @Published var error: String?
    var ticket = ""
    var api: API?

    func login(_ store: AppStore) {
        error = nil
        let addr: String
        do { addr = try API.normalize(server) } catch {
            self.error = APIError.from(error).message
            return
        }
        guard !username.isEmpty, !password.isEmpty else {
            error = "请填写用户名和密码"
            return
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                let api = try API(server: addr)
                self.api = api
                let r: LoginResult = try await api.call("POST", "/api/auth/login", [
                    "username": username.trimmingCharacters(in: .whitespaces), "password": password,
                    "device_name": ClientInfo.deviceName, "platform": ClientInfo.platform,
                ])
                if r.needTotp == true, let t = r.ticket {
                    ticket = t
                    code = ""
                    step = .code
                    return
                }
                store.completeLogin(api: api, result: r, username: username, password: password)
            } catch {
                self.error = APIError.from(error).message
            }
        }
    }

    func submitCode(_ store: AppStore) {
        let c = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !c.isEmpty, let api, !busy else { return }
        error = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                let r: LoginResult = try await api.call("POST", "/api/auth/login/totp", ["ticket": ticket, "code": c])
                store.completeLogin(api: api, result: r, username: username, password: password)
            } catch {
                let e = APIError.from(error)
                self.error = e.message
                code = ""
                // 票据过期或用完：回到第一步
                if e.code == "unauthorized" || e.status == 401 { step = .password }
            }
        }
    }
}

struct LoginView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var prefs = Prefs.shared
    @StateObject var m = LoginModel()
    @State var scanning = false
    @FocusState var codeFocus: Bool

    var body: some View {
        AuthContainer {
            Logo(size: 72)
            Text("登录 Limon").font(.system(size: 22, weight: .semibold)).foregroundColor(LC.text)
            if m.step == .password { passwordStep } else { codeStep }
            if let e = m.error { ErrorBar(text: e) }
        }
        .onAppear {
            if m.server.isEmpty { m.server = prefs.serverHistory.first ?? "" }
            if m.username.isEmpty { m.username = prefs.lastUsername }
        }
        #if os(iOS)
        .sheet(isPresented: $scanning) {
            QRScannerSheet { s in
                scanning = false
                m.server = s
            }
        }
        #endif
    }

    var passwordStep: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                TextField("服务器地址", text: $m.server, prompt: Text("host:8443#sha256-…"))
                    .fieldBox()
                    .lcNoAutocap()
                    #if os(iOS)
                    .keyboardType(.URL)
                    #endif
                if !prefs.serverHistory.isEmpty {
                    Menu {
                        ForEach(prefs.serverHistory, id: \.self) { s in
                            Button(s) { m.server = s }
                        }
                    } label: {
                        IconImage.image(.history, size: 18).frame(width: 40, height: 40)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("最近使用的服务器")
                }
                #if os(iOS)
                Button { scanning = true } label: {
                    Icon(.scan, size: 18).foregroundColor(LC.text2).frame(width: 40, height: 40)
                }
                .buttonStyle(.plain)
                #endif
                InfoButton(text: "管理员在后台「服务器信息」或服务器命令 limon-server status 里给出的地址，形如 host:8443#sha256-…，# 后面是证书指纹，用来确认连的是自己的服务器。")
            }
            TextField("用户名", text: $m.username).fieldBox().lcNoAutocap()
                #if os(iOS)
                .textContentType(.username)
                #endif
            SecureField("密码", text: $m.password).fieldBox()
                #if os(iOS)
                .textContentType(.password)
                #endif
                .onSubmit { m.login(store) }
            Button { m.login(store) } label: {
                if m.busy { Spinner(size: 16) } else { Text("登录") }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(m.busy)
            .keyboardShortcut(.defaultAction)
        }
    }

    var codeStep: some View {
        VStack(spacing: 12) {
            Text(m.recovery ? "输入一个恢复码" : "输入两步验证 App 里的 6 位验证码")
                .font(.lcBody).foregroundColor(LC.text2)
            if m.recovery {
                TextField("恢复码", text: $m.code).fieldBox().lcNoAutocap().focused($codeFocus)
                    .onSubmit { m.submitCode(store) }
            } else {
                CodeField(code: $m.code) { m.submitCode(store) }
                    .focused($codeFocus)
            }
            Button { m.submitCode(store) } label: {
                if m.busy { Spinner(size: 16) } else { Text("验证") }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(m.busy || m.code.isEmpty)
            .keyboardShortcut(.defaultAction)
            HStack {
                Button(m.recovery ? "使用验证码" : "使用恢复码") {
                    m.recovery.toggle()
                    m.code = ""
                    codeFocus = true
                }
                Spacer()
                Button("返回") { m.step = .password; m.error = nil }
            }
            .buttonStyle(.plain)
            .font(.lcBody)
            .foregroundColor(LC.accent)
        }
        .onAppear { codeFocus = true }
    }
}

/// 6 位验证码输入：只收数字，满 6 位（含粘贴整串）自动提交。
struct CodeField: View {
    @Binding var code: String
    var onComplete: () -> Void
    var body: some View {
        TextField("6 位验证码", text: $code)
            .fieldBox()
            .font(.system(size: 20, weight: .medium, design: .monospaced))
            .multilineTextAlignment(.center)
            #if os(iOS)
            .keyboardType(.numberPad)
            .textContentType(.oneTimeCode)
            #endif
            .onChange(of: code) { v in
                let digits = String(v.filter(\.isNumber).prefix(6))
                if digits != v { code = digits }
                if digits.count == 6 { onComplete() }
            }
    }
}

// MARK: 改密码

struct ChangePasswordView: View {
    @EnvironmentObject var store: AppStore
    var forced: Bool
    var onDone: (() -> Void)?
    @State var old = ""
    @State var new1 = ""
    @State var new2 = ""
    @State var busy = false
    @State var error: String?

    var body: some View {
        VStack(spacing: 12) {
            if forced {
                Logo(size: 56)
                Text("请先修改密码").font(.system(size: 20, weight: .semibold)).foregroundColor(LC.text)
                Text("管理员要求登录后修改初始密码").font(.lcBody).foregroundColor(LC.text2)
            }
            SecureField("原密码", text: $old).fieldBox()
            SecureField("新密码（至少 10 位）", text: $new1).fieldBox()
            SecureField("再输一次新密码", text: $new2).fieldBox().onSubmit(save)
            if let error { ErrorBar(text: error) }
            Button(action: save) {
                if busy { Spinner(size: 16) } else { Text("修改密码") }
            }
            .buttonStyle(PrimaryButtonStyle())
            .disabled(busy)
            if forced {
                Button("退出登录") { store.logout() }.buttonStyle(.plain).foregroundColor(LC.text2).font(.lcBody)
            }
        }
        .onAppear { if old.isEmpty { old = store.loginPassword ?? "" } }
    }

    func save() {
        error = nil
        guard new1.count >= 10 else { error = "新密码至少 10 位"; return }
        guard new1 == new2 else { error = "两次输入的新密码不一样"; return }
        guard let api = store.api else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                try await api.send("POST", "/api/me/password", ["old_password": old, "new_password": new1])
                store.showToast("密码已修改")
                if forced { store.passwordChanged() }
                onDone?()
            } catch {
                self.error = APIError.from(error).message
            }
        }
    }
}

struct ForcedPasswordView: View {
    var body: some View {
        AuthContainer { ChangePasswordView(forced: true) }
    }
}

// MARK: 解锁

struct UnlockView: View {
    @EnvironmentObject var store: AppStore
    @State var code = ""
    @State var useCode = false
    @State var busy = false
    @State var error: String?
    @State var autoTried = false
    @FocusState var focus: Bool

    var canBio: Bool {
        store.me?.security.launchMethod == "biometric" && store.creds?.bioKeyData != nil && store.creds?.bioKeyId != nil && Biometric.available
    }

    var body: some View {
        AuthContainer {
            Logo(size: 72)
            Text(store.me?.user.displayName.isEmpty == false ? store.me!.user.displayName : (store.creds?.username ?? ""))
                .font(.system(size: 20, weight: .semibold)).foregroundColor(LC.text)
            Text("Limon 已锁定").font(.lcBody).foregroundColor(LC.text2)
            if canBio && !useCode {
                Button { bio() } label: {
                    HStack(spacing: 8) {
                        Icon(Biometric.kind == .touchID ? .fingerprint : .scanFace, size: 18)
                        Text("使用 \(Biometric.name) 解锁")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(busy)
                Button("改用验证码") { useCode = true; focus = true }
                    .buttonStyle(.plain).foregroundColor(LC.accent).font(.lcBody)
            } else {
                CodeField(code: $code) { submit() }.focused($focus)
                Button(action: submit) {
                    if busy { Spinner(size: 16) } else { Text("解锁") }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(busy || code.count < 6)
                if canBio {
                    Button("使用 \(Biometric.name)") { useCode = false; bio() }
                        .buttonStyle(.plain).foregroundColor(LC.accent).font(.lcBody)
                }
            }
            if let error { ErrorBar(text: error) }
            Button("退出登录") { store.logout() }
                .buttonStyle(.plain).foregroundColor(LC.text2).font(.lcBody).padding(.top, 8)
        }
        .onAppear {
            if canBio && !autoTried {
                autoTried = true
                bio()
            } else {
                focus = true
            }
        }
    }

    func submit() {
        guard code.count == 6, let api = store.api, !busy else { return }
        error = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                try await api.send("POST", "/api/auth/unlock", ["code": code])
                store.unlocked()
            } catch {
                code = ""
                self.error = APIError.from(error).message
            }
        }
    }

    func bio() {
        guard let api = store.api, let c = store.creds, let keyId = c.bioKeyId, let data = c.bioKeyData, !busy else { return }
        error = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                struct Ch: Decodable { var nonce: String; var tokenId: String? }
                let ch: Ch = try await api.call("POST", "/api/auth/unlock/challenge")
                // 挑战里带回当前令牌 ID（锁定时也能拿到）
                guard let tid = ch.tokenId ?? store.me?.tokenId ?? c.tokenId, !tid.isEmpty else {
                    self.error = "取不到本机的登录信息，请改用验证码"
                    useCode = true
                    return
                }
                let msg = unlockMessage(tokenId: tid, nonce: ch.nonce)
                let sig: Data
                do {
                    sig = try await Biometric.sign(msg, keyData: data, reason: "解锁 Limon")
                } catch {
                    if let m = Biometric.describe(error) { self.error = m }
                    useCode = true
                    focus = true
                    return
                }
                try await api.send("POST", "/api/auth/unlock/biometric", ["key_id": keyId, "nonce": ch.nonce, "signature": sig.base64EncodedString()])
                store.unlocked()
            } catch {
                self.error = APIError.from(error).message
                useCode = true
            }
        }
    }
}

// MARK: 启动中 / 连不上

struct LaunchView: View {
    @EnvironmentObject var store: AppStore
    var message: String?
    var body: some View {
        AuthContainer {
            Logo(size: 72)
            if let message {
                Text("连不上服务器").font(.system(size: 20, weight: .semibold)).foregroundColor(LC.text)
                ErrorBar(text: message)
                Button("重试") { store.retryLaunch() }.buttonStyle(PrimaryButtonStyle())
                Button("退出登录") { store.logout() }.buttonStyle(.plain).foregroundColor(LC.text2).font(.lcBody)
            } else {
                Spinner(size: 20).foregroundColor(LC.text2)
            }
        }
    }
}
