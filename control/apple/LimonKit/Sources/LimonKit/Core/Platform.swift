import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
public typealias PlatformImage = NSImage
#else
import UIKit
import Photos
public typealias PlatformImage = UIImage
#endif

/// 平台差异：剪贴板、打开链接、保存 / 分享文件、图片处理。
@MainActor
enum Platform {
    static func copy(_ s: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        #else
        UIPasteboard.general.string = s
        #endif
    }

    static func open(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    /// 桌面弹保存对话框，手机走系统分享。
    static func save(data: Data, name: String) {
        #if os(macOS)
        let p = NSSavePanel()
        p.nameFieldStringValue = name
        p.canCreateDirectories = true
        if p.runModal() == .OK, let url = p.url {
            try? data.write(to: url)
        }
        #else
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name.isEmpty ? "文件" : name)
        try? data.write(to: url)
        share([url])
        #endif
    }

    /// 保存网页生成的图片（查看器里的 SVG、流程图 PNG）：桌面弹保存对话框，手机存相册（没有权限或失败时走系统分享）。
    /// 返回要显示的提示文字，没保存（取消、走了分享）时返回 nil。
    static func saveImage(data: Data, name: String) async -> String? {
        let name = name.isEmpty ? "图片.png" : name
        #if os(macOS)
        let p = NSSavePanel()
        p.nameFieldStringValue = name
        p.canCreateDirectories = true
        guard p.runModal() == .OK, let url = p.url else { return nil }
        do { try data.write(to: url) } catch { return "保存失败" }
        return "已保存"
        #else
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        if status == .authorized || status == .limited {
            let ok: Bool = await withCheckedContinuation { c in
                PHPhotoLibrary.shared().performChanges({
                    let opt = PHAssetResourceCreationOptions()
                    opt.originalFilename = name
                    PHAssetCreationRequest.forAsset().addResource(with: .photo, data: data, options: opt)
                }, completionHandler: { ok, _ in c.resume(returning: ok) })
            }
            if ok { return "已保存到相册" }
        }
        save(data: data, name: name)
        return nil
        #endif
    }

    #if os(iOS)
    static func share(_ items: [Any]) {
        let vc = UIActivityViewController(activityItems: items, applicationActivities: nil)
        guard let top = topViewController() else { return }
        if let pop = vc.popoverPresentationController {
            pop.sourceView = top.view
            pop.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
            pop.permittedArrowDirections = []
        }
        top.present(vc, animated: true)
    }

    static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let win = scenes.flatMap(\.windows).first { $0.isKeyWindow } ?? scenes.first?.windows.first
        var vc = win?.rootViewController
        while let p = vc?.presentedViewController { vc = p }
        return vc
    }
    #endif

    /// 剪贴板里的图片（PNG 数据）。
    static func pasteboardImage() -> Data? {
        #if os(macOS)
        let pb = NSPasteboard.general
        if let d = pb.data(forType: .png) { return d }
        if let d = pb.data(forType: .tiff), let rep = NSBitmapImageRep(data: d) { return rep.representation(using: .png, properties: [:]) }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let u = urls.first, let t = UTType(filenameExtension: u.pathExtension), t.conforms(to: .image) {
            return try? Data(contentsOf: u)
        }
        return nil
        #else
        return UIPasteboard.general.image?.pngData()
        #endif
    }

    static var pasteboardHasImage: Bool {
        #if os(macOS)
        let pb = NSPasteboard.general
        return pb.availableType(from: [.png, .tiff]) != nil
        #else
        return UIPasteboard.general.hasImages
        #endif
    }
}

enum ImageUtil {
    static func image(_ d: Data) -> PlatformImage? { PlatformImage(data: d) }

    static func swiftUI(_ i: PlatformImage) -> Image {
        #if os(macOS)
        return Image(nsImage: i)
        #else
        return Image(uiImage: i)
        #endif
    }

    /// 由数据头判断图片类型。
    static func mime(_ d: Data) -> String? {
        let b = [UInt8](d.prefix(12))
        if b.count >= 4, b[0] == 0x89, b[1] == 0x50, b[2] == 0x4E, b[3] == 0x47 { return "image/png" }
        if b.count >= 3, b[0] == 0xFF, b[1] == 0xD8, b[2] == 0xFF { return "image/jpeg" }
        if b.count >= 4, b[0] == 0x47, b[1] == 0x49, b[2] == 0x46 { return "image/gif" }
        if b.count >= 12, b[0] == 0x52, b[1] == 0x49, b[8] == 0x57, b[9] == 0x45 { return "image/webp" }
        return nil
    }

    /// 上传前处理：常见格式原样上传；HEIC 等转成 JPEG；超过 10 MB 缩小（服务器上限 10 MB）。
    static func prepare(_ d: Data, name: String) -> (Data, String, String)? {
        let base = (name as NSString).deletingPathExtension.isEmpty ? "图片" : (name as NSString).deletingPathExtension
        if let m = mime(d), d.count <= 10 << 20 {
            return (d, name.isEmpty ? base + "." + (m == "image/jpeg" ? "jpg" : String(m.dropFirst(6))) : name, m)
        }
        guard let img = image(d) else { return nil }
        var maxSide: CGFloat = 4096
        for _ in 0..<5 {
            if let j = jpeg(img, maxSide: maxSide), j.count <= 10 << 20 { return (j, base + ".jpg", "image/jpeg") }
            maxSide *= 0.7
        }
        return nil
    }

    static func jpeg(_ img: PlatformImage, maxSide: CGFloat) -> Data? {
        #if os(macOS)
        guard let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        let scale = min(1, maxSide / CGFloat(max(cg.width, cg.height)))
        let w = Int(CGFloat(cg.width) * scale), h = Int(CGFloat(cg.height) * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = ctx.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: out).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        #else
        let s = img.size
        let scale = min(1, maxSide / max(s.width * img.scale, s.height * img.scale))
        let size = CGSize(width: s.width * img.scale * scale, height: s.height * img.scale * scale)
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        let r = UIGraphicsImageRenderer(size: size, format: f).image { _ in img.draw(in: CGRect(origin: .zero, size: size)) }
        return r.jpegData(compressionQuality: 0.85)
        #endif
    }

    static func mime(forFile url: URL) -> String {
        UTType(filenameExtension: url.pathExtension)?.preferredMIMEType ?? "application/octet-stream"
    }
}
