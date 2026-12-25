import SwiftUI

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