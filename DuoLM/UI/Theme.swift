import SwiftUI

/// DuoLM's colours. Grey carries the structure; red means one thing only: something is live right now.
extension Color {
    static let duoRed = Color(dark: 0xF0353F, light: 0xD3141F)
    static let duoGreen = Color(dark: 0x30D158, light: 0x248A3D)
    static let ground = Color(dark: 0x000000, light: 0xFFFFFF)
    static let panel = Color(dark: 0x131315, light: 0xF3F3F4)
    static let raised = Color(dark: 0x222225, light: 0xE6E6E8)
    static let hairline = Color(dark: 0x303034, light: 0xD7D7DA)
    static let ink = Color(dark: 0xF5F5F6, light: 0x0B0B0C)
    static let quiet = Color(dark: 0x9C9CA3, light: 0x626268)

    private init(dark: UInt32, light: UInt32) {
        self.init(uiColor: UIColor { traits in
            let v = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
        })
    }
}

/// The name drawn as the logo. The "o" is two halves that meet at a fold; the right half is red.
/// The same geometry as Brand/make_brand.py: 100 units tall, 412 wide, strokes 12 units thick.
struct Wordmark: View {
    var height: CGFloat = 22
    var color: Color = .ink

    var body: some View {
        ZStack {
            Letters().fill(color)
            FoldedO(right: false, outer: 0.35, inner: 0.23, gap: 0.04).fill(color)
                .frame(width: height, height: height).offset(x: height * (2.12 - 2.06), y: height * 0.15)
            FoldedO(right: true, outer: 0.35, inner: 0.23, gap: 0.04).fill(Color.duoRed)
                .frame(width: height, height: height).offset(x: height * (2.12 - 2.06), y: height * 0.15)
        }
        .frame(width: height * 4.12, height: height)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("DuoLM")
    }

    private struct Letters: Shape {
        func path(in rect: CGRect) -> Path {
            let s = rect.height / 100
            func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s, y: y * s) }
            let line = StrokeStyle(lineWidth: 12 * s, lineCap: .butt, lineJoin: .miter)
            var d = Path()
            d.move(to: pt(38, 6)); d.addLine(to: pt(6, 6)); d.addLine(to: pt(6, 94)); d.addLine(to: pt(38, 94))
            d.addArc(center: pt(38, 50), radius: 44 * s, startAngle: .degrees(90), endAngle: .degrees(-90), clockwise: true)
            d.closeSubpath()
            var u = Path()
            u.move(to: pt(108, 30)); u.addLine(to: pt(108, 68))
            u.addArc(center: pt(134, 68), radius: 26 * s, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: true)
            u.addLine(to: pt(160, 30)); u.move(to: pt(160, 66)); u.addLine(to: pt(160, 100))
            var l = Path()
            l.move(to: pt(266, 0)); l.addLine(to: pt(266, 94)); l.addLine(to: pt(304, 94))
            var out = d.strokedPath(line)
            out.addPath(u.strokedPath(line)); out.addPath(l.strokedPath(line))
            out.addLines([(316, 0), (329, 0), (364, 55), (399, 0), (412, 0), (412, 100), (400, 100), (400, 21), (368.5, 70), (359.5, 70), (328, 21), (328, 100), (316, 100)].map { pt($0.0, $0.1) })
            out.closeSubpath()
            return out
        }
    }
}

/// Half a ring cut by a straight line, the fold. Sizes are fractions of the frame's height.
struct FoldedO: Shape {
    var right: Bool
    var outer: CGFloat = 0.49, inner: CGFloat = 0.32, gap: CGFloat = 0.056

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.midX, y: rect.midY), h = rect.height, start: Double = right ? -90 : 90
        let a = asin(Double(gap / outer)) * 180 / .pi, b = asin(Double(gap / inner)) * 180 / .pi
        return Path { p in
            p.addArc(center: center, radius: outer * h, startAngle: .degrees(start + a), endAngle: .degrees(start + 180 - a), clockwise: false)
            p.addArc(center: center, radius: inner * h, startAngle: .degrees(start + 180 - b), endAngle: .degrees(start + b), clockwise: true)
            p.closeSubpath()
        }
    }
}

/// The split "o" alone, for places too small for the name. It turns while something is running.
struct DuoDot: View {
    var size: CGFloat = 16
    var live = false
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        TimelineView(.animation(paused: !live || still)) { time in
            let turn = live && !still ? time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.6) / 1.6 * 360 : 0
            ZStack {
                FoldedO(right: false).fill(Color.ink)
                FoldedO(right: true).fill(Color.duoRed)
            }
            .frame(width: size, height: size)
            .environment(\.layoutDirection, .leftToRight)
            .rotationEffect(.degrees(turn))
        }
        .accessibilityHidden(true)
    }
}

/// A row of settings or facts on a panel.
struct Panel<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .background(Color.panel, in: RoundedRectangle(cornerRadius: 18))
    }
}

/// The one strong button on a screen.
struct StrongButton: ButtonStyle {
    var tint = Color.ink
    var text = Color.ground
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.body.weight(.semibold))
            .foregroundStyle(text)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(tint, in: RoundedRectangle(cornerRadius: 14))
            .opacity(!isEnabled ? 0.35 : configuration.isPressed ? 0.7 : 1)
    }
}

struct QuietButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.subheadline.weight(.medium))
            .foregroundStyle(Color.ink)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(Color.raised, in: RoundedRectangle(cornerRadius: 12))
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

extension String {
    /// Whether the text reads right to left, decided by its first letter.
    var readsRightToLeft: Bool {
        for scalar in unicodeScalars where scalar.properties.isAlphabetic {
            return (0x0590...0x08FF).contains(scalar.value) || (0xFB1D...0xFEFC).contains(scalar.value)
        }
        return AppLanguage.isArabic
    }
}
