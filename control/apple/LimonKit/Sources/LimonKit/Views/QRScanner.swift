#if os(iOS)
import SwiftUI
import AVFoundation

/// 扫服务器地址二维码（登录页，手机端）。
struct QRScannerSheet: View {
    var onCode: (String) -> Void
    @Environment(\.dismiss) var dismiss
    @State var denied = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                if denied {
                    Text("没有相机权限，请在系统设置里允许 Limon 使用相机").font(.lcBody).foregroundColor(.white).padding(24).multilineTextAlignment(.center)
                } else {
                    QRCameraView(onCode: onCode, onDenied: { denied = true }).ignoresSafeArea()
                    RoundedRectangle(cornerRadius: 16).stroke(LC.lemon, lineWidth: 3).frame(width: 240, height: 240)
                }
            }
            .navigationTitle("扫描服务器地址")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

struct QRCameraView: UIViewControllerRepresentable {
    var onCode: (String) -> Void
    var onDenied: () -> Void
    func makeUIViewController(context: Context) -> QRCameraController {
        let c = QRCameraController()
        c.onCode = onCode
        c.onDenied = onDenied
        return c
    }
    func updateUIViewController(_ c: QRCameraController, context: Context) {}
}

final class QRCameraController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    var onDenied: (() -> Void)?
    let session = AVCaptureSession()
    var preview: AVCaptureVideoPreviewLayer?
    var done = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        AVCaptureDevice.requestAccess(for: .video) { ok in
            DispatchQueue.main.async { ok ? self.setup() : self.onDenied?() }
        }
    }

    func setup() {
        guard let dev = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: dev), session.canAddInput(input) else {
            onDenied?()
            return
        }
        session.addInput(input)
        let out = AVCaptureMetadataOutput()
        guard session.canAddOutput(out) else { return }
        session.addOutput(out)
        out.setMetadataObjectsDelegate(self, queue: .main)
        out.metadataObjectTypes = [.qr]
        let p = AVCaptureVideoPreviewLayer(session: session)
        p.videoGravity = .resizeAspectFill
        p.frame = view.bounds
        view.layer.addSublayer(p)
        preview = p
        DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        if session.isRunning { session.stopRunning() }
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objs: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard !done, let o = objs.first as? AVMetadataMachineReadableCodeObject, let s = o.stringValue, !s.isEmpty else { return }
        done = true
        session.stopRunning()
        onCode?(s.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}
#endif
