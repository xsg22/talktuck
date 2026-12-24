import SwiftUI
import AppKit

// 原生「图片式脑图」（Canvas）。数据模型见 VisualSummaryModels.swift，与 TalkTuck iOS `ImageMindVisual.swift` 同一套布局与配色。

enum ImageMindPalette {
    static let tones: [Color] = [
        Color(red: 0.49, green: 0.34, blue: 0.70),
        Color(red: 0.02, green: 0.47, blue: 0.43),
        Color(red: 0.19, green: 0.39, blue: 0.73),
        Color(red: 0.62, green: 0.36, blue: 0.09),
        Color(red: 0.33, green: 0.34, blue: 0.68),
        Color(red: 0.63, green: 0.29, blue: 0.39)
    ]

    static func tone(_ branch: Int) -> Color {
        tones[abs(branch) % tones.count]
    }
}

struct ImageMindLayout {
    struct Node: Identifiable {
        let id: Int
        let parent: Int?
        let depth: Int
        let branch: Int
        let title: String
        let frame: CGRect
    }

    let nodes: [Node]
    let bounds: CGRect
    let fontScale: CGFloat

    init(mind: ImageMind, fontScale: CGFloat = 1) {
        self.fontScale = fontScale

        func font(_ depth: Int) -> NSFont {
            switch depth {
            case 0: return .systemFont(ofSize: 20 * fontScale, weight: .bold)
            case 1: return .systemFont(ofSize: 16 * fontScale, weight: .semibold)
            default: return .systemFont(ofSize: 14 * fontScale, weight: .regular)
            }
        }

        func measure(_ text: String, depth: Int) -> CGSize {
            let font = font(depth)
            let limit: CGFloat = depth == 0 ? 190 : depth == 1 ? 156 : 176
            let single = (text as NSString).size(withAttributes: [.font: font]).width
            if single <= limit {
                return CGSize(width: ceil(single) + 2, height: ceil(font.ascender - font.descender + font.leading) + 2)
            }
            let rect = (text as NSString).boundingRect(
                with: CGSize(width: limit, height: .greatestFiniteMagnitude),
                options: [.usesLineFragmentOrigin, .usesFontLeading],
                attributes: [.font: font], context: nil)
            return CGSize(width: limit, height: ceil(rect.height) + 2)
        }

        let rootSize = measure(mind.root, depth: 0)
        let branchSizes = mind.branches.map { measure($0.title, depth: 1) }
        let leafSizes = mind.branches.map { $0.leaves.map { measure($0, depth: 2) } }

        let gutter: CGFloat = 14
        let branchColX = rootSize.width + 40
        let branchWidth = branchSizes.map(\.width).max() ?? 0
        let leafColX = branchColX + gutter + branchWidth + 34
        let leafGap: CGFloat = 9
        let branchGap: CGFloat = 20

        var branchSpans: [CGFloat] = []
        for (index, _) in mind.branches.enumerated() {
            let leaves = leafSizes[index]
            let leavesHeight = leaves.reduce(CGFloat.zero) { $0 + $1.height } + leafGap * CGFloat(max(0, leaves.count - 1))
            branchSpans.append(max(max(branchSizes[index].height, leavesHeight) + 14, leavesHeight))
        }
        let totalBranches = branchSpans.reduce(0, +) + branchGap * CGFloat(max(0, mind.branches.count - 1))
        let totalHeight = max(rootSize.height, totalBranches)

        var result: [Node] = []
        result.append(Node(id: 0, parent: nil, depth: 0, branch: 0, title: mind.root,
                           frame: CGRect(x: 0, y: (totalHeight - rootSize.height) / 2,
                                         width: rootSize.width, height: rootSize.height)))
        var nextID = 1
        var cursor: CGFloat = (totalHeight - totalBranches) / 2
        for (bIndex, branch) in mind.branches.enumerated() {
            let span = branchSpans[bIndex]
            let centerY = cursor + span / 2
            let bSize = branchSizes[bIndex]
            let branchID = nextID
            nextID += 1
            result.append(Node(id: branchID, parent: 0, depth: 1, branch: bIndex, title: branch.title,
                               frame: CGRect(x: branchColX + gutter, y: centerY - bSize.height / 2,
                                             width: bSize.width, height: bSize.height)))
            let leaves = leafSizes[bIndex]
            let leavesHeight = leaves.reduce(CGFloat.zero) { $0 + $1.height } + leafGap * CGFloat(max(0, leaves.count - 1))
            var leafY = centerY - leavesHeight / 2
            for (lIndex, leafTitle) in branch.leaves.enumerated() {
                let lSize = leaves[lIndex]
                result.append(Node(id: nextID, parent: branchID, depth: 2, branch: bIndex, title: leafTitle,
                                   frame: CGRect(x: leafColX + gutter, y: leafY, width: lSize.width, height: lSize.height)))
                nextID += 1
                leafY += lSize.height + leafGap
            }
            cursor += span + branchGap
        }
        nodes = result

        var minX: CGFloat = 0
        var minY = CGFloat.greatestFiniteMagnitude
        var maxX: CGFloat = 0
        var maxY: CGFloat = 0
        for node in result {
            minX = min(minX, node.frame.minX - 16)
            minY = min(minY, node.frame.minY)
            maxX = max(maxX, node.frame.maxX)
            maxY = max(maxY, node.frame.maxY)
        }
        bounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

struct ImageMindCamera: Equatable {
    var center: CGPoint
    var zoom: CGFloat
}

extension ImageMindLayout {
    func fit(in size: CGSize, horizontal: CGFloat = 18, vertical: CGFloat = 10, maximum: CGFloat = 1) -> ImageMindCamera {
        let width = max(1, size.width - horizontal * 2)
        let height = max(1, size.height - vertical * 2)
        let ratio = min(width / max(bounds.width, 1), height / max(bounds.height, 1))
        return ImageMindCamera(center: CGPoint(x: bounds.midX, y: bounds.midY), zoom: min(ratio, maximum))
    }
}

struct ImageMindCanvas: View {
    let layout: ImageMindLayout
    let zoom: CGFloat
    let center: CGPoint
    var leafColor: Color = TalkTuckTheme.ink

    var body: some View {
        Canvas { context, size in
            context.translateBy(x: size.width / 2 - center.x * zoom, y: size.height / 2 - center.y * zoom)
            context.scaleBy(x: zoom, y: zoom)
            let byID = Dictionary(uniqueKeysWithValues: layout.nodes.map { ($0.id, $0) })
            for node in layout.nodes {
                guard let parentID = node.parent, let parent = byID[parentID] else { continue }
                let start = CGPoint(x: parent.frame.maxX + 7, y: parent.frame.midY)
                let end = CGPoint(x: node.frame.minX - 15, y: node.frame.midY)
                let midX = start.x + (end.x - start.x) * 0.5
                var path = Path()
                path.move(to: start)
                path.addCurve(to: end,
                              control1: CGPoint(x: midX, y: start.y),
                              control2: CGPoint(x: midX, y: end.y))
                context.stroke(path, with: .color(ImageMindPalette.tone(node.branch).opacity(node.depth == 1 ? 0.6 : 0.5)),
                               style: StrokeStyle(lineWidth: node.depth == 1 ? 1.7 : 1.3, lineCap: .round))
            }
            for node in layout.nodes {
                let tone = ImageMindPalette.tone(node.branch)
                let font: Font
                let color: Color
                switch node.depth {
                case 0:
                    font = .system(size: 20 * layout.fontScale, weight: .bold)
                    color = TalkTuckTheme.ink
                case 1:
                    font = .system(size: 16 * layout.fontScale, weight: .semibold)
                    color = tone
                    context.fill(Path(ellipseIn: CGRect(x: node.frame.minX - 13, y: node.frame.midY - 3.5, width: 7, height: 7)),
                                 with: .color(tone))
                default:
                    font = .system(size: 14 * layout.fontScale, weight: .regular)
                    color = leafColor
                    context.stroke(Path(ellipseIn: CGRect(x: node.frame.minX - 13, y: node.frame.midY - 3.1, width: 6.2, height: 6.2)),
                                   with: .color(tone.opacity(0.85)), lineWidth: 1.35)
                }
                context.draw(Text(verbatim: node.title).font(font).foregroundStyle(color),
                             at: CGPoint(x: node.frame.minX, y: node.frame.midY), anchor: .leading)
            }
        }
        .accessibilityHidden(true)
    }
}

struct ImageMindPreview: View {
    let layout: ImageMindLayout

    var body: some View {
        GeometryReader { proxy in
            let fit = layout.fit(in: proxy.size, horizontal: 14, vertical: 8, maximum: 1.15)
            ImageMindCanvas(layout: layout, zoom: fit.zoom, center: fit.center)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
    }
}

/// 与 iPhone 全屏脑图一致：拖拽平移、触控板捏合/按钮缩放、「全图」复位。Mac 上用独立窗口式浮层呈现。
struct ImageMindSheet: View {
    let mind: ImageMind
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var camera: ImageMindCamera?
    @State private var viewportSize: CGSize = .zero
    @GestureState private var movement: SimultaneousGesture<DragGesture, MagnifyGesture>.Value?

    var body: some View {
        let layout = ImageMindLayout(mind: mind, fontScale: 1)
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(TalkTuckTheme.ink)
                        .frame(width: 30, height: 30)
                        .background(TalkTuckTheme.surface, in: Circle())
                        .overlay(Circle().stroke(TalkTuckTheme.border, lineWidth: 0.75))
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .focusEffectDisabled()
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel(L10n.text("关闭"))
                .accessibilityIdentifier("visual-map-close")
                Text(L10n.text("思维导图"))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(TalkTuckTheme.ink)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 4)
            GeometryReader { proxy in
                let fit = layout.fit(in: proxy.size, horizontal: 24, vertical: 24)
                let base = camera ?? fit
                let current = movement.map { moved(base, by: $0, fit: fit, size: proxy.size) } ?? base
                ZStack(alignment: .bottom) {
                    ImageMindCanvas(layout: layout, zoom: current.zoom, center: current.center)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .contentShape(Rectangle())
                        .simultaneousGesture(gesture(base: base, fit: fit, size: proxy.size))
                        .clipped()
                        .accessibilityIdentifier("visual-map-canvas")
                    controls(fit: fit, base: base, zoom: current.zoom)
                }
                .onChange(of: proxy.size, initial: true) { _, new in
                    if viewportSize != new { viewportSize = new; camera = nil }
                }
            }
        }
        .background(TalkTuckTheme.surface)
    }

    private func moved(_ base: ImageMindCamera, by value: SimultaneousGesture<DragGesture, MagnifyGesture>.Value,
                       fit: ImageMindCamera, size: CGSize) -> ImageMindCamera {
        let pan = value.first?.translation ?? .zero
        let magnification = value.second?.magnification ?? 1
        let anchor = value.second?.startAnchor ?? .center
        let zoom = max(fit.zoom, min(3, base.zoom * magnification))
        let dx = (anchor.x - 0.5) * size.width
        let dy = (anchor.y - 0.5) * size.height
        return ImageMindCamera(center: CGPoint(x: base.center.x + dx / base.zoom - (dx + pan.width) / zoom,
                                               y: base.center.y + dy / base.zoom - (dy + pan.height) / zoom),
                               zoom: zoom)
    }

    private func gesture(base: ImageMindCamera, fit: ImageMindCamera, size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 7)
            .simultaneously(with: MagnifyGesture())
            .updating($movement) { value, state, _ in state = value }
            .onEnded { value in camera = moved(base, by: value, fit: fit, size: size) }
    }

    private func zoomed(_ base: ImageMindCamera, by factor: CGFloat, fit: ImageMindCamera) -> ImageMindCamera {
        ImageMindCamera(center: base.center, zoom: max(fit.zoom, min(3, base.zoom * factor)))
    }

    private func controls(fit: ImageMindCamera, base: ImageMindCamera, zoom: CGFloat) -> some View {
        HStack(spacing: 8) {
            HStack(spacing: 0) {
                Button {
                    camera = zoomed(base, by: 1 / 1.35, fit: fit)
                } label: {
                    Label(L10n.text("缩小"), systemImage: "minus")
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .disabled(zoom <= fit.zoom + 0.001)
                .accessibilityIdentifier("visual-map-zoom-out")
                Text(Double(zoom), format: .percent.precision(.fractionLength(0)).locale(L10n.locale))
                    .monospacedDigit()
                    .frame(minWidth: 46)
                    .accessibilityIdentifier("visual-map-zoom")
                Button {
                    camera = zoomed(base, by: 1.35, fit: fit)
                } label: {
                    Label(L10n.text("放大"), systemImage: "plus")
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .disabled(zoom >= 2.999)
                .accessibilityIdentifier("visual-map-zoom-in")
            }
            .labelStyle(.iconOnly)
            .visualPill()
            Button {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) { camera = nil }
            } label: {
                Label(L10n.text("全图"), systemImage: "viewfinder")
                    .labelStyle(.titleOnly)
                    .frame(minWidth: 40, minHeight: 40)
                    .padding(.horizontal, 8)
                    .contentShape(Rectangle())
            }
            .visualPill()
            .accessibilityIdentifier("visual-map-fit")
        }
        .font(.system(size: 13, weight: .medium))
        .buttonStyle(.plain)
        .padding(.bottom, 14)
    }
}

private extension View {
    func visualPill() -> some View {
        padding(.horizontal, 4)
            .background(TalkTuckTheme.surface, in: Capsule())
            .overlay { Capsule().stroke(Color.black.opacity(0.08), lineWidth: 0.75) }
            .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
    }
}