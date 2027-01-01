import AppKit

// 从 App 图标（黑字白底）提取「tt + 声波」标记，生成菜单栏用的三枚模板图：
// 黑色 + alpha 遮罩，18pt 高（36px @2x），系统按明暗自动反色。
// 常驻态是 tt 声波标；录音态在右侧加实心圆点，暂停态加两条暂停竖条。
let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let source = root.appendingPathComponent("Resources/AppIcon.png")
let outputDirectory = CommandLine.arguments.count > 1
    ? URL(fileURLWithPath: CommandLine.arguments[1])
    : root.appendingPathComponent("Resources")

guard let data = try? Data(contentsOf: source), let rep = NSBitmapImageRep(data: data) else {
    fatalError("无法加载 Resources/AppIcon.png")
}
let width = rep.pixelsWide, height = rep.pixelsHigh

// 墨色 → alpha（保留抗锯齿边缘）；同时求标记包围盒。
var mask = [Double](repeating: 0, count: width * height)
var minX = width, minY = height, maxX = -1, maxY = -1
for y in 0..<height {
    for x in 0..<width {
        guard let c = rep.colorAt(x: x, y: y) else { continue }
        let luminance = 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
        let alpha = min(max((0.95 - luminance) / 0.90, 0), 1)
        mask[y * width + x] = alpha
        if alpha > 0.4 {
            minX = min(minX, x); maxX = max(maxX, x)
            minY = min(minY, y); maxY = max(maxY, y)
        }
    }
}
guard maxX > minX, maxY > minY else { fatalError("AppIcon 中未找到标记") }

let cropWidth = maxX - minX + 1, cropHeight = maxY - minY + 1
let targetHeight = 36 // 18pt @2x
let markWidth = Int((Double(cropWidth) * Double(targetHeight) / Double(cropHeight)).rounded())

var pixels = [UInt8](repeating: 0, count: cropWidth * cropHeight * 4)
for y in 0..<cropHeight {
    for x in 0..<cropWidth {
        let alpha = mask[(minY + y) * width + (minX + x)]
        let index = (y * cropWidth + x) * 4
        // 预乘黑色：rgb 为 0，只有 alpha。
        pixels[index] = 0; pixels[index + 1] = 0; pixels[index + 2] = 0
        pixels[index + 3] = UInt8((alpha * 255).rounded())
    }
}
let colorSpace = CGColorSpaceCreateDeviceRGB()
let provider = CGDataProvider(data: Data(pixels) as CFData)!
let sourceImage = CGImage(width: cropWidth, height: cropHeight, bitsPerComponent: 8, bitsPerPixel: 32,
                          bytesPerRow: cropWidth * 4, space: colorSpace,
                          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                          provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)!

enum State: String, CaseIterable {
    case idle = "MenuBarIconTemplate"
    case recording = "MenuBarIconRecordingTemplate"
    case paused = "MenuBarIconPausedTemplate"

    /// 状态标跟随标记右侧，3px（1.5pt）间隔。
    var indicatorWidth: Int {
        switch self {
        case .idle: return 0
        case .recording: return 10  // 5pt 实心圆点
        case .paused: return 13     // 两条 5px 竖条 + 3px 间隔
        }
    }
}

for state in State.allCases {
    let gap = state == .idle ? 0 : 3
    let canvasWidth = markWidth + gap + state.indicatorWidth
    let context = CGContext(data: nil, width: canvasWidth, height: targetHeight, bitsPerComponent: 8,
                            bytesPerRow: 0, space: colorSpace,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.interpolationQuality = .high
    context.draw(sourceImage, in: CGRect(x: 0, y: 0, width: markWidth, height: targetHeight))
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    let x0 = markWidth + gap
    switch state {
    case .idle:
        break
    case .recording:
        context.fillEllipse(in: CGRect(x: x0, y: 13, width: 10, height: 10))
    case .paused:
        context.addPath(CGPath(roundedRect: CGRect(x: x0, y: 9, width: 5, height: 18), cornerWidth: 2, cornerHeight: 2, transform: nil))
        context.addPath(CGPath(roundedRect: CGRect(x: x0 + 8, y: 9, width: 5, height: 18), cornerWidth: 2, cornerHeight: 2, transform: nil))
        context.fillPath()
    }
    let output = outputDirectory.appendingPathComponent("\(state.rawValue).png")
    try NSBitmapImageRep(cgImage: context.makeImage()!).representation(using: .png, properties: [:])!.write(to: output)
    print("\(state.rawValue) \(canvasWidth)x\(targetHeight) @2x → \(output.path)")
}
