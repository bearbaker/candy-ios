import SwiftUI

/// Colours for the fainted candy, so it also looks right in dark mode.
private enum Faint {
    static let ink = Palette.onBackground
    static let body = Color.dynamic(0xE9E2E6, 0x3A3242)
    static let wrapper = Color.dynamic(0xF2EBEF, 0x2E2638)
    static let stripe = Color.dynamic(0xCFC5CB, 0x4F4558)
}

private extension Path {
    init(svg d: String) {
        self.init()
        for segment in SVGPath.parse(d) {
            switch segment {
            case .move(let p): move(to: CGPoint(x: p.x, y: p.y))
            case .line(let p): addLine(to: CGPoint(x: p.x, y: p.y))
            case .quad(let c, let p): addQuadCurve(to: CGPoint(x: p.x, y: p.y), control: CGPoint(x: c.x, y: c.y))
            case .close: closeSubpath()
            }
        }
    }
}

private enum BigShapes {
    static let left = Path(svg: "M33 60L13 70Q8 82 16 94L37 76Z")
    static let right = Path(svg: "M87 60l20 10q5 12-3 24L83 76Z")
    static let stripes = Path(svg: "M47 43q-6 19 0 38M73 43q6 19 0 38")
    static let eyes = Path(svg: "M47 53l7 7M54 53l-7 7M66 53l7 7M73 53l-7 7")
    static let mouth = Path(svg: "M51 72q4.5-4 9 0t9 0")
    static let dizzy = Path(svg: "M96 30q3-6 8-6M101 40q4-3 8-2")
    static let body = Path(ellipseIn: CGRect(x: 32, y: 39, width: 56, height: 46))
    static let shadow = Path(ellipseIn: CGRect(x: 26, y: 93, width: 68, height: 10))
    static let halo = Path(ellipseIn: CGRect(x: 45, y: 21, width: 34, height: 10))
}

private enum SmallShapes {
    static let left = Path(svg: "M6.6 12.6L3.4 14.2Q2.7 16.8 4.2 19L7.6 15.2Z")
    static let right = Path(svg: "M17.4 12.6l3.2 1.6q.7 2.6-.8 4.8l-3.4-3.8Z")
    static let eyes = Path(svg: "M9 10.8l1.6 1.6M10.6 10.8L9 12.4M13.4 10.8l1.6 1.6M15 10.8l-1.6 1.6")
    static let body = Path(ellipseIn: CGRect(x: 6.4, y: 8.2, width: 11.2, height: 9.6))
    static let halo = Path(ellipseIn: CGRect(x: 8.5, y: 3.7, width: 8, height: 2.6))
}

/// The fainted candy shown when Candy can't reach OpenCode on your PC:
/// halo, X eyes, wobbly mouth, droopy wrappers. `small` is the banner version.
struct FaintedCandy: View {
    var small = false

    var body: some View {
        Canvas { context, size in
            if small { drawSmall(&context, size) } else { drawBig(&context, size) }
        }
        .accessibilityLabel("Candy has fainted: not connected")
    }

    private func round(_ width: CGFloat) -> StrokeStyle {
        StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
    }

    /// Big version, laid out on a 120 × 105 grid.
    private func drawBig(_ context: inout GraphicsContext, _ size: CGSize) {
        let k = min(size.width / 120, size.height / 105)
        context.scaleBy(x: k, y: k)
        context.fill(BigShapes.shadow, with: .color(Faint.ink.opacity(0.07)))

        var tilted = context
        tilted.translateBy(x: 60, y: 62)
        tilted.rotate(by: .degrees(-10))
        tilted.translateBy(x: -60, y: -62)
        for wrapper in [BigShapes.left, BigShapes.right] {
            tilted.fill(wrapper, with: .color(Faint.wrapper))
            tilted.stroke(wrapper, with: .color(Faint.ink), style: round(3.2))
        }
        tilted.fill(BigShapes.body, with: .color(Faint.body))
        tilted.stroke(BigShapes.body, with: .color(Faint.ink), style: round(3.2))
        tilted.stroke(BigShapes.stripes, with: .color(Faint.stripe), style: round(3))
        tilted.stroke(BigShapes.eyes, with: .color(Faint.ink), style: round(3))
        tilted.stroke(BigShapes.mouth, with: .color(Faint.ink), style: round(3))

        context.stroke(BigShapes.halo, with: .color(Candy.lemon), style: round(3.4))
        context.stroke(BigShapes.dizzy, with: .color(Faint.stripe), style: round(2.6))
    }

    /// Small version for banners, on a 24 × 24 grid.
    private func drawSmall(_ context: inout GraphicsContext, _ size: CGSize) {
        let k = min(size.width, size.height) / 24
        context.scaleBy(x: k, y: k)

        var tilted = context
        tilted.translateBy(x: 12, y: 13)
        tilted.rotate(by: .degrees(-10))
        tilted.translateBy(x: -12, y: -13)
        for wrapper in [SmallShapes.left, SmallShapes.right] {
            tilted.fill(wrapper, with: .color(Faint.wrapper))
            tilted.stroke(wrapper, with: .color(Faint.ink), style: round(1.6))
        }
        tilted.fill(SmallShapes.body, with: .color(Faint.body))
        tilted.stroke(SmallShapes.body, with: .color(Faint.ink), style: round(1.6))
        tilted.stroke(SmallShapes.eyes, with: .color(Faint.ink), style: round(1.4))

        context.stroke(SmallShapes.halo, with: .color(Candy.lemon), style: round(1.4))
    }
}

/// Full screen shown on home when nothing could be loaded because the PC can't be reached.
struct OfflineState: View {
    let retryIn: Int?
    let retrying: Bool
    let onRetry: () -> Void
    let onPairAgain: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            FaintedCandy().frame(width: 150, height: 131)
            Text("Can't reach your PC")
                .font(CandyFont.sans(22, 800, .title2))
                .multilineTextAlignment(.center)
                .padding(.top, 14)
            Text("Candy couldn't connect to OpenCode on your PC.")
                .font(CandyFont.bodyMedium)
                .foregroundStyle(Palette.onSurfaceVariant)
                .multilineTextAlignment(.center)
                .padding(.top, 6)
            Button(action: onRetry) {
                if retrying { ProgressView().tint(Palette.onPrimary) } else { Text("Try again") }
            }
            .buttonStyle(OfflinePrimaryButtonStyle())
            .disabled(retrying)
            .padding(.top, 22)
            Button("Pair again", action: onPairAgain)
                .font(CandyFont.label)
                .frame(minHeight: 44)
                .padding(.top, 4)
            Text(retrying ? "Trying again…" : retryIn.map { "Trying again automatically in \($0) s…" } ?? " ")
                .font(CandyFont.bodySmall)
                .foregroundStyle(Palette.onSurfaceVariant)
                .monospacedDigit()
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Compact card with the small fainted candy, for when there is still something on screen.
struct OfflineBanner: View {
    let title: String
    let subtitle: String
    let onRetry: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            FaintedCandy(small: true).frame(width: 38, height: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(CandyFont.titleSmall).foregroundStyle(Palette.onBackground)
                Text(subtitle).font(CandyFont.bodySmall).foregroundStyle(Palette.onSurfaceVariant).monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(action: onRetry) {
                Text("Retry")
                    .font(CandyFont.label)
                    .foregroundStyle(Palette.onPrimaryContainer)
                    .padding(.horizontal, 16)
                    .frame(height: 36)
                    .background(Palette.primaryContainer, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(8)
        .background(Palette.containerLowest, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).stroke(Palette.outlineVariant, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}

/// Full-width primary button, 48 pt high.
private struct OfflinePrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(CandyFont.label)
            .foregroundStyle(Palette.onPrimary)
            .frame(maxWidth: .infinity)
            .frame(height: 48)
            .background(Palette.primary.opacity(enabled ? 1 : 0.6), in: Capsule())
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
    }
}
