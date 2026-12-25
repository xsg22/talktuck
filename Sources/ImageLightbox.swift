import SwiftUI
import AppKit
import UniformTypeIdentifiers

/// 全窗口图片查看层：只呈现图片内容 + 半透明遮罩，点击遮罩即可关闭，不显示外框或关闭按钮。
final class ImageLightboxCenter: ObservableObject {
    @Published var item: ImageLightboxItem?

    func showPoster(template: VisualTemplate, summary: VisualSummary) {
        withAnimation(.easeOut(duration: 0.16)) {
            item = ImageLightboxItem(content: AnyView(PosterLightboxView(template: template, summary: summary)))
        }
    }

    func showMindMap(_ mind: ImageMind) {
        withAnimation(.easeOut(duration: 0.16)) {
            item = ImageLightboxItem(content: AnyView(ImageMindLightboxView(mind: mind)))
        }
    }

    func showPhoto(url: URL?) {
        withAnimation(.easeOut(duration: 0.16)) {
            item = ImageLightboxItem(content: AnyView(TranscriptPhotoLightboxView(url: url)))
        }
    }

    func dismiss() {
        withAnimation(.easeOut(duration: 0.14)) { item = nil }
    }
}

struct ImageMindLightboxView: View {
    let mind: ImageMind

    var body: some View {
        GeometryReader { proxy in
            ImageMindSheet(mind: mind)
                .frame(width: min(920, max(320, proxy.size.width - 120)),
                       height: min(640, max(280, proxy.size.height - 120)))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct ImageLightboxItem: Identifiable {
    let id = UUID()
    let content: AnyView
}

struct ImageLightboxOverlay: View {
    let content: AnyView
    let dismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .ignoresSafeArea()
                .contentShape(Rectangle())
                .onTapGesture(perform: dismiss)
                .accessibilityIdentifier("image-lightbox-mask")
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("image-lightbox")
    }
}

// MARK: - 图片右键操作（复制 / 存储）

/// 图片查看层共用的右键菜单：复制到剪贴板、打开保存面板存到本地（默认「下载」目录）。
extension View {
    func imagePreviewContextMenu(copy: @escaping () -> Void, save: @escaping () -> Void) -> some View {
        contextMenu {
            Button(action: copy) { Text(L10n.text("复制图片")) }
            Button(action: save) { Text(L10n.text("存储图片…")) }
        }
    }
}

@MainActor
enum ImageLightboxExport {
    static func copy(_ image: NSImage) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
    }

    static func savePNG(_ image: NSImage, suggestedName: String) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let data = rep.representation(using: .png, properties: [:]) else { return }
        presentSavePanel(suggestedName: suggestedName, contentType: .png) { url in
            try data.write(to: url, options: .atomic)
        }
    }

    static func saveFile(_ source: URL, suggestedName: String) {
        let ext = source.pathExtension
        let type = ext.isEmpty ? UTType.jpeg : (UTType(filenameExtension: ext) ?? .jpeg)
        presentSavePanel(suggestedName: suggestedName, contentType: type) { url in
            guard source.standardizedFileURL != url.standardizedFileURL else { return }
            let data = try Data(contentsOf: source)
            try data.write(to: url, options: .atomic)
        }
    }

    static func renderPoster(template: VisualTemplate, summary: VisualSummary) -> NSImage? {
        let content = PosterPageMac(template: template, summary: summary)
            .frame(width: 460)
            .background(Color.white)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        renderer.proposedSize = ProposedViewSize(width: 460, height: nil)
        return renderer.nsImage
    }

    static func renderMindMap(_ mind: ImageMind, colorScheme: ColorScheme) -> NSImage? {
        let layout = ImageMindLayout(mind: mind, fontScale: 1)
        let size = CGSize(width: max(320, ceil(layout.bounds.width) + 64),
                          height: max(200, ceil(layout.bounds.height) + 64))
        let center = CGPoint(x: layout.bounds.midX, y: layout.bounds.midY)
        let content = ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(TalkTuckTheme.surface)
            ImageMindCanvas(layout: layout, zoom: 1, center: center)
                .frame(width: size.width, height: size.height)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(TalkTuckTheme.border, lineWidth: 0.75))
        .environment(\.colorScheme, colorScheme)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        renderer.proposedSize = ProposedViewSize(width: size.width, height: size.height)
        return renderer.nsImage
    }

    private static func presentSavePanel(suggestedName: String, contentType: UTType, write: @escaping (URL) throws -> Void) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [contentType]
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        if let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            panel.directoryURL = downloads
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try write(url) }
        catch {
            let alert = NSAlert()
            alert.messageText = L10n.text("保存失败")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }
}
