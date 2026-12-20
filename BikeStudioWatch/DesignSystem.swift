import SwiftUI

enum BSTheme {
    static let obsidian = Color(red: 0.04, green: 0.05, blue: 0.07)
    static let cyan     = Color(red: 0.20, green: 0.84, blue: 0.98)
    static let radar    = Color(red: 0.24, green: 0.60, blue: 1.00)
    static let coral    = Color(red: 1.00, green: 0.34, blue: 0.38)
    static let mist     = Color.white.opacity(0.72)

    static func numeral(_ size: CGFloat, _ weight: Font.Weight = .semibold) -> Font {
        .system(size: size, weight: weight, design: .rounded).monospacedDigit()
    }
}

/// Reserves a fixed layout box matching `template` so changing digit counts
/// (e.g. 10 -> 9, -- -> 142, 99 -> 100) never shifts neighboring views.
struct FixedNumeral: View {
    let value: String
    let template: String
    let font: Font
    var alignment: Alignment = .leading

    var body: some View {
        Text(template)
            .font(font)
            .hidden()
            .overlay(alignment: alignment) {
                Text(value)
                    .font(font)
                    .lineLimit(1)
            }
    }
}


/// Animated electric-blue/cyan comet arc that continuously orbits the bicycle icon while searching.
struct BikeSearchRing: View {
    @Environment(\.isLuminanceReduced) private var dimmed
    var size: CGFloat = 52
    @State private var rotation: Double = 0

    var body: some View {
        ZStack {
            Circle()
                .stroke(BSTheme.radar.opacity(0.24), lineWidth: 3.5)

            Circle()
                .trim(from: 0.0, to: 0.36)
                .stroke(
                    AngularGradient(
                        gradient: Gradient(colors: [BSTheme.radar.opacity(0.05), BSTheme.radar, BSTheme.cyan]),
                        center: .center,
                        startAngle: .degrees(0),
                        endAngle: .degrees(130)
                    ),
                    style: StrokeStyle(lineWidth: 3.5, lineCap: .round)
                )
                .rotationEffect(.degrees(dimmed ? -90 : rotation))

            Image(systemName: "bicycle")
                .font(.system(size: size * 0.40, weight: .semibold))
                .foregroundStyle(BSTheme.cyan)
        }
        .frame(width: size, height: size)
        .onAppear {
            rotation = 0
            withAnimation(.linear(duration: 1.15).repeatForever(autoreverses: false)) {
                rotation = 360
            }
        }
    }
}

struct ScanRing: View {
    let remaining: Int
    let total: Int
    var size: CGFloat = 48

    var body: some View {
        Gauge(value: Double(max(0, remaining)), in: 0...Double(max(1, total))) {
            EmptyView()
        } currentValueLabel: {
            Text(String(format: "%02d", max(0, remaining)))
                .font(BSTheme.numeral(size * 0.44, .bold))
                .foregroundStyle(.white)
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .tint(BSTheme.cyan)
        .frame(width: size, height: size)
    }
}

func formatRideDuration(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds))
    let h = total / 3600
    let m = (total % 3600) / 60
    let s = total % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
}
