// 从 TalkTuck iPhone 移植的每日回顾像素场景渲染器（SceneRenderer + DailyLandscapes + SceneMotion）。
// 保持与 iPhone 相同的 224×112 画格、9 级灰、抖动曝光与逐帧动画策略。

import Foundation
import CoreGraphics

struct SeededSceneRNG {
    private var state: UInt64

    init(seed: String) {
        var hashed: UInt64 = 0x9E37_79B9_7F4A_7C15
        for scalar in seed.unicodeScalars {
            hashed = (hashed ^ UInt64(scalar.value)) &* 0x0000_0100_0000_01B3
        }
        state = hashed == 0 ? 0x9E37_79B9_7F4A_7C15 : hashed
    }

    mutating func next() -> Double {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z = z ^ (z >> 31)
        return Double(z >> 11) / Double(UInt64(1) << 53)
    }

    mutating func value(_ lower: Double, _ upper: Double) -> Double { lower + (upper - lower) * next() }
    mutating func int(_ lower: Int, _ upper: Int) -> Int { lower + Int(next() * Double(upper - lower + 1)) }
}

enum SceneRenderer {
    static let width = 224
    static let height = 112
    /// Nine evenly spread greys, brightest first; the card background is the lightest.
    static let palette: [Double] = [242, 224, 200, 172, 140, 108, 76, 46, 20]
    static let bayer: [Int] = [0, 8, 2, 10, 12, 4, 14, 6, 3, 11, 1, 9, 15, 7, 13, 5]

    /// Rasterize the terrain once. Each tick copies just 24.5 KiB of indexed
    /// greys and inks the moving objects; no terrain generation or full-frame
    /// dithering happens in the animation loop.
    final class Plate {
        let paper: [UInt8]
        let motion: [SceneMotion]
        let dark: Bool
        let still: CGImage

        init(paper: [UInt8], motion: [SceneMotion], dark: Bool = false) {
            self.paper = paper
            self.motion = motion
            self.dark = dark
            var ink = SceneInk(pixels: paper)
            ink.draw(motion, tick: 0)
            self.still = SceneRenderer.makeImage(ink.pixels, dark: dark)
        }

        func image(tick: Int, exposure: Int = 8) -> CGImage {
            if exposure >= 8 && tick == 0 { return still }
            var ink = SceneInk(pixels: paper)
            if exposure < 8 {
                ink.develop(step: exposure)
            } else {
                ink.draw(motion, tick: tick)
            }
            return SceneRenderer.makeImage(ink.pixels, dark: dark)
        }
    }

    private static let cache: NSCache<NSString, Plate> = {
        let cache = NSCache<NSString, Plate>()
        cache.countLimit = 12
        return cache
    }()

    static func plate(scene: LittleTDailyScene, seed: String, hasContent: Bool = true, dark: Bool = false) -> Plate {
        let key = "\(scene.mode.rawValue)|\(scene.tone.rawValue)|\(scene.weather.rawValue)|\(scene.horizon)|\(hasContent)|\(dark)|\(seed)" as NSString
        if let hit = cache.object(forKey: key) { return hit }
        var painter = ScenePainter(seed: seed)
        let paper = painter.paint(scene)
        if !hasContent {
            // An empty draft has a quiet sky before the first recording.
            painter.motion.removeAll {
                switch $0 {
                case .walk, .bird, .steam, .moth: return true
                default: return false
                }
            }
            if painter.motion.isEmpty {
                painter.motion.append(.cloud)
            }
        } else if scene.weather == .clear, ![.lamp, .library, .greenhouse].contains(scene.mode) {
            var chance = SeededSceneRNG(seed: seed + "|visitor")
            if chance.int(0, 11) == 0 {
                painter.motion.append(scene.tone == .night ? .meteor : .visitor)
            }
        }
        let plate = Plate(paper: paper, motion: painter.motion, dark: dark)
        cache.setObject(plate, forKey: key)
        return plate
    }

    static func image(scene: LittleTDailyScene, seed: String) -> CGImage {
        plate(scene: scene, seed: seed).still
    }

    static func quantize(_ source: [Double]) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = y * width
            for x in 0..<width {
                let value = min(palette[0], max(palette[palette.count - 1], source[row + x]))
                var index = 0
                while index < palette.count && palette[index] > value { index += 1 }
                index = min(max(index, 1), palette.count - 1)
                let high = palette[index - 1]
                let low = palette[index]
                let level = (high - value) / max(0.001, high - low)
                let threshold = Double(bayer[(y % 4) * 4 + (x % 4)]) / 16.0
                out[row + x] = UInt8(level > threshold ? low : high)
            }
        }
        return out
    }

    /// 暗色模式的「夜景曝光」：保持原来的 9 级明暗关系，把纸白与墨色整体压到低照度炭灰色阶，
    /// 再略收中间调（gamma > 1），让夜空贴近卡面、山脊与公路的轮廓仍然分得开，
    /// 避免白底像素画在深色界面里成为整页最亮的一块。
    private static let darkPaper = (r: 60.0, g: 66.0, b: 62.0)
    private static let darkInk = (r: 12.0, g: 16.0, b: 15.0)
    private static let darkGamma = 1.45

    private static func darkPixels(_ gray: [UInt8]) -> [UInt8] {
        var out = [UInt8](repeating: 255, count: gray.count * 4)
        let low = palette[palette.count - 1]
        let high = palette[0]
        for i in gray.indices {
            let t = min(1, max(0, (Double(gray[i]) - low) / (high - low)))
            let tone = pow(t, darkGamma)
            out[i * 4] = UInt8(darkInk.r + tone * (darkPaper.r - darkInk.r))
            out[i * 4 + 1] = UInt8(darkInk.g + tone * (darkPaper.g - darkInk.g))
            out[i * 4 + 2] = UInt8(darkInk.b + tone * (darkPaper.b - darkInk.b))
        }
        return out
    }

    private static func makeImage(_ gray: [UInt8], dark: Bool = false) -> CGImage {
        // The immutable byte buffer is always exactly width × height, with no row padding.
        if dark {
            let provider = CGDataProvider(data: Data(darkPixels(gray)) as CFData)!
            return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                           bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                           bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                           provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        }
        let provider = CGDataProvider(data: Data(gray) as CFData)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 8,
                       bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }
}

struct SceneCanvas {
    static let width = SceneRenderer.width
    static let height = SceneRenderer.height
    var pixels: [Double]

    static let widthD = Double(width)
    static let heightD = Double(height)

    /// Half-to-even, so a coordinate landing exactly on .5 snaps the same way as
    /// the reference renderer instead of always rounding up.
    static func evenRound(_ value: Double) -> Double {
        let floor = value.rounded(.down)
        let fraction = value - floor
        if fraction > 0.5 { return floor + 1 }
        if fraction < 0.5 { return floor }
        return floor.truncatingRemainder(dividingBy: 2) == 0 ? floor : floor + 1
    }

    init() { pixels = Array(repeating: 242, count: Self.width * Self.height) }

    mutating func point(_ x: Double, _ y: Double, _ value: Double) {
        let px = Int(x), py = Int(y)
        guard px >= 0, px < Self.width, py >= 0, py < Self.height else { return }
        pixels[py * Self.width + px] = value
    }

    mutating func fill(_ x: Double, _ y: Double, _ width: Double, _ height: Double, _ value: Double) {
        let x0 = max(0, Int(Self.evenRound(x))), y0 = max(0, Int(Self.evenRound(y)))
        let x1 = min(Self.width, Int(Self.evenRound(x + width))), y1 = min(Self.height, Int(Self.evenRound(y + height)))
        guard x1 > x0, y1 > y0 else { return }
        for row in y0..<y1 {
            let base = row * Self.width
            for column in x0..<x1 { pixels[base + column] = value }
        }
    }

    mutating func line(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double, _ value: Double) {
        var cx = Int(Self.evenRound(x0)), cy = Int(Self.evenRound(y0))
        let tx = Int(Self.evenRound(x1)), ty = Int(Self.evenRound(y1))
        let dx = abs(tx - cx), dy = -abs(ty - cy)
        let sx = cx < tx ? 1 : -1, sy = cy < ty ? 1 : -1
        var error = dx + dy
        while true {
            point(Double(cx), Double(cy), value)
            if cx == tx && cy == ty { break }
            let e2 = 2 * error
            if e2 >= dy { error += dy; cx += sx }
            if e2 <= dx { error += dx; cy += sy }
        }
    }

    mutating func polygon(_ points: [(Double, Double)], _ value: Double) {
        shaded(points) { _ in value }
    }

    mutating func shaded(_ points: [(Double, Double)], _ value: (Int) -> Double) {
        guard points.count > 2 else { return }
        let ys = points.map { $0.1 }
        guard let lowest = ys.min(), let highest = ys.max() else { return }
        let fromY = max(0, Int(lowest.rounded(.down)))
        let toY = min(Self.height - 1, Int(highest.rounded(.up)))
        guard toY >= fromY else { return }
        let count = points.count
        for y in fromY...toY {
            let sample = Double(y) + 0.5
            var crossings: [Double] = []
            for index in 0..<count {
                let a = points[index]
                let b = points[(index + 1) % count]
                if (a.1 <= sample && sample < b.1) || (b.1 <= sample && sample < a.1) {
                    crossings.append(a.0 + (sample - a.1) * (b.0 - a.0) / (b.1 - a.1))
                }
            }
            crossings.sort()
            var index = 0
            while index + 1 < crossings.count {
                let fromX = max(0, Int(ceil(crossings[index] - 0.5)))
                let toX = min(Self.width, Int(ceil(crossings[index + 1] - 0.5)))
                if toX > fromX {
                    let base = y * Self.width
                    let color = value(y)
                    for column in fromX..<toX { pixels[base + column] = color }
                }
                index += 2
            }
        }
    }

    mutating func gradient(_ points: [(Double, Double)], _ top: Double, _ bottom: Double) {
        let ys = points.map { $0.1 }
        guard let low = ys.min(), let high = ys.max() else { return }
        let span = max(1, high - low)
        shaded(points) { y in
            let t = min(1, max(0, (Double(y) + 0.5 - low) / span))
            return top + (bottom - top) * t
        }
    }

    mutating func ellipse(_ cx: Double, _ cy: Double, _ rx: Double, _ ry: Double, _ value: Double) {
        let fromY = max(0, Int(cy - ry))
        let toY = min(Self.height - 1, Int(cy + ry))
        guard toY >= fromY, rx > 0, ry > 0 else { return }
        for y in fromY...toY {
            let dy = (Double(y) + 0.5 - cy) / ry
            guard abs(dy) <= 1 else { continue }
            let dx = rx * (1 - dy * dy).squareRoot()
            let fromX = max(0, Int(ceil(cx - dx - 0.5)))
            let toX = min(Self.width, Int(ceil(cx + dx - 0.5)))
            if toX > fromX {
                let base = y * Self.width
                for column in fromX..<toX { pixels[base + column] = value }
            }
        }
    }
}

struct ScenePainter {
    var canvas = SceneCanvas()
    var motion: [SceneMotion] = []
    var rng: SeededSceneRNG

    init(seed: String) { rng = SeededSceneRNG(seed: seed) }

    /// Each motif has its own safe band for the horizon. The global clamp in
    /// `LittleTDailyScene` allows 0.5–0.8 for every mode, but a tree drawn at
    /// 0.5 puts its canopy off the top edge of the frame. Clamp per motif so a
    /// structurally valid parameter can never produce a broken picture.
    static func safeHorizon(_ mode: LittleTDailyScene.Mode, _ value: Double) -> Double {
        let band: (low: Double, high: Double)
        switch mode {
        // A motif that carries its weight low (a valley, a road, stepping stones)
        // must not be handed a two-thirds sky: the subject ends up a thin strip
        // under empty air. Each band is the range the composition was drawn in.
        case .path: band = (0.57, 0.78)
        case .converge: band = (0.50, 0.64)
        case .narrow: band = (0.56, 0.72)
        case .milestone: band = (0.54, 0.72)
        case .rhythm: band = (0.56, 0.74)
        case .tree: band = (0.73, 0.80)
        case .pair: band = (0.68, 0.80)
        case .spread: band = (0.60, 0.78)
        default: band = (0.50, 0.80)
        }
        return min(band.high, max(band.low, value))
    }

    mutating func paint(_ scene: LittleTDailyScene) -> [UInt8] {
        let horizon = (SceneCanvas.heightD * Self.safeHorizon(scene.mode, scene.horizon)).rounded()
        // pair and spread paint their own dusk; the band would sit where the
        // reference renderer leaves the sky untouched
        if scene.tone == .dusk && scene.mode != .pair && scene.mode != .spread {
            duskBand(horizon)
        }
        switch scene.mode {
        case .path: paintPath(horizon, scene.tone)
        case .tree: paintTree(horizon, scene.tone)
        case .summit: paintSummit(horizon, scene.tone)
        case .lamp: paintLamp(horizon, scene.tone)
        case .street: paintStreet(horizon, scene.tone)
        case .converge: paintConverge(horizon, scene.tone)
        case .narrow: paintNarrow(horizon, scene.tone)
        case .pair: paintPair(horizon, scene.tone)
        case .rhythm: paintRhythm(horizon, scene.tone)
        case .milestone: paintMilestone(horizon, scene.tone)
        case .spread: paintSpread(horizon, scene.tone)
        case .lighthouse, .sailboat, .bridge, .train, .cableway, .mill, .balloon,
             .cabin, .camp, .observatory, .library, .greenhouse, .kite:
            paintLandscape(scene, horizon: horizon)
        }
        if [.path, .narrow, .milestone, .summit].contains(scene.mode) {
            if scene.tone == .night { motion.append(.twinkle(144, 18)) }
            else if scene.tone == .dusk || scene.mode == .summit { motion.append(.cloud) }
        }
        if scene.weather == .rain && ![.lamp, .library, .greenhouse, .camp].contains(scene.mode) {
            motion.append(.rain)
        }
        return SceneRenderer.quantize(canvas.pixels)
    }

    // MARK: terrain growth

    /// Layered value noise: broad swell, mid ridge, fine grain. Sampling is
    /// smoothstep-interpolated between the knots so no layer shows a hard corner.
    private mutating func terrainLayers(_ octaves: Int, _ baseStep: Int) -> [[(x: Double, v: Double)]] {
        var layers: [[(x: Double, v: Double)]] = []
        for k in 0..<octaves {
            let step = max(3, baseStep / (1 << k))
            let amp = 1.0 / Double(1 << k)
            var points: [(x: Double, v: Double)] = []
            var x = -8
            while x <= SceneCanvas.width + 8 {
                points.append((Double(x), rng.value(-1, 1) * amp))
                x += step
            }
            layers.append(points)
        }
        return layers
    }

    private static func sample(_ layers: [[(x: Double, v: Double)]], _ x: Double) -> Double {
        var total = 0.0
        for points in layers {
            for index in 0..<(points.count - 1) {
                let a = points[index]
                let b = points[index + 1]
                if a.x <= x && x <= b.x {
                    var t = (x - a.x) / max(1, b.x - a.x)
                    t = t * t * (3 - 2 * t)
                    total += a.v + (b.v - a.v) * t
                    break
                }
            }
        }
        return total
    }

    mutating func ridgeFBM(_ base: Double, _ amplitude: Double, _ top: Double, _ bottom: Double,
                                  octaves: Int, step: Int) {
        let layers = terrainLayers(octaves, step)
        var points: [(Double, Double)] = []
        var x = -8
        while x <= SceneCanvas.width + 8 {
            points.append((Double(x), SceneCanvas.evenRound(base + Self.sample(layers, Double(x)) * amplitude)))
            x += 2
        }
        points.append((SceneCanvas.widthD + 8, SceneCanvas.heightD + 4))
        points.append((-8, SceneCanvas.heightD + 4))
        canvas.gradient(points, top, bottom)
    }

    // MARK: pieces

    mutating func moon(_ cx: Double, _ cy: Double, _ radius: Double) {
        canvas.ellipse(cx, cy, radius, radius, 20)
        canvas.ellipse(cx + max(2, radius), cy + 1, radius, radius, 242)
    }

    mutating func stars(upTo maxY: Double, count: Int = 30) {
        guard maxY >= 6 else { return }
        for _ in 0..<count {
            let x = Double(rng.int(4, SceneCanvas.width - 5))
            let y = Double(rng.int(3, Int(maxY)))
            canvas.point(x, y, 20)
            let roll = rng.next()
            if roll < 0.10 {
                canvas.fill(x - 1, y, 3, 1, 20)
                canvas.fill(x, y - 1, 1, 3, 20)
            } else if roll < 0.24 {
                canvas.fill(x - 1, y, 3, 1, 20)
            }
        }
    }

    /// A slow drift of ground grain: denser near the viewer, thinning with distance,
    /// skewed by the wind so the ground carries the same direction as the light.
    mutating func scatter(_ x0: Double, _ x1: Double, _ y0: Double, _ y1: Double,
                                  _ count: Int, _ value: Double, near: Double = 1, wind: Double = 0) {
        for _ in 0..<count {
            let t = pow(rng.next(), near)
            let x = x0 + (x1 - x0) * rng.next() + wind * t * 6
            let y = y0 + (y1 - y0) * t
            let size: Double = t > 0.55 ? 1 : (rng.next() < 0.3 ? 2 : 1)
            canvas.fill(x.rounded(), y.rounded(), size, 1, value)
        }
    }

    mutating func birds(_ cx: Double, _ cy: Double, _ count: Int = 3) {
        for i in 0..<count {
            let x = cx + Double(i) * Double(rng.int(7, 12)) + Double(rng.int(-2, 2))
            let y = cy + Double(rng.int(-4, 4))
            motion.append(.bird(Int(x), Int(y), i))
        }
    }

    /// Recursive limb: bends toward the light, sags under its own weight, thins out
    /// toward the tips. The crown is therefore never the same twice.
    private mutating func grow(_ x: Double, _ y: Double, _ angle: Double, _ length: Double,
                               _ depth: Int, _ lightAngle: Double, _ vigor: Double = 1) {
        guard depth > 0, length >= 1.6 else { return }
        var heading = angle
        let towardLight = atan2(sin(lightAngle - heading), cos(lightAngle - heading))
        heading += towardLight * 0.06
        heading += (1.0 / Double(max(1, depth))) * 0.06
        let x1 = x + cos(heading) * length
        let y1 = y + sin(heading) * length
        // Let a few outer tips bend around their real branch joints, with
        // wind travelling from the left tree to the right tree.
        if depth == 1 && Int(x1 + y1).isMultiple(of: 5) {
            motion.append(.twig(Int(x.rounded()), Int(y.rounded()), Int(x1.rounded()), Int(y1.rounded())))
        } else {
            canvas.line(x, y, x1, y1, 20)
        }
        if depth <= 2 && rng.next() < 0.12 {
            canvas.point(x1, y1, 20)
            if rng.next() < 0.4 {
                canvas.point(x1 + Double(rng.int(-1, 1)), y1 + 1, 20)
            }
        }
        let branches = depth > 4 ? 2 : rng.int(2, 3)
        for _ in 0..<branches {
            let wide: Double = (depth >= 2 && depth <= 5) ? 1.25 : 0.85
            let spread = rng.value(-0.72, 0.72) * wide
            let shrink = rng.value(0.62, 0.80) * vigor
            grow(x1, y1, heading + spread, length * shrink, depth - 1, lightAngle, vigor * 0.99)
        }
    }

    private mutating func walker(_ x: Double, _ y: Double, _ value: Double, stride: Int = 1, shadow: Double? = nil) {
        canvas.fill(x, y - 10, 2, 2, value)
        canvas.fill(x, y - 8, 3, 5, value)
        if stride > 0 {
            canvas.point(x - 1, y - 7, value)
            canvas.point(x + 3, y - 6, value)
        }
        canvas.point(x, y - 3, value)
        canvas.point(x - Double(stride), y - 2, value)
        canvas.point(x - Double(stride), y - 1, value)
        canvas.point(x + 2, y - 3, value)
        canvas.point(x + 2 + Double(stride), y - 2, value)
        canvas.point(x + 2 + Double(stride), y - 1, value)
        if let shadow {
            canvas.fill(x - 6, y, 9, 1, shadow)
        }
    }

    mutating func sitter(_ x: Double, _ y: Double, _ value: Double) {
        canvas.fill(x, y - 6, 2, 2, value)
        canvas.fill(x, y - 4, 3, 3, value)
        canvas.fill(x + 1, y - 1, 3, 1, value)
    }

    mutating func duskBand(_ horizon: Double) {
        canvas.gradient([(0, horizon - 18), (SceneCanvas.widthD, horizon - 18),
                         (SceneCanvas.widthD, horizon), (0, horizon)], 242, 184)
    }

    // MARK: scenes

    private mutating func paintPath(_ horizon: Double, _ tone: LittleTDailyScene.Tone) {
        if tone == .night {
            stars(upTo: horizon - 24)
            moon(58, 24, 5)
        } else {
            birds(150, 34, 3)
        }
        ridgeFBM(horizon - 20, 7, 186, 138, octaves: 3, step: 22)
        ridgeFBM(horizon - 11, 5, 104, 58, octaves: 3, step: 16)
        ridgeFBM(horizon - 4, 3, 62, 34, octaves: 2, step: 10)
        let bottom = SceneCanvas.heightD
        canvas.gradient([(0, horizon), (SceneCanvas.widthD, horizon),
                         (SceneCanvas.widthD, bottom), (0, bottom)], 36, 20)
        scatter(4, SceneCanvas.widthD - 4, horizon + 2, bottom - 2, 90, 62, near: 1.6, wind: -1)
        let center = SceneCanvas.widthD / 2
        canvas.gradient([(center - 2, horizon), (center + 2, horizon),
                         (center + 31, bottom), (center - 31, bottom)], 108, 74)
        canvas.line(center - 2, horizon, center - 31, bottom, 242)
        canvas.line(center + 2, horizon, center + 31, bottom, 242)
        // light falls from the left, so only that half of the road catches it
        canvas.gradient([(center - 2, horizon), (center, horizon),
                         (center - 4, bottom), (center - 31, bottom)], 132, 96)
        var y = horizon + 4
        while y < bottom - 2 {
            let t = (y - horizon) / (bottom - horizon)
            let dash = 2 + t * 4
            let half = 0.5 + t * 1.5
            canvas.fill(center - half, y, half * 2, dash, 242)
            y += dash + 3 + t * 4
        }
        motion.append(.walk(105, Int(horizon) + 18, 46))
    }

    private mutating func paintTree(_ horizon: Double, _ tone: LittleTDailyScene.Tone) {
        let lightAngle = -Double.pi * 0.72
        if tone == .night {
            stars(upTo: horizon - 26)
            moon(170, 22, 4)
        } else {
            birds(150, 30, 2)
        }
        let ground = horizon + 12
        canvas.gradient([(10, ground + 2), (118, ground - 2), (156, ground + 6),
                         (120, ground + 13), (26, ground + 13)], 172, 238)
        scatter(12, 150, ground + 3, ground + 12, 60, 196, near: 1.4, wind: -1)
        canvas.line(0, ground + 2, SceneCanvas.widthD, ground - 2, 20)
        scatter(150, SceneCanvas.widthD - 4, ground - 1, ground + 4, 26, 150, near: 1.2)
        let trunk = 62.0
        canvas.fill(trunk - 1, ground - 19, 3, 19, 20)
        canvas.fill(trunk, ground - 26, 2, 8, 20)
        grow(trunk + 1, ground - 25, -Double.pi / 2 - 0.26, 20, 7, lightAngle)
        grow(trunk + 1, ground - 25, -Double.pi / 2 + 0.30, 19, 7, lightAngle)
        grow(trunk + 1, ground - 17, -Double.pi / 2 + 1.15, 15, 6, lightAngle, 0.95)
        grow(trunk + 1, ground - 17, -Double.pi / 2 - 1.15, 14, 6, lightAngle, 0.95)
        sitter(trunk + 7, ground, 20)
        motion.append(.leaves(86, Int(ground), 42, 0))
        canvas.fill(trunk + 4, ground, 12, 1, 150)
        for _ in 0..<6 {
            canvas.point(trunk + Double(rng.int(16, 46)), ground - Double(rng.int(2, 30)), 20)
        }
    }

    private mutating func paintSummit(_ horizon: Double, _ tone: LittleTDailyScene.Tone) {
        if tone == .night {
            stars(upTo: horizon - 32)
            moon(184, 18, 4)
        }
        birds(30, 30, 2)
        ridgeFBM(horizon - 13, 7, 190, 146, octaves: 3, step: 20)
        ridgeFBM(horizon - 6, 4, 150, 112, octaves: 2, step: 12)
        let apex = (84.0, horizon - 42)
        let foot = horizon + 8
        canvas.polygon([apex, (26.0, foot), (84.0, foot)], 28)
        canvas.gradient([apex, (84.0, foot), (152.0, foot)], 56, 116)
        // ridge lines catching the light down the sunlit face
        for k in 0..<4 {
            let t = 0.25 + Double(k) * 0.18
            let x0 = apex.0 + (152 - apex.0) * t
            let y0 = apex.1 + (foot - apex.1) * t
            canvas.line(x0, y0, x0 + 10, y0 + 7, 150)
        }
        canvas.gradient([(152, horizon - 24), (118, foot), (200, foot)], 96, 146)
        canvas.gradient([(0, foot), (SceneCanvas.widthD, foot),
                         (SceneCanvas.widthD, SceneCanvas.heightD), (0, SceneCanvas.heightD)], 42, 20)
        scatter(2, SceneCanvas.widthD - 2, horizon + 10, SceneCanvas.heightD - 2, 70, 66, near: 1.5, wind: -1)
        walker(apex.0 - 1, apex.1, 20, stride: 0)
    }

    private mutating func paintLamp(_ horizon: Double, _ tone: LittleTDailyScene.Tone) {
        let desk = 82.0
        motion.append(.steam(90, 77))
        motion.append(.twinkle(176, 49))
        canvas.fill(30, desk, 122, 1, 20)
        canvas.fill(34, desk + 1, 1, 14, 20)
        canvas.fill(146, desk + 1, 1, 14, 20)
        canvas.gradient([(43, 66), (59, 66), (68, desk), (34, desk)], 208, 240)
        canvas.polygon([(47, 58), (55, 58), (59, 66), (43, 66)], 20)
        canvas.fill(50, 66, 1, 14, 20)
        canvas.fill(47, desk - 2, 8, 2, 20)
        canvas.fill(70, desk - 2, 11, 2, 20)
        canvas.fill(72, desk - 4, 8, 2, 20)
        canvas.fill(88, desk - 4, 4, 4, 20)
        canvas.point(92, desk - 3, 20)
        canvas.fill(116, 61, 3, 3, 20)
        canvas.fill(115, 64, 4, 12, 20)
        canvas.fill(110, 69, 6, 1, 20)
        canvas.fill(112, 76, 12, 1, 20)
        canvas.fill(124, 62, 1, 15, 20)
        canvas.fill(113, 77, 1, 18, 20)
        canvas.fill(123, 77, 1, 18, 20)
        canvas.fill(160, 32, 50, 50, 20)
        canvas.fill(162, 34, 46, 46, 242)
        canvas.fill(184, 34, 1, 46, 20)
        moon(199, 44, 4)
        for _ in 0..<7 {
            let sx = rng.int(164, 205)
            let sy = rng.int(36, 62)
            if !(183...185).contains(sx) { canvas.point(Double(sx), Double(sy), 20) }
        }
        // the city beyond the glass, far layer paler and nearer layer solid
        for (layer, settings) in [(0, (150.0, 74.0, 5)), (1, (20.0, 80.0, 9))] {
            var x = 163.0
            while x < 206 {
                let width = Double(rng.int(3, 6))
                let height = Double(rng.int(2, settings.2))
                if x + width < 208 && !(183...185).contains(Int(x)) {
                    canvas.fill(x, settings.1 - height, width, height, settings.0)
                    if layer == 1 {
                        var wy = settings.1 - height + 2
                        while wy < settings.1 - 1 {
                            if rng.next() < 0.5 { canvas.point(x + 1, wy, 242) }
                            wy += 3
                        }
                    }
                }
                x += width + Double(rng.int(1, 2))
            }
        }
        canvas.fill(158, 82, 54, 1, 20)
        canvas.gradient([(30, desk + 1), (152, desk + 1), (150, desk + 8), (32, desk + 8)], 226, 242)
    }

    private mutating func paintStreet(_ horizon: Double, _ tone: LittleTDailyScene.Tone) {
        if tone == .night { stars(upTo: 24, count: 18) }
        let center = SceneCanvas.widthD / 2
        canvas.gradient([(0, horizon), (SceneCanvas.widthD, horizon),
                         (SceneCanvas.widthD, SceneCanvas.heightD), (0, SceneCanvas.heightD)], 48, 24)
        canvas.polygon([(center - 2, horizon), (center + 2, horizon),
                        (center + 26, SceneCanvas.heightD), (center - 26, SceneCanvas.heightD)], 230)
        var y = horizon + 4
        while y < SceneCanvas.heightD - 2 {
            let t = (y - horizon) / (SceneCanvas.heightD - horizon)
            canvas.fill(center - 0.5 - t, y, 1 + 2 * t, 2 + t * 3, 46)
            y += 5 + t * 5
        }
        // perspective block: each house one step deeper shrinks, drops, and packs
        // its windows tighter, so the facade walks away toward the vanishing point
        for side in [-1.0, 1.0] {
            var edge: Double = side < 0 ? 0 : SceneCanvas.widthD
            var depth = 0.0
            for _ in 0..<7 {
                let t = depth
                let width = Double(max(6, Int(Double(rng.int(16, 24)) * (1 - t * 0.72))))
                let top = Double(Int(Double(rng.int(24, 44)) + t * 40))
                let bottom = Double(Int(horizon + 26 - t * 24))
                let x0 = side < 0 ? edge : edge - width
                canvas.fill(x0, top, width, bottom - top, 20)
                let gap = t < 0.4 ? 3 : 2
                var wy = top + 3
                while wy < bottom - 2 {
                    var wx = x0 + 2
                    while wx < x0 + width - 1 {
                        if rng.next() < (t < 0.5 ? 0.34 : 0.5) {
                            if Int(wx + wy) % 17 == 0 {
                                motion.append(.window(Int(wx), Int(wy)))
                            } else {
                                canvas.point(wx, wy, 242)
                            }
                        }
                        wx += Double(gap + 1)
                    }
                    wy += Double(gap + 2)
                }
                if rng.next() < 0.5 {
                    canvas.fill(x0 + 1, top - 2, Double(max(2, Int(width) - 3)), 2, 20)
                }
                edge += -side * (width + Double(rng.int(1, 2)))
                depth = min(0.92, depth + 0.16)
                if abs(edge - center) < 30 { break }
            }
        }
        motion.append(.puddle)
        let umbrella = (x: center + 4, y: horizon + 18)
        canvas.fill(umbrella.x - 3, umbrella.y - 10, 7, 1, 20)
        canvas.fill(umbrella.x - 2, umbrella.y - 11, 5, 1, 20)
        canvas.fill(umbrella.x, umbrella.y - 9, 1, 4, 20)
        canvas.fill(umbrella.x - 1, umbrella.y - 5, 2, 3, 20)
        canvas.point(umbrella.x - 1, umbrella.y - 2, 20)
        canvas.point(umbrella.x, umbrella.y - 2, 20)
        canvas.point(umbrella.x - 1, umbrella.y - 1, 20)
        canvas.point(umbrella.x + 1, umbrella.y - 1, 20)
        canvas.fill(umbrella.x - 4, umbrella.y, 10, 1, 150)
        canvas.ellipse(center - 12, SceneCanvas.heightD - 8, 8, 2, 196)
        canvas.ellipse(center + 14, SceneCanvas.heightD - 14, 6, 2, 196)
        canvas.ellipse(center - 2, SceneCanvas.heightD - 20, 4, 1, 206)
    }

    // MARK: content motifs
    // The six below paint the shape the day's content left behind, not the room
    // it happened in: streams joining (a meeting converging), two cliffs closing
    // in (a negotiation narrowing), a large tree beside a small one (an adult and
    // a child), stepping stones at alternating sizes (a question-and-answer
    // rhythm), milestones beside a road (clauses marked one by one), a crown
    // spreading to one side (one source talking outward).

    private mutating func skyGround(_ horizon: Double, _ tone: LittleTDailyScene.Tone) {
        if tone == .night {
            stars(upTo: horizon - 24)
            moon(58, 24, 5)
        } else if tone == .dusk {
            // No moon at dusk: a 20-grey disc reads as a dirty blob against a 242 sky.
            duskBand(horizon)
        } else {
            birds(150, 32, 3)
        }
        ridgeFBM(horizon - 20, 7, 186, 138, octaves: 3, step: 22)
        ridgeFBM(horizon - 11, 5, 104, 58, octaves: 3, step: 16)
        ridgeFBM(horizon - 4, 3, 62, 34, octaves: 2, step: 10)
        canvas.gradient([(0, horizon), (SceneCanvas.widthD, horizon),
                         (SceneCanvas.widthD, SceneCanvas.heightD), (0, SceneCanvas.heightD)], 36, 20)
    }

    private mutating func paintConverge(_ horizon: Double, _ tone: LittleTDailyScene.Tone) {
        skyGround(horizon, tone)
        let cx = SceneCanvas.widthD / 2
        let bottom = SceneCanvas.heightD
        canvas.gradient([(0, horizon), (SceneCanvas.widthD, horizon),
                         (SceneCanvas.widthD, bottom), (0, bottom)], 200, 234)
        scatter(4, SceneCanvas.widthD - 4, horizon + 2, bottom - 2, 36, 178, near: 1.4, wind: -1)

        func river(_ points: [(Double, Double)], _ w0: Double, _ w1: Double,
                   _ water: Double, _ bank: Double) {
            guard points.count > 1 else { return }
            let headY = points[0].1, tailY = points[points.count - 1].1
            for index in 0..<(points.count - 1) {
                let a = points[index], b = points[index + 1]
                let fromY = Int(a.1), toY = Int(b.1)
                if toY < fromY { continue }
                for y in fromY...toY {
                    if y < 0 || y >= SceneCanvas.height { continue }
                    let t = (Double(y) - a.1) / max(1, b.1 - a.1)
                    let x = a.0 + (b.0 - a.0) * t
                    let k = (Double(y) - headY) / max(1, tailY - headY)
                    let half = max(0.6, w0 + (w1 - w0) * k)
                    let left = SceneCanvas.evenRound(x - half)
                    canvas.fill(left, Double(y), max(1, SceneCanvas.evenRound(half * 2)), 1, water)
                    canvas.point(left - 1, Double(y), bank)
                    canvas.point(SceneCanvas.evenRound(x + half), Double(y), bank)
                }
            }
        }

        var main: [(Double, Double)] = [(cx, horizon)]
        var y = horizon
        var offset = 0.0
        while y < bottom + 2 {
            y += 5
            offset += rng.value(-3.2, 3.2)
            offset = max(-9, min(9, offset))
            main.append((cx + offset, y))
        }
        river(main, 1.5, 18, 76, 214)
        motion.append(.current)

        for index in 0..<(main.count - 1) {
            let a = main[index], b = main[index + 1]
            let fromY = Int(a.1), toY = Int(b.1)
            if toY < fromY { continue }
            for y in fromY...toY {
                if y < 0 || y >= SceneCanvas.height { continue }
                let t = (Double(y) - a.1) / max(1, b.1 - a.1)
                let x = a.0 + (b.0 - a.0) * t
                let k = (Double(y) - horizon) / max(1, bottom - horizon)
                if k > 0.22 && rng.next() < 0.42 {
                    let length = max(1, SceneCanvas.evenRound(1 + k * 6 * rng.value(0.4, 1.0)))
                    let shift = rng.value(-1.0, 1.0) * (1 + k * 5)
                    let tone = rng.next() < 0.6 ? 108.0 : 140.0
                    canvas.fill(SceneCanvas.evenRound(x + shift - length / 2), Double(y), length, 1, tone)
                }
            }
        }

        let tributaries: [(Double, Double)] = [(16, horizon - 4), (SceneCanvas.widthD - 16, horizon - 3),
                                               (56, horizon - 5), (SceneCanvas.widthD - 56, horizon - 4)]
        for (sx, sy) in tributaries {
            let side: Double = sx < cx ? -1 : 1
            var points: [(Double, Double)] = [(sx, sy)]
            var x = sx
            var cy = sy
            while cy < bottom - 4 {
                cy += Double(rng.int(4, 6))
                let k = (cy - horizon) / max(1, bottom - horizon)
                let target = cx + side * (16 - k * 14)
                x = x + (target - x) * (0.14 + k * 0.30) + rng.value(-1.8, 1.8)
                points.append((x, cy))
            }
            river(points, 1.0, 3.2, 140, 198)
        }
    }

    private mutating func paintNarrow(_ horizon: Double, _ tone: LittleTDailyScene.Tone) {
        skyGround(horizon, tone)
        let bottom = SceneCanvas.heightD
        canvas.gradient([(0, horizon), (SceneCanvas.widthD, horizon),
                         (SceneCanvas.widthD, bottom), (0, bottom)], 190, 226)
        let leftLayers = terrainLayers(3, 16)
        let rightLayers = terrainLayers(3, 16)
        var left: [(Double, Double)] = [(-8, horizon - 14)]
        var right: [(Double, Double)] = [(SceneCanvas.widthD + 8, horizon - 14)]
        let startY = Int(horizon - 14)
        let endY = Int(bottom + 4)
        if endY >= startY {
            var y = startY
            while y <= endY {
                let t = (Double(y) - (horizon - 14)) / max(1, bottom - (horizon - 14))
                let lx = SceneCanvas.evenRound(-6 + t * 92 + Self.sample(leftLayers, Double(y)) * 6)
                let rx = SceneCanvas.evenRound(SceneCanvas.widthD + 6 - t * 92 + Self.sample(rightLayers, Double(y)) * 6)
                left.append((lx, Double(y)))
                right.append((rx, Double(y)))
                y += 2
            }
        }
        canvas.gradient(left + [(-8, bottom + 4)], 46, 20)
        canvas.gradient(right + [(SceneCanvas.widthD + 8, bottom + 4)], 62, 30)
        canvas.gradient([(SceneCanvas.widthD / 2 - 5, bottom - 20), (SceneCanvas.widthD / 2 + 5, bottom - 20),
                         (SceneCanvas.widthD / 2 + 13, bottom + 4), (SceneCanvas.widthD / 2 - 13, bottom + 4)], 206, 238)
        motion.append(.walk(110, 103, 140))
    }

    private mutating func paintPair(_ horizon: Double, _ tone: LittleTDailyScene.Tone) {
        let lightAngle = -Double.pi * 0.72
        if tone == .night {
            stars(upTo: horizon - 26)
            moon(170, 22, 4)
        } else {
            birds(156, 28, 2)
        }
        ridgeFBM(horizon - 14, 6, 196, 150, octaves: 3, step: 20)
        let groundY = horizon + 10
        let bottom = SceneCanvas.heightD
        canvas.gradient([(0, groundY), (SceneCanvas.widthD, groundY - 2),
                         (SceneCanvas.widthD, bottom), (0, bottom)], 214, 238)
        canvas.line(0, groundY, SceneCanvas.widthD, groundY - 2, 20)
        scatter(8, SceneCanvas.widthD - 6, groundY + 2, bottom - 3, 60, 190, near: 1.3, wind: -1)
        let bigX = 74.0
        canvas.fill(bigX - 2, groundY - 19, 4, 19, 20)
        grow(bigX, groundY - 18, -Double.pi / 2 - 0.26, 17, 6, lightAngle)
        grow(bigX, groundY - 18, -Double.pi / 2 + 0.30, 16, 6, lightAngle)
        let smallX = 122.0
        canvas.fill(smallX, groundY - 9, 2, 9, 20)
        grow(smallX + 1, groundY - 9, -Double.pi / 2 - 0.30, 9, 5, lightAngle)
        grow(smallX + 1, groundY - 9, -Double.pi / 2 + 0.34, 8, 5, lightAngle)
        motion.append(.leaves(87, Int(groundY), 36, 0))
        motion.append(.leaves(129, Int(groundY), 18, 12))
        var x = bigX + 6
        while x < smallX - 3 {
            canvas.point(x, groundY + 3, 172)
            x += 3
        }
    }

    private mutating func paintRhythm(_ horizon: Double, _ tone: LittleTDailyScene.Tone) {
        skyGround(horizon, tone)
        let bottom = SceneCanvas.heightD
        canvas.gradient([(0, horizon + 2), (SceneCanvas.widthD, horizon + 2),
                         (SceneCanvas.widthD, bottom), (0, bottom)], 178, 214)
        var y = Int(horizon) + 4
        while y < Int(bottom) {
            var x = Double(rng.int(0, 6))
            let step = Double(rng.int(10, 18))
            while x < SceneCanvas.widthD {
                canvas.fill(x, Double(y), Double(rng.int(4, 10)), 1, 196)
                x += step
            }
            y += 3
        }
        var stoneX = 18.0
        var index = 0
        while stoneX < SceneCanvas.widthD - 12 {
            let big = index % 2 == 0
            let halfW = Double(big ? rng.int(7, 10) : rng.int(4, 6))
            let halfH = max(2, SceneCanvas.evenRound(halfW * 0.42))
            let stoneY = horizon + 18 + Double(index % 3) * 4 + Double(rng.int(-2, 2))
            let thickness: Double = big ? 3 : 2
            canvas.ellipse(stoneX, stoneY + thickness + 2, halfW, max(1, halfH - 1), 160)
            canvas.fill(stoneX - halfW, stoneY, halfW * 2, thickness, 20)
            canvas.ellipse(stoneX, stoneY, halfW, halfH, 96)
            canvas.ellipse(stoneX - 1, stoneY - 1, max(1, halfW - 2), max(1, halfH - 1), 150)
            stoneX += halfW * 2 + Double(rng.int(7, 13))
            index += 1
        }
        walker(44, horizon + 16, 20, shadow: 140)
        motion.append(.water(Int(horizon) + 5, 10, 210))
    }

    private mutating func paintMilestone(_ horizon: Double, _ tone: LittleTDailyScene.Tone) {
        skyGround(horizon, tone)
        let cx = SceneCanvas.widthD / 2
        let bottom = SceneCanvas.heightD
        canvas.gradient([(0, horizon), (SceneCanvas.widthD, horizon),
                         (SceneCanvas.widthD, bottom), (0, bottom)], 200, 234)
        canvas.gradient([(cx - 2, horizon), (cx + 2, horizon),
                         (cx + 28, bottom), (cx - 28, bottom)], 156, 122)
        canvas.line(cx - 2, horizon, cx - 28, bottom, 232)
        canvas.line(cx + 2, horizon, cx + 28, bottom, 232)
        scatter(4, SceneCanvas.widthD - 4, horizon + 2, bottom - 2, 36, 178, near: 1.4, wind: -1)
        motion.append(.walk(111, 103, 108))
        let slots: [Double] = [0.06, 0.17, 0.30, 0.44, 0.59, 0.75, 0.93]
        for (k, t) in slots.enumerated() {
            let y = SceneCanvas.evenRound(horizon + t * (bottom - horizon))
            let height = max(3, SceneCanvas.evenRound(3 + t * 12))
            let width = max(2, SceneCanvas.evenRound(2 + t * 4))
            let side: Double = k % 2 == 0 ? -1 : 1
            let px = SceneCanvas.evenRound(cx + side * (5 + t * 29))
            canvas.fill(px, y - height, width, height, 20)
            canvas.fill(px, y - height, 1, height, 108)
            canvas.fill(px, y - height, width, 1, 76)
            canvas.fill(px - 2, y, width + 5, 1, 150)
        }
    }

    private mutating func paintSpread(_ horizon: Double, _ tone: LittleTDailyScene.Tone) {
        if tone == .night { moon(46, 22, 4) }
        let bottom = SceneCanvas.heightD
        ridgeFBM(horizon - 16, 6, 196, 150, octaves: 3, step: 22)
        let groundY = horizon + 12
        canvas.gradient([(0, groundY), (SceneCanvas.widthD, groundY),
                         (SceneCanvas.widthD, bottom), (0, bottom)], 214, 238)
        canvas.line(0, groundY, SceneCanvas.widthD, groundY, 20)
        motion.append(.leaves(139, Int(groundY), 42, 0))
        let tx = SceneCanvas.widthD / 2
        canvas.fill(tx - 2, groundY - 20, 4, 20, 20)
        // A spread day is not another tree: seven straight ribs open from the trunk
        // top and the surface between them is laid out, so it reads as a sheet fanned
        // open instead of a second crown beside the one in `pair`.
        let ribs: [(Double, Double)] = [(-2.44, 33), (-2.07, 39), (-1.70, 44), (-1.33, 46),
                                        (-0.96, 45), (-0.59, 41), (-0.22, 34)]
        let ox = tx, oy = groundY - 19
        for index in 0..<(ribs.count - 1) {
            let a0 = ribs[index].0, l0 = ribs[index].1
            let a1 = ribs[index + 1].0, l1 = ribs[index + 1].1
            let p0x = SceneCanvas.evenRound(ox + cos(a0) * l0 * 0.92)
            let p0y = SceneCanvas.evenRound(oy + sin(a0) * l0 * 0.92)
            let p1x = SceneCanvas.evenRound(ox + cos(a1) * l1 * 0.92)
            let p1y = SceneCanvas.evenRound(oy + sin(a1) * l1 * 0.92)
            canvas.polygon([(ox, oy), (p0x, p0y), (p1x, p1y)], 224)
        }
        for (angle, length) in ribs {
            let ex = SceneCanvas.evenRound(ox + cos(angle) * length)
            let ey = SceneCanvas.evenRound(oy + sin(angle) * length)
            canvas.line(ox, oy, ex, ey, 20)
            for k in 0..<3 {
                let t = 0.45 + Double(k) * 0.18
                let mx = SceneCanvas.evenRound(ox + (ex - ox) * t)
                let my = SceneCanvas.evenRound(oy + (ey - oy) * t)
                canvas.line(mx - 3, my + 2, mx + 3, my - 2, 108)
            }
            for _ in 0..<4 {
                canvas.point(Double(Int(ex + rng.value(-4, 4))), Double(Int(ey + rng.value(-3, 3))), 140)
            }
        }
        for _ in 0..<26 {
            canvas.point(Double(rng.int(120, SceneCanvas.width - 6)),
                         Double(rng.int(Int(groundY) - 26, Int(groundY) + 6)), 140)
        }
        scatter(8, SceneCanvas.widthD - 6, groundY + 2, bottom - 3, 56, 190, near: 1.3, wind: 1)
    }
}

import Foundation

extension ScenePainter {
    /// Keep the silhouettes large enough to read on a home card. Heights are
    /// constrained by the tallest moving object and its reflection.
    mutating func paintLandscape(_ scene: LittleTDailyScene, horizon: Double) {
        let h = min(77, max(63, horizon))
        if scene.mode == .library {
            readingRoom(scene.tone)
            return
        }
        if scene.tone == .night {
            stars(upTo: 34, count: 21)
            moon(scene.mode == .observatory ? 45 : 181, 17, 6)
            motion.append(.twinkle(116, 18))
        } else if scene.tone == .dusk {
            canvas.ellipse(scene.mode == .kite ? 49 : 181, h - 24, 9, 9, 200)
        }

        switch scene.mode {
        case .lighthouse, .sailboat, .bridge:
            coast(scene.mode, h)
        case .train, .cableway:
            crossing(scene.mode, h)
        case .cabin, .camp, .observatory:
            clearing(scene.mode, h)
        case .mill, .balloon, .kite, .greenhouse:
            meadow(scene.mode, h)
        default: break
        }
    }

    private mutating func pine(_ x: Double, _ y: Double, _ height: Double, _ ink: Double) {
        canvas.fill(x - 1, y - height * 0.7, 2, height * 0.7, ink)
        for i in 0...2 {
            let top = y - height + Double(i) * height * 0.2
            let w = height * (0.13 + Double(i) * 0.04)
            let base = top + height * 0.48
            canvas.polygon([(x, top), (x - w, base), (x + w, base)], ink)
        }
    }

    private mutating func coast(_ mode: LittleTDailyScene.Mode, _ h: Double) {
        ridgeFBM(h - 7, 5, 208, 172, octaves: 3, step: 32)
        canvas.gradient([(0, h), (224, h), (224, 112), (0, 112)], 224, 150)
        for _ in 0..<68 {
            canvas.fill(Double(rng.int(0, 222)), Double(rng.int(Int(h), 111)), Double(rng.int(1, 11)), 1, 224)
        }
        motion.append(.water(Int(h) + 2, 12, 210))
        switch mode {
        case .lighthouse:
            let y = h - 6
            canvas.gradient([(0, y - 2), (28, y + 5), (58, y - 3), (81, y + 4), (96, y + 16),
                             (116, y + 23), (95, y + 25), (0, y + 23)], 76, 20)
            for _ in 0..<14 {
                let x = Double(rng.int(6, 94))
                canvas.ellipse(x, y + 23 + rng.value(-2, 4), rng.value(2, 9), rng.value(1, 4), 46)
            }
            canvas.polygon([(53, y - 30), (65, y - 30), (69, y), (49, y)], 20)
            canvas.polygon([(55, y - 30), (62, y - 30), (63, y), (51, y)], 224)
            canvas.fill(52, y - 21, 14, 6, 46)
            canvas.fill(56, y - 5, 4, 5, 20)
            canvas.fill(49, y - 32, 20, 2, 20)
            canvas.fill(54, y - 39, 11, 7, 20)
            canvas.polygon([(51, y - 39), (59, y - 45), (67, y - 39)], 20)
            canvas.line(59, y - 45, 59, y - 49, 20)
            canvas.fill(34, y - 7, 15, 10, 46)
            canvas.polygon([(31, y - 7), (39, y - 14), (51, y - 7)], 20)
            canvas.fill(37, y - 5, 3, 3, 224)
            motion.append(.beacon(Int(y) - 35))
        case .sailboat:
            canvas.gradient([(0, h - 18), (41, h - 5), (73, h + 4), (0, h + 4)], 140, 76)
            for x in stride(from: 2, to: 44, by: 4) {
                pine(Double(x), h + 1, rng.value(7, 16), 76)
            }
            motion.append(.sail(Int(h) + 12))
        default:
            // A two-span suspension bridge. Cable and deck meet at midspan.
            let deck = h - 9
            for x in [53.0, 171.0] {
                canvas.fill(x - 2, deck - 32, 5, 47, 46)
                canvas.fill(x - 5, deck + 13, 11, 4, 20)
                canvas.fill(x - 1, deck - 30, 1, 28, 172)
            }
            for i in 0..<224 {
                let d = Double(i - 112) / 59
                let y = deck - 3 - 26 * pow(1 - abs(abs(d) - 1), 2)
                canvas.point(Double(i), y, 20)
                if i % 6 == 0 { canvas.line(Double(i), y, Double(i), deck, 108) }
            }
            canvas.fill(0, deck, 224, 4, 20)
            canvas.fill(0, deck + 1, 224, 1, 108)
            canvas.polygon([(0, deck - 5), (44, h + 8), (0, h + 9)], 46)
            canvas.polygon([(224, deck - 8), (180, h + 7), (224, h + 7)], 46)
            birds(85, 21)
        }
    }

    private mutating func crossing(_ mode: LittleTDailyScene.Mode, _ h: Double) {
        ridgeFBM(h - 23, 13, 210, 150, octaves: 3, step: 38)
        ridgeFBM(h - 5, 12, 160, 90, octaves: 3, step: 24)
        if mode == .train {
            let deck = h - 10
            canvas.fill(0, deck, 224, 4, 20)
            canvas.fill(0, deck + 4, 224, 2, 76)
            for x in stride(from: 13.0, to: 224, by: 38) {
                canvas.polygon([(x - 11, deck + 5), (x + 11, deck + 5), (x + 3, deck + 13),
                                (x + 5, 112), (x - 5, 112), (x - 3, deck + 13)], 46)
                canvas.fill(x - 2, deck + 13, 2, 49, 108)
            }
            motion.append(.train(Int(deck)))
        } else {
            canvas.line(0, 52, 224, 10, 20)
            canvas.line(0, 49, 224, 7, 76)
            canvas.line(0, 25, 224, 55, 108)
            canvas.fill(187, 16, 4, 64, 46)
            canvas.fill(179, 13, 20, 3, 20)
            canvas.line(188, 15, 177, 76, 46)
            canvas.line(188, 15, 199, 76, 46)
            motion.append(.gondola)
        }
        for x in stride(from: 0, to: 224, by: 5) {
            let height = 8 + pow(abs(Double(x) - 112) / 112, 2) * 38
            pine(Double(x), 114, height + rng.value(0, 12), 20)
        }
    }

    private mutating func clearing(_ mode: LittleTDailyScene.Mode, _ h: Double) {
        ridgeFBM(h - 16, 7, 200, 140, octaves: 3, step: 28)
        ridgeFBM(h - 4, 4, 140, 108, octaves: 3, step: 19)
        let ground = h + 13
        for x in stride(from: 0, to: 224, by: 5) {
            let edge = pow(abs(Double(x) - 112) / 112, 3)
            pine(Double(x), ground, rng.value(9, 17) + edge * 32, 76)
        }
        canvas.gradient([(0, ground - 5), (94, ground - 2), (224, ground - 6), (224, 112), (0, 112)], 76, 20)
        scatter(1, 220, ground, 112, 68, 108)
        if mode == .cabin {
            canvas.fill(77, ground - 26, 61, 26, 46)
            for y in stride(from: ground - 24, to: ground, by: 4) {
                canvas.fill(79, y, 56, 1, 76)
            }
            canvas.polygon([(68, ground - 24), (92, ground - 45), (128, ground - 45), (147, ground - 24)], 20)
            canvas.polygon([(77, ground - 24), (93, ground - 39), (109, ground - 24)], 76)
            canvas.fill(119, ground - 51, 6, 11, 20)
            canvas.fill(87, ground - 18, 10, 18, 20)
            for x in [107.0, 122.0] {
                canvas.fill(x, ground - 18, 9, 10, 224)
                canvas.fill(x + 4, ground - 18, 1, 10, 46)
                canvas.fill(x, ground - 14, 9, 1, 46)
            }
            canvas.gradient([(87, ground), (97, ground), (167, 112), (118, 112)], 140, 76)
            motion.append(.steam(122, Int(ground) - 52))
        } else if mode == .camp {
            canvas.polygon([(47, ground), (68, ground - 32), (94, ground - 32), (112, ground)], 20)
            canvas.polygon([(47, ground), (68, ground - 32), (89, ground)], 200)
            canvas.polygon([(60, ground), (68, ground - 25), (81, ground)], 46)
            canvas.line(68, ground - 32, 37, ground, 140)
            canvas.line(95, ground - 32, 120, ground, 140)
            canvas.ellipse(126, ground + 3, 19, 3, 108)
            canvas.line(119, ground + 1, 132, ground + 4, 20)
            canvas.line(120, ground + 4, 133, ground + 1, 20)
            sitter(143, ground, 20)
            motion.append(.fire(Int(ground) + 2))
        } else {
            let y = ground - 22
            canvas.ellipse(130, y, 26, 25, 46)
            canvas.ellipse(126, y, 19, 24, 140)
            canvas.fill(104, y, 52, 23, 46)
            canvas.fill(100, y, 60, 3, 20)
            for x in stride(from: 111.0, to: 154, by: 9) { canvas.fill(x, y + 8, 3, 6, 224) }
            canvas.polygon([(127, y - 14), (160, y - 39), (165, y - 32), (132, y - 8)], 20)
            canvas.line(158, y - 41, 167, y - 30, 20)
            canvas.fill(79, ground - 12, 25, 12, 20)
            motion.append(.twinkle(176, Int(y) - 42))
            motion.append(.twinkle(69, 27))
        }
        pine(19, ground + 13, 65, 20)
        pine(42, ground + 5, 42, 20)
        pine(195, ground + 8, 56, 20)
        pine(217, ground + 16, 70, 20)
    }

    private mutating func meadow(_ mode: LittleTDailyScene.Mode, _ h: Double) {
        ridgeFBM(h - 8, 7, 200, 150, octaves: 3, step: 39)
        ridgeFBM(h + 2, 6, 150, 76, octaves: 2, step: 46)
        let y = h + 16
        canvas.gradient([(0, y - 5), (85, y - 1), (224, y - 10), (224, 112), (0, 112)], 172, 76)
        scatter(1, 221, y, 112, 140, 46, near: 0.6, wind: 1)
        switch mode {
        case .mill:
            canvas.polygon([(63, y), (71, y - 37), (85, y - 37), (94, y)], 46)
            canvas.polygon([(66, y), (72, y - 36), (79, y - 36), (81, y)], 224)
            canvas.polygon([(66, y - 36), (78, y - 49), (90, y - 36)], 20)
            canvas.fill(75, y - 9, 6, 9, 20)
            canvas.fill(75, y - 19, 3, 4, 20)
            motion.append(.vanes(Int(y) - 38))
        case .greenhouse:
            canvas.fill(61, y - 28, 97, 28, 224)
            canvas.polygon([(61, y - 28), (84, y - 47), (136, y - 47), (158, y - 28)], 200)
            for x in stride(from: 62.0, through: 158, by: 12) {
                canvas.line(x, y - 28, x, y, 46)
                canvas.line(x, y - 28, 84 + (x - 62) * 0.54, y - 47, 76)
                if x < 158 {
                    let top = y - rng.value(7, 18)
                    canvas.line(x + 6, y, x + 6, top, 46)
                    canvas.ellipse(x + 4, top + 2, 3, 2, 76)
                    canvas.ellipse(x + 8, top + 5, 3, 2, 108)
                }
            }
            canvas.fill(83, y - 48, 55, 2, 20)
            canvas.fill(59, y - 29, 101, 2, 46)
            canvas.fill(60, y - 2, 100, 3, 20)
            motion.append(.moth(173, Int(y) - 24))
        case .kite:
            canvas.fill(71, y - 11, 3, 3, 20)
            canvas.fill(71, y - 8, 3, 5, 20)
            canvas.line(71, y - 3, 69, y, 20)
            canvas.line(73, y - 3, 75, y, 20)
            canvas.line(72, y - 5, 76, y - 7, 20)
            sitter(59, y, 20)
            motion.append(.kite(Int(y)))
        default:
            motion.append(.balloon)
            for x in stride(from: 136.0, through: 181, by: 15) {
                canvas.fill(x, y - 15, 13, 10, 76)
                canvas.polygon([(x - 2, y - 15), (x + 6, y - 21), (x + 15, y - 15)], 46)
                canvas.fill(x + 4, y - 13, 3, 4, 224)
            }
        }
        for x in stride(from: 0.0, to: 224, by: 3) {
            let height = rng.value(1, 10) + 9 * pow(abs(x - 112) / 112, 4)
            canvas.line(x, 112, x + 3, 112 - height, 20)
            if rng.next() < 0.38 { canvas.ellipse(x + 3, 112 - height, 1.5, 2, 46) }
        }
    }

    private mutating func readingRoom(_ tone: LittleTDailyScene.Tone) {
        canvas.fill(0, 95, 224, 17, 200)
        for x in [0.0, 168.0] {
            canvas.fill(x, 7, 56, 89, 46)
            for shelf in stride(from: 28.0, through: 94, by: 22) {
                var u = x + 3
                while u < x + 50 {
                    let w = Double(rng.int(2, 5)), h = Double(rng.int(10, 18))
                    canvas.fill(u, shelf - h, w, h, rng.value(76, 224))
                    canvas.fill(u, shelf - 4, w, 1, 46)
                    u += w + 1
                }
                canvas.fill(x, shelf, 56, 2, 20)
            }
        }
        canvas.fill(76, 13, 72, 50, 46)
        canvas.fill(79, 16, 66, 44, 242)
        if tone == .night {
            moon(129, 29, 5)
        } else {
            canvas.ellipse(98, 28, 5, 5, 200)
        }
        for x in stride(from: 80, to: 143, by: 5) { pine(Double(x), 60, rng.value(7, 17), 140) }
        canvas.fill(111, 15, 2, 46, 46)
        canvas.fill(76, 36, 72, 2, 46)
        canvas.fill(72, 63, 80, 2, 20)
        canvas.fill(65, 80, 92, 3, 20)
        for x in [69.0, 151.0] { canvas.fill(x, 83, 3, 17, 20) }
        canvas.ellipse(109, 70, 4, 4, 20)
        canvas.fill(104, 74, 10, 14, 46)
        canvas.fill(101, 78, 16, 12, 20)
        canvas.fill(82, 76, 6, 4, 20)
        canvas.fill(130, 77, 15, 3, 46)
        canvas.fill(132, 74, 14, 2, 76)
        motion.append(.steam(85, 75))
        motion.append(.twinkle(121, 24))
    }
}

import Foundation

/// Anchors are in the painter's 224 × 112 grid, not screen points.
enum SceneMotion {
    case bird(Int, Int, Int), walk(Int, Int, UInt8), leaves(Int, Int, Int, Int)
    case cloud, twig(Int, Int, Int, Int)
    case steam(Int, Int), twinkle(Int, Int), window(Int, Int), rain, puddle
    case water(Int, Int, Int), current, meteor, visitor
    case beacon(Int), sail(Int), train(Int), gondola, vanes(Int)
    case balloon, fire(Int), kite(Int), moth(Int, Int)
}

struct SceneInk {
    var pixels: [UInt8]

    // Pale ink settles first. Dense silhouettes, foreground and moving
    // subjects come last. A fixed grain means no frame-to-frame white noise.
    mutating func develop(step: Int) {
        for i in pixels.indices {
            let y = i / SceneRenderer.width
            let x = i % SceneRenderer.width
            let grain = SceneRenderer.bayer[(y % 4) * 4 + x % 4]
            let dark = pixels[i] < 108 ? 2 : 0
            let start = y / 42 + dark + grain / 8
            let level = min(3, max(0, step + 1 - start))
            let paper = grain == 0 ? 224 : 242
            pixels[i] = UInt8((paper * (3 - level) + Int(pixels[i]) * level) / 3)
        }
    }

    private mutating func dot(_ x: Int, _ y: Int, _ value: UInt8 = 20) {
        guard (0..<SceneRenderer.width).contains(x), (0..<SceneRenderer.height).contains(y) else { return }
        pixels[y * SceneRenderer.width + x] = value
    }

    private mutating func bar(_ x: Int, _ y: Int, _ w: Int, _ h: Int = 1, _ value: UInt8 = 20) {
        for row in y..<(y + h) {
            for column in x..<(x + w) { dot(column, row, value) }
        }
    }

    private mutating func thread(_ x: Int, _ y: Int, _ endX: Int, _ endY: Int, _ shade: UInt8) {
        let n = max(abs(endX - x), abs(endY - y), 1)
        for i in 0...n { dot(x + (endX - x) * i / n, y + (endY - y) * i / n, shade) }
    }

    private func wave(_ tick: Int, _ period: Int, _ size: Int) -> Int {
        Int((sin(Double(tick % period) * 2 * .pi / Double(period)) * Double(size)).rounded())
    }

    mutating func draw(_ motion: [SceneMotion], tick t: Int) {
        for subject in motion {
            switch subject {
            case let .bird(x, y, i):
                let u = (x + t / 3 + 8) % 240 - 8
                bird(u, y + wave(t + i * 6, 48, 2), t + i)
            case .cloud:
                let x = (135 + t / 4) % 272 - 38
                for (row, range) in [(18, 0..<34), (17, 5..<27), (16, 10..<19)] {
                    for i in range {
                        let u = x + i
                        if (0..<224).contains(u), pixels[row * 224 + u] == 242 { dot(u, row, 224) }
                    }
                }
            case let .twig(x, y, u, v):
                let sway = wave(t + 224 - x / 3, 52, 1)
                thread(x, y, u + sway, v, 20)
            case let .walk(x, y, shadow):
                // Three slow steps, then rest. Never snap a walker back to the start.
                let phase = min(t, 24)
                let dx = phase / 4
                let foot = phase % 8
                let u = x + dx / 2, v = y - dx / 2
                bar(u - 5, v, 9, 1, shadow)
                bar(u, v - 10, 2, 2)
                bar(u, v - 8, 3, 5)
                let stride = abs(foot - 4) / 2
                dot(u - stride / 2, v - 7)
                dot(u + 2 + stride / 2, v - 6)
                thread(u + 1, v - 3, u + 1 - stride, v - 1, 20)
                thread(u + 1, v - 3, u + 1 + stride, v - 1, 20)
            case let .leaves(x, y, height, delay):
                let phase = (t + delay) % 56
                guard phase < 42 else { continue }
                let u = x + phase / 3 + wave(phase, 19, 3), v = y - height + height * phase / 42
                dot(u, v, 46)
                dot(u + 1, v + wave(phase, 10, 1), 108)
            case let .steam(x, y):
                for i in 0..<9 {
                    let u = x + wave(t + i * 2, 19, 1) + i / 4
                    if (i + 2 * t) % 7 > 1 { dot(u, y - i, i < 5 ? 140 : 200) }
                }
            case let .twinkle(x, y):
                dot(x, y, 76)
                if (t + x) % 32 < 6 {
                    bar(x - 1, y, 3, 1, 140)
                    bar(x, y - 1, 1, 3, 108)
                }
            case let .window(x, y):
                let phase = (t + x * 5 + y * 3) % 80
                dot(x, y, phase < 26 ? 46 : (phase < 30 ? 140 : 242))
            case .rain:
                for i in 0..<56 {
                    let x = (i * 83 + 7) % 224
                    let y = (i * 37 + t * (i % 2 + 3)) % 116 - 4
                    for row in y..<(y + 3 + i % 3) where (0..<112).contains(row) {
                        if pixels[row * 224 + x] > 172 { dot(x, row, 140) }
                    }
                }
            case .puddle:
                let r = (t / 2) % 9
                if r < 7 {
                    dot(100 - r, 104, 108)
                    dot(100 + r, 104, 108)
                    bar(99, 105, 3, 1, 242)
                }
            case let .water(y, left, right):
                for n in 0..<18 {
                    let x = left + (n * 53) % (right - left) + wave(t + n * 3, 48, 4)
                    let row = y + (n * 13) % (110 - y)
                    let length = 3 + wave(t + n * 8, 36, 3)
                    for u in x..<(x + length) where (0..<224).contains(u) {
                        if pixels[row * 224 + u] >= 140 { dot(u, row, 242) }
                    }
                }
            case .current:
                for n in 0..<8 {
                    let y = 81 + (n * 7 + t / 2) % 31
                    for x in 103...121 where pixels[y * 224 + x] == 76 && abs(x - 112 - wave(t + n, 36, 5)) < 3 {
                        dot(x, y, 172)
                    }
                }
            case .meteor:
                let u = t % 192 - 16
                if (0..<12).contains(u) {
                    thread(151 - 4 * u, 8 + u, 161 - 4 * u, 5 + u, 140)
                    dot(151 - 4 * u, 8 + u)
                }
            case .visitor:
                let p = t % 216
                if p < 124 { bird(p * 2 - 12, 17 + wave(p, 80, 4), p) }
            default:
                drawLandscape(subject, tick: t)
            }
        }
    }

    private mutating func bird(_ x: Int, _ y: Int, _ t: Int) {
        let flap = [-1, -1, -1, 0, 1, 0, -1, -1][t % 8]
        dot(x, y + flap, 46)
        dot(x + 1, y)
        dot(x + 2, y + flap, 46)
    }

    private mutating func drawLandscape(_ subject: SceneMotion, tick t: Int) {
        switch subject {
        case let .beacon(y):
            // A rotating lens catches the light twice per turn.
            let length = 6 + wave(t + 9, 60, 33)
            if abs(length) > 5 {
                let side = length > 0 ? 1 : -1
                for i in 5..<abs(length) {
                    let x = 59 + side * i
                    for v in (-i / 10)...(i / 10) where (v + i) % 2 == 0 {
                        dot(x, y + v, i < 18 ? 172 : 224)
                    }
                }
            }
            bar(57, y - 1, 5, 3, abs(length) > 25 ? 242 : 172)
        case let .sail(y):
            let x = 139 + wave(t, 184, 13), v = y + wave(t, 38, 1)
            bar(x, v - 32, 1, 33)
            for i in 0..<27 {
                let width = 1 + i * 18 / 27
                bar(x - width - 1, v - 29 + i, width, 1, 46)
                if i > 6 { bar(x + 2, v - 29 + i, 1 + (i - 6) / 2, 1, 108) }
            }
            bar(x - 21, v, 39, 2)
            bar(x - 18, v + 2, 33, 2)
            bar(x - 15, v + 4, 26)
            for i in 0..<5 { bar(x - 12 + wave(t + i * 6, 24, 3), v + 7 + i * 2, 20 - i * 4, 1, 140) }
        case let .train(y):
            let front = (t + 159) % 340 - 4
            for i in 0..<4 {
                let x = front - 23 * (i + 1)
                bar(x, y - 9, 22, 8, 46)
                bar(x + 1, y - 10, 19, 1, 108)
                for k in 0..<5 { bar(x + 2 + 4 * k, y - 7, 2, 3, 242) }
                bar(x + 2, y - 1, 3)
                bar(x + 17, y - 1, 3)
                bar(x, y - 3, 23, 1, 108)
            }
            bar(front - 1, y - 6, 2, 5)
            dot(front, y - 5, 242)
        case .gondola:
            let x = (t / 2 + 95) % 264 - 20
            let y = 52 - Int((Double(x) * 42 / 224).rounded())
            bar(x - 2, y - 1, 5, 2)
            bar(x, y, 1, 6)
            bar(x - 7, y + 6, 15, 12)
            bar(x - 9, y + 7, 19, 9)
            for i in -1...1 { bar(x + 5 * i - 1, y + 8, 3, 5, 224) }
            bar(x - 6, y + 15, 13, 1, 108)
        case let .vanes(y):
            for k in 0..<4 {
                let angle = Double((t + 15) % 144 + k * 36) * .pi / 72
                let c = cos(angle), s = sin(angle)
                for i in 0...26 {
                    for j in 0...(i > 7 ? 3 : 0) {
                        dot(78 + Int((Double(i) * c - Double(j) * s).rounded()),
                            y + Int((Double(i) * s + Double(j) * c).rounded()), j == 2 ? 108 : 20)
                    }
                }
            }
            bar(77, y - 1, 3, 3)
        case .balloon:
            let x = 76 + wave(t, 176, 8), y = 31 + wave(t, 80, 3)
            let widths = [4, 7, 9, 10, 11, 12, 12, 13, 13, 13, 13, 13, 13, 13, 12, 12, 11, 11, 10, 9, 8, 7, 6, 5, 4, 3]
            for (row, w) in widths.enumerated() {
                bar(x - w, y + row - 12, w * 2 + 1, 1, 46)
                bar(x - w * 2 / 3, y + row - 12, w, 1, 172)
                bar(x - w / 4, y + row - 12, max(1, w / 3), 1, 76)
            }
            thread(x - 3, y + 13, x - 2, y + 17, 46)
            thread(x + 3, y + 13, x + 2, y + 17, 46)
            bar(x - 2, y + 17, 5, 4)
        case let .fire(y):
            for i in -4...4 {
                let h = 12 - abs(i) * 2 + wave(t + i, 7, 2)
                let x = 126 + i
                bar(x, y - h, 1, max(1, h), 172)
                if h > 3 { bar(x, y - h + 3, 1, h - 3, 242) }
            }
            for n in 0..<3 {
                let v = (t + n * 7) % 21
                dot(126 + wave(v + n, 21, 3), y - 8 - v, v < 12 ? 242 : 172)
            }
        case let .kite(y):
            let x = 151 + wave(t, 84, 7), v = 26 + wave(t + 12, 60, 3)
            thread(76, y - 7, 109, 58, 140)
            thread(109, 58, x, v + 7, 140)
            for i in -6...8 {
                let w = i < 0 ? 6 + i : 6 - i * 6 / 8
                bar(x - w, v + i, w + 1)
                bar(x, v + i, w + 1, 1, 108)
            }
            for i in 0..<12 { dot(x + wave(t + i, 22, 2), v + 9 + i, 76) }
        case let .moth(x, y):
            let u = x + wave(t, 55, 13), v = y + wave(t, 27, 4)
            dot(u, v)
            dot(u + 1, v - t % 2)
            dot(u - 1, v - t % 2)
        default: break
        }
    }
}


// MARK: - 场景模型（与 iPhone 端 LittleTDailyScene 相同）

struct LittleTDailyScene: Codable, Equatable {
    /// The first five are lone-figure landscapes. The rest picture the shape a
    /// day's content left behind: streams joining, cliffs closing in, a big tree
    /// beside a small one, stepping stones, milestones, a crown spreading out.
    enum Mode: String, Codable, CaseIterable {
        case path, tree, summit, lamp, street
        case converge, narrow, pair, rhythm, milestone, spread
        case lighthouse, sailboat, bridge, train, cableway, mill, balloon
        case cabin, camp, observatory, library, greenhouse, kite
    }
    enum Tone: String, Codable, CaseIterable { case day, dusk, night }
    enum Weather: String, Codable, CaseIterable { case clear, rain }

    var mode: Mode = .path
    var tone: Tone = .day
    var weather: Weather = .clear
    var horizon: Double = 0.66

    static let fallback = LittleTDailyScene()

    init(mode: Mode = .path, tone: Tone = .day, weather: Weather = .clear, horizon: Double = 0.66) {
        self.mode = mode
        self.tone = tone
        self.weather = weather
        self.horizon = horizon
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mode = Mode(rawValue: (try? container.decode(String.self, forKey: .mode)) ?? "") ?? .path
        tone = Tone(rawValue: (try? container.decode(String.self, forKey: .tone)) ?? "") ?? .day
        weather = Weather(rawValue: (try? container.decode(String.self, forKey: .weather)) ?? "") ?? .clear
        let value = (try? container.decode(Double.self, forKey: .horizon)) ?? 0.66
        horizon = min(0.8, max(0.5, value))
    }
}

extension LittleTDailyScene {
    /// Reports written before the model learned to vary its picture carry no
    /// version, so the app rotates their composition by date instead.
    static let compositionVersion = 3

    // The eleven original indices are part of how reports without a saved scene look.
    private static let legacyModes: [Mode] = [
        .path, .tree, .summit, .lamp, .street, .converge, .narrow, .pair, .rhythm, .milestone, .spread
    ]

    // Alternate wide views and close-ups. Each 24-day cycle visits every composition.
    static let rotation: [Mode] = [
        .lighthouse, .tree, .train, .camp, .converge, .balloon, .library, .path,
        .greenhouse, .summit, .bridge, .pair, .sailboat, .street, .mill, .narrow,
        .observatory, .rhythm, .cabin, .milestone, .kite, .lamp, .cableway, .spread
    ]

    /// The day's position in the Gregorian calendar, independent of the
    /// device's time zone, so every locale sees the same plate for a date.
    static func dayNumber(_ day: String) -> Int {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return 0 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        guard let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return 0 }
        return Int((date.timeIntervalSince1970 / 86_400).rounded(.down))
    }

    static func dailyVariant(day: String, base: LittleTDailyScene? = nil, legacy: Bool = false,
                             excluding: Set<Mode> = []) -> LittleTDailyScene {
        let number = dayNumber(day) + 3
        let modes = legacy ? legacyModes : rotation
        let start = ((number % modes.count) + modes.count) % modes.count
        let weather = base?.weather ?? .clear
        var order = Array(modes[start...]) + modes[..<start]
        if weather == .rain {
            // Rooms and landscape interiors need their own rain masks.
            order = [.street] + order.filter { ![.lamp, .library, .camp, .greenhouse].contains($0) }
        }
        let mode = order.first { !excluding.contains($0) } ?? modes[start]
        let horizon = base?.horizon ?? (0.58 + Double(((number % 18) + 18) % 18) / 100)
        return LittleTDailyScene(mode: mode, tone: base?.tone ?? .day, weather: weather, horizon: horizon)
    }

    static func resolved(_ proposed: LittleTDailyScene?, day: String, previous: [LittleTDailyScene],
                         recordingHours: [Int] = []) -> LittleTDailyScene {
        let recent = Set(previous.prefix(3).map(\.mode))
        var choice: LittleTDailyScene
        if let proposed, !previous.prefix(3).contains(where: {
            $0.mode == proposed.mode && $0.weather == proposed.weather
        }) {
            choice = proposed
        } else {
            choice = dailyVariant(day: day, base: proposed, excluding: recent)
        }
        // One vote per recording, never one per transcript chunk. Mixed days keep
        // the model's lighting. Only the resulting scene is saved with the report.
        if !recordingHours.isEmpty {
            let majority = recordingHours.count / 2
            if recordingHours.filter({ $0 >= 21 || $0 < 5 }).count > majority { choice.tone = .night }
            if recordingHours.filter({ (5..<10).contains($0) }).count > majority { choice.tone = .day }
            if recordingHours.filter({ (17..<21).contains($0) }).count > majority { choice.tone = .dusk }
        }
        return choice
    }
}
