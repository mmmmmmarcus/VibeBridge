import RemoteAudioProtocol
import SwiftUI

// MARK: - Technical drawings

/// What a drawing calls out. Each maps to the physical control that performs the job on the
/// drawn remote family, matching `RemoteButtonMapping`.
enum BlueprintHighlight: Equatable {
    case computerUse, touchSurface
}

/// Front-view geometry in millimetres. Proportions follow the published remote dimensions;
/// control positions are schematic.
private struct RemoteGeometry {
    let size: CGSize
    let corner: CGFloat
    let circles: [String: (center: CGPoint, radius: CGFloat)]
    let volume: CGRect
    let touch: CGRect?          // 1st-gen glass touch surface
    let ring: (center: CGPoint, outer: CGFloat, inner: CGFloat)?  // 2nd/3rd-gen clickpad
    let sideSiri: CGRect?

    static func of(_ generation: RemoteGeneration) -> RemoteGeometry {
        if generation == .glassTouchSurface {
            return RemoteGeometry(
                size: CGSize(width: 38, height: 124), corner: 5,
                circles: ["menu": (CGPoint(x: 10.5, y: 57), 5), "tv": (CGPoint(x: 27.5, y: 57), 5),
                          "siri": (CGPoint(x: 10.5, y: 72), 5), "playPause": (CGPoint(x: 10.5, y: 87), 5)],
                volume: CGRect(x: 22.5, y: 66, width: 10, height: 27),
                touch: CGRect(x: 0, y: 0, width: 38, height: 46), ring: nil, sideSiri: nil)
        }
        return RemoteGeometry(
            size: CGSize(width: 35.5, height: 136), corner: 7,
            circles: ["power": (CGPoint(x: 28.5, y: 7.5), 2.5),
                      "back": (CGPoint(x: 9.25, y: 59), 5), "tv": (CGPoint(x: 26.25, y: 59), 5),
                      "playPause": (CGPoint(x: 9.25, y: 73), 5), "mute": (CGPoint(x: 9.25, y: 87), 5)],
            volume: CGRect(x: 21.25, y: 66.5, width: 10, height: 27),
            touch: nil, ring: (CGPoint(x: 17.75, y: 33), 14, 6),
            sideSiri: CGRect(x: 35.5, y: 24, width: 1.4, height: 14))
    }

    /// Anchor of the called-out control, in millimetres.
    func anchor(for highlight: BlueprintHighlight) -> CGPoint? {
        let glass = touch != nil
        switch highlight {
        case .computerUse: return glass ? nil : circles["playPause"]?.center
        case .touchSurface: return glass ? CGPoint(x: 30, y: 23) : ring.map { CGPoint(x: $0.center.x + 10, y: $0.center.y) }
        }
    }
}

/// Draws a remote front view in local millimetres onto a context already scaled to mm.
private struct RemoteDrawing {
    let geometry: RemoteGeometry
    let highlight: BlueprintHighlight
    let touchProgress: Double?

    func draw(in context: GraphicsContext, scale: CGFloat) {
        let ink = Color.primary.opacity(0.78), fine = Color.primary.opacity(0.42)
        let accent = Color.accentColor, wash = Color.accentColor.opacity(0.16)
        let line = 1 / scale, hair = 0.6 / scale
        let g = geometry
        let body = Path(roundedRect: CGRect(origin: .zero, size: g.size), cornerRadius: g.corner)

        func circle(_ key: String) -> Path? {
            g.circles[key].map { Path(ellipseIn: CGRect(x: $0.center.x - $0.radius, y: $0.center.y - $0.radius,
                                                       width: $0.radius * 2, height: $0.radius * 2)) }
        }
        func emphasise(_ path: Path) {
            context.fill(path, with: .color(wash))
            context.stroke(path, with: .color(accent), lineWidth: 1.4 / scale)
        }

        if let side = g.sideSiri {
            let path = Path(roundedRect: side, cornerRadius: 0.6)
            context.stroke(path, with: .color(ink), lineWidth: line)
        }
        context.fill(body, with: .color(Color(nsColor: .windowBackgroundColor)))
        context.stroke(body, with: .color(ink), lineWidth: line)

        if let touch = g.touch {
            var split = Path(); split.move(to: CGPoint(x: 0, y: touch.maxY)); split.addLine(to: CGPoint(x: g.size.width, y: touch.maxY))
            if highlight == .touchSurface {
                let area = Path(roundedRect: touch.insetBy(dx: 1.6, dy: 1.6), cornerRadius: g.corner - 1.6)
                context.fill(area, with: .color(wash))
                context.stroke(area, with: .style(Color.accentColor.opacity(0.6)),
                               style: StrokeStyle(lineWidth: hair, dash: [2, 1.2]))
            }
            context.stroke(split, with: .color(ink), lineWidth: hair)
        }
        if let ring = g.ring {
            let outer = Path(ellipseIn: CGRect(x: ring.center.x - ring.outer, y: ring.center.y - ring.outer,
                                               width: ring.outer * 2, height: ring.outer * 2))
            let inner = Path(ellipseIn: CGRect(x: ring.center.x - ring.inner, y: ring.center.y - ring.inner,
                                               width: ring.inner * 2, height: ring.inner * 2))
            if highlight == .touchSurface { emphasise(outer) }
            else { context.stroke(outer, with: .color(ink), lineWidth: line) }
            context.fill(inner, with: .color(Color(nsColor: .windowBackgroundColor)))
            context.stroke(inner, with: .color(ink), lineWidth: line)
        }

        let highlighted = highlight == .computerUse && g.touch == nil ? "playPause" : nil
        for key in g.circles.keys.sorted() {
            guard let path = circle(key) else { continue }
            if key == highlighted { emphasise(path) } else { context.stroke(path, with: .color(ink), lineWidth: line) }
        }
        let volume = Path(roundedRect: g.volume, cornerRadius: g.volume.width / 2)
        context.stroke(volume, with: .color(ink), lineWidth: line)
        var signs = Path()
        let plus = CGPoint(x: g.volume.midX, y: g.volume.minY + 6), minus = CGPoint(x: g.volume.midX, y: g.volume.maxY - 6)
        signs.move(to: CGPoint(x: plus.x - 1.6, y: plus.y)); signs.addLine(to: CGPoint(x: plus.x + 1.6, y: plus.y))
        signs.move(to: CGPoint(x: plus.x, y: plus.y - 1.6)); signs.addLine(to: CGPoint(x: plus.x, y: plus.y + 1.6))
        signs.move(to: CGPoint(x: minus.x - 1.6, y: minus.y)); signs.addLine(to: CGPoint(x: minus.x + 1.6, y: minus.y))
        context.stroke(signs, with: .color(fine), lineWidth: hair)

        if let touchProgress { drawTouch(progress: touchProgress, in: context, scale: scale) }
    }

    /// A fingertip and its trail: straight across the glass surface, around the clickpad ring.
    private func drawTouch(progress: Double, in context: GraphicsContext, scale: CGFloat) {
        let g = geometry
        var trail = Path(), tip: CGPoint
        if let touch = g.touch {
            let start = CGPoint(x: touch.minX + 7, y: touch.midY), end = CGPoint(x: touch.maxX - 7, y: touch.midY)
            tip = CGPoint(x: start.x + (end.x - start.x) * progress, y: start.y)
            trail.move(to: start); trail.addLine(to: tip)
        } else if let ring = g.ring {
            let radius = (ring.outer + ring.inner) / 2
            let startAngle = Angle.degrees(-150), endAngle = Angle.degrees(-150 + 300 * progress)
            trail.addArc(center: ring.center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: false)
            tip = CGPoint(x: ring.center.x + radius * cos(endAngle.radians), y: ring.center.y + radius * sin(endAngle.radians))
        } else { return }
        context.stroke(trail, with: .style(Color.accentColor.opacity(0.45)),
                       style: StrokeStyle(lineWidth: 1.2 / scale, lineCap: .round, dash: [1.5, 1.5]))
        let finger = Path(ellipseIn: CGRect(x: tip.x - 3.2, y: tip.y - 3.2, width: 6.4, height: 6.4))
        context.fill(finger, with: .color(Color.accentColor.opacity(0.3)))
        context.stroke(finger, with: .color(Color.accentColor), lineWidth: 1.2 / scale)
    }
}

/// Front-view technical drawing with an optional callout balloon.
struct RemoteBlueprint: View {
    let generation: RemoteGeneration
    let highlight: BlueprintHighlight
    var symbol: String? = nil
    var touchProgress: Double? = nil

    var body: some View {
        Canvas { context, size in
            let geometry = RemoteGeometry.of(generation)
            let scale = (size.height - 22) / geometry.size.height
            let drawn = CGSize(width: geometry.size.width * scale, height: geometry.size.height * scale)
            let origin = CGPoint(x: ((size.width - drawn.width) / 2).rounded(), y: ((size.height - drawn.height) / 2).rounded())
            let fine = Color.primary.opacity(0.4)

            // Centre line, chain-dashed past both ends as on a drawing.
            var centre = Path()
            centre.move(to: CGPoint(x: size.width / 2, y: origin.y - 7))
            centre.addLine(to: CGPoint(x: size.width / 2, y: origin.y + drawn.height + 7))
            context.stroke(centre, with: .color(fine), style: StrokeStyle(lineWidth: 0.5, dash: [6, 2, 1.5, 2]))

            var remote = context
            remote.translateBy(x: origin.x, y: origin.y)
            remote.scaleBy(x: scale, y: scale)
            RemoteDrawing(geometry: geometry, highlight: highlight, touchProgress: touchProgress)
                .draw(in: remote, scale: scale)

            if let symbol, let anchor = geometry.anchor(for: highlight) {
                let point = CGPoint(x: origin.x + anchor.x * scale, y: origin.y + anchor.y * scale)
                let balloon = CGPoint(x: origin.x + drawn.width + 30, y: min(max(point.y, 16), size.height - 16))
                var leader = Path()
                leader.move(to: point); leader.addLine(to: CGPoint(x: balloon.x - 11, y: balloon.y))
                context.stroke(leader, with: .color(Color.accentColor), lineWidth: 0.8)
                context.fill(Path(ellipseIn: CGRect(x: point.x - 1.6, y: point.y - 1.6, width: 3.2, height: 3.2)),
                             with: .color(Color.accentColor))
                let circle = Path(ellipseIn: CGRect(x: balloon.x - 11, y: balloon.y - 11, width: 22, height: 22))
                context.fill(circle, with: .color(Color(nsColor: .windowBackgroundColor)))
                context.stroke(circle, with: .color(Color.accentColor), lineWidth: 1)
                var glyph = context.resolve(Image(systemName: symbol))
                glyph.shading = .color(Color.accentColor)
                let glyphSize = glyph.size
                let fit = min(11 / max(glyphSize.width, 1), 11 / max(glyphSize.height, 1))
                let target = CGSize(width: glyphSize.width * fit, height: glyphSize.height * fit)
                context.draw(glyph, in: CGRect(x: balloon.x - target.width / 2, y: balloon.y - target.height / 2,
                                               width: target.width, height: target.height))
            }
        }
    }
}

/// Looping demo: a fingertip moves on the drawn remote while the caret walks the sample text.
struct CursorDemo: View {
    let generation: RemoteGeneration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let sample = "Ship the fix today"

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let progress = reduceMotion ? 0.6 : Self.progress(at: timeline.date)
            HStack(spacing: 14) {
                RemoteBlueprint(generation: generation, highlight: .touchSurface, touchProgress: progress)
                    .frame(width: 64)
                caretField(progress: progress)
            }
            .frame(maxWidth: .infinity)
            .background { Canvas { context, size in BlueprintGrid.draw(in: context, size: size) } }
        }
    }

    /// Eased back-and-forth sweep with a short rest at each end.
    static func progress(at date: Date) -> Double {
        let period = 3.6
        let phase = date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
        let sweep = min(max((phase < 0.5 ? phase : 1 - phase) * 2.4 - 0.1, 0), 1)
        return 0.5 - cos(sweep * .pi) / 2
    }

    private func caretField(progress: Double) -> some View {
        let font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        let advance = ("0" as NSString).size(withAttributes: [.font: font]).width
        let position = Int((progress * Double(Self.sample.count)).rounded())
        return ZStack(alignment: .leading) {
            RoundedRectangle(cornerRadius: 4).strokeBorder(Color.primary.opacity(0.45), lineWidth: 0.8)
            Text(Self.sample).font(Font(font)).foregroundStyle(.primary).padding(.leading, 8)
            Rectangle().fill(Color.accentColor).frame(width: 1.5, height: 14)
                .offset(x: 8 + CGFloat(position) * advance - 0.75)
        }
        .frame(width: CGFloat(Self.sample.count) * advance + 16, height: 26)
    }
}

/// Faint dot grid shared by every drawing.
enum BlueprintGrid {
    static func draw(in context: GraphicsContext, size: CGSize) {
        var dots = Path()
        let step: CGFloat = 12
        var y = step / 2
        while y < size.height {
            var x = step / 2
            while x < size.width { dots.addRect(CGRect(x: x - 0.5, y: y - 0.5, width: 1, height: 1)); x += step }
            y += step
        }
        context.fill(dots, with: .color(Color.primary.opacity(0.08)))
    }
}
