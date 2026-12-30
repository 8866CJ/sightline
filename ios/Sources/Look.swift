import SwiftUI

// One look for the whole app. Black so nothing tints your eye while you judge a picture, chalk for words,
// and one pale yellow that only ever means "act here" or "lined up".
extension Color {
    static let paper = Color(red: 0x0b / 255, green: 0x0c / 255, blue: 0x0b / 255), raised = Color(red: 0x1e / 255, green: 0x1f / 255, blue: 0x1d / 255)
    static let chalk = Color(red: 0xf2 / 255, green: 0xf1 / 255, blue: 0xea / 255), dim = Color(red: 0xae / 255, green: 0xaf / 255, blue: 0xa6 / 255)
    static let bright = Color(red: 1, green: 0xe3 / 255, blue: 0xa1 / 255), ink = Color(red: 0x1b / 255, green: 0x1a / 255, blue: 0x12 / 255)
}
extension Animation {
    static let answer = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.16)   // presses
    static let settle = Animation.timingCurve(0.22, 1, 0.36, 1, duration: 0.32)   // things arriving
}
enum Feel {
    @MainActor static func tick() { UISelectionFeedbackGenerator().selectionChanged() }
    @MainActor static func tap() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    @MainActor static func shot() { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
    @MainActor static func done() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
}

struct Big: ButtonStyle {
    var strong = true
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.body.weight(.semibold)).padding(.horizontal, 18).frame(maxWidth: .infinity, minHeight: 52)
            .background(strong ? Color.bright : .raised, in: .rect(cornerRadius: 14)).foregroundStyle(strong ? Color.ink : .chalk)
            .scaleEffect(c.isPressed ? 0.98 : 1).opacity(c.isPressed ? 0.8 : 1).animation(.answer, value: c.isPressed)
    }
}
/// Controls that float over a picture.
struct Floating: ButtonStyle {
    var on = false
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(.subheadline.weight(.semibold)).foregroundStyle(on ? Color.ink : .chalk).frame(minWidth: 44, minHeight: 44).contentShape(.capsule)
            .modifier(Glass(on: on)).scaleEffect(c.isPressed ? 0.94 : 1).animation(.answer, value: c.isPressed)
    }
}
struct Glass: ViewModifier {
    var on = false
    func body(content: Content) -> some View {
        if on { content.background(Color.bright, in: .capsule) }
        else if #available(iOS 26, *) { content.glassEffect(.regular.interactive(), in: .capsule) }
        else { content.background(.ultraThinMaterial, in: .capsule) }
    }
}

/// Sightline's mark: the open corners of a viewfinder. They close into a full line when something is locked in.
struct Corners: Shape {
    var closed: CGFloat = 0
    var arm: CGFloat = 26
    var animatableData: CGFloat { get { closed } set { closed = newValue } }
    func path(in r: CGRect) -> Path {
        let a = min(arm, min(r.width, r.height) / 3), x = a + (r.width / 2 - a) * closed, y = a + (r.height / 2 - a) * closed
        var p = Path()
        for (cx, cy, sx, sy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1.0, 1.0), (r.maxX, r.maxY, -1.0, -1.0), (r.minX, r.maxY, 1.0, -1.0)] {
            p.move(to: CGPoint(x: cx + sx * x, y: cy)); p.addLine(to: CGPoint(x: cx, y: cy)); p.addLine(to: CGPoint(x: cx, y: cy + sy * y))
        }
        return p
    }
}

/// A ruler you slide under a fixed needle, with a click for every mark. Tap the number to go back to the start value.
struct Ruler: View {
    let name: String
    @Binding var value: Float
    let range: ClosedRange<Float>, step: Float, home: Float
    let text: (Float) -> String
    @State private var from: Float?
    private let gap: CGFloat = 9
    var body: some View {
        VStack(spacing: 6) {
            Button { value = home; Feel.tap() } label: { Text(text(value)).font(.title3.weight(.semibold).monospacedDigit()).foregroundStyle(abs(value - home) < step / 2 ? Color.chalk : .bright).contentTransition(.numericText(value: Double(value))) }
                .frame(minHeight: 32).accessibilityHidden(true)
            Canvas { g, s in
                let at = CGFloat((value - range.lowerBound) / step), n = Int(((range.upperBound - range.lowerBound) / step).rounded()), h = Int(((home - range.lowerBound) / step).rounded())
                let half = Int(s.width / gap / 2) + 2
                for i in max(0, Int(at) - half)...max(0, min(n, Int(at) + half)) {
                    let x = s.width / 2 + (CGFloat(i) - at) * gap, big = i % 10 == 0, fade = 1 - pow(abs(x - s.width / 2) / (s.width / 2), 2)
                    guard fade > 0 else { continue }
                    g.fill(Path(CGRect(x: x - 0.75, y: s.height / 2 - (big ? 11 : 6), width: 1.5, height: big ? 22 : 12)), with: .color(.chalk.opacity(fade * (big ? 0.9 : 0.45))))
                    if i == h { g.fill(Path(ellipseIn: CGRect(x: x - 2.5, y: 0, width: 5, height: 5)), with: .color(.bright.opacity(fade))) }
                }
                g.fill(Path(roundedRect: CGRect(x: s.width / 2 - 1.5, y: s.height / 2 - 17, width: 3, height: 34), cornerRadius: 1.5), with: .color(.bright))
            }
            .frame(height: 48).contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 1).onChanged { d in
                let start = from ?? value; from = start
                let raw = start - Float(d.translation.width / gap) * step, new = min(range.upperBound, max(range.lowerBound, (raw / step).rounded() * step))
                if new != value { value = new; Feel.tick() }
            }.onEnded { _ in from = nil })
        }
        .accessibilityElement(children: .ignore).accessibilityLabel(name).accessibilityValue(text(value))
        .accessibilityAdjustableAction { value = min(range.upperBound, max(range.lowerBound, value + ($0 == .increment ? step * 5 : -step * 5))) }
    }
}

/// Moments of the video along the bottom. Slide anywhere on it to move through time.
struct FilmStrip: View {
    let rec: Recording
    @Binding var n: Int
    @State private var pics: [CGImage] = []
    var body: some View {
        GeometryReader { g in
            let last = max(1, rec.frames.count - 1)
            ZStack(alignment: .leading) {
                HStack(spacing: 0) { ForEach(0..<9, id: \.self) { i in ZStack { Color.raised; if i < pics.count { Image(decorative: pics[i], scale: 1).resizable().scaledToFill() } }.frame(width: g.size.width / 9, height: 48).clipped() } }.clipShape(.rect(cornerRadius: 10)).opacity(0.85)
                RoundedRectangle(cornerRadius: 2).fill(Color.bright).frame(width: 4, height: 58).shadow(color: .black.opacity(0.5), radius: 3).offset(x: CGFloat(n) / CGFloat(last) * (g.size.width - 4))
            }.frame(maxHeight: .infinity).contentShape(.rect)
            .gesture(DragGesture(minimumDistance: 0).onChanged { d in
                let new = min(last, max(0, Int((d.location.x / g.size.width * CGFloat(last)).rounded())))
                if new != n { if new == 0 || new == last { Feel.tap() }; n = new }
            })
        }
        .frame(height: 60)
        .task { for i in 0..<9 { if let p = try? await rec.still(i * (rec.frames.count - 1) / 8, maxSide: 160) { pics.append(p) } } }
        .accessibilityElement().accessibilityLabel("Moment in the video").accessibilityValue(String(format: "%.1f seconds", Double(n) / rec.info.fps))
        .accessibilityAdjustableAction { n = min(rec.frames.count - 1, max(0, n + ($0 == .increment ? 15 : -15))) }
    }
}

struct Working: View {
    let text: String, value: Double
    var body: some View {
        VStack(spacing: 12) {
            Text("\(Int(value * 100))").font(.system(size: 56, weight: .semibold).monospacedDigit()).contentTransition(.numericText(value: value))
            ProgressView(value: value).frame(width: 180); Text(text).font(.subheadline).foregroundStyle(Color.dim)
        }.animation(.settle, value: value).accessibilityElement(children: .ignore).accessibilityLabel("\(text), \(Int(value * 100)) percent")
    }
}
