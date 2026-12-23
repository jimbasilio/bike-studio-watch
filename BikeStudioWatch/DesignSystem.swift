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

/// Animated electric-blue/cyan comet arc that continuously orbits the bicycle icon while searching.
/// With Reduce Motion on, the arc stays still and gently pulses instead of spinning.
struct BikeSearchRing: View {
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var size: CGFloat = 52
    @State private var rotation: Double = 0
    @State private var pulse: Bool = false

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
                .rotationEffect(.degrees(dimmed || reduceMotion ? -90 : rotation))
                .opacity(reduceMotion && !dimmed ? (pulse ? 1.0 : 0.45) : 1.0)

            Image(systemName: "bicycle")
                .font(.system(size: size * 0.40, weight: .semibold))
                .foregroundStyle(BSTheme.cyan)
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Searching for bike")
        .onAppear {
            rotation = 0
            pulse = false
            if reduceMotion {
                withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            } else {
                withAnimation(.linear(duration: 1.15).repeatForever(autoreverses: false)) {
                    rotation = 360
                }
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

/// Coral heart icon that pulses with a subtle lub-dub timed to the live BPM.
///
/// Uses a `ContinuousClock` beat counter + `.keyframeAnimator` rather than a repeating
/// `withAnimation` keyed on BPM (which would snap/stutter on every 148->149 tick) or a
/// per-frame `TimelineView`. Freezes cleanly in Always-On Display, Reduce Motion, pause,
/// demo screenshots, or when heart rate is missing/stale.
struct BeatingHeartIcon: View {
    @Environment(\.isLuminanceReduced) private var dimmed
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let bpm: Int?
    let isFresh: Bool
    let isPaused: Bool
    let isDemoMode: Bool
    var size: CGFloat = 20

    @State private var beatCount: Int = 0
    @State private var latestBpm: Int = 0

    private var hasLiveHeartRate: Bool {
        isFresh && (bpm ?? 0) > 0
    }

    private var shouldAnimate: Bool {
        hasLiveHeartRate && !dimmed && !reduceMotion && !isPaused && !isDemoMode
    }

    private var pulseDuration: TimeInterval {
        let clamped = Double(min(220, max(30, bpm ?? 60)))
        return min(0.34, 0.55 * (60.0 / clamped))
    }

    var body: some View {
        let dur = pulseDuration
        let animate = shouldAnimate
        Image(systemName: hasLiveHeartRate ? "heart.fill" : "heart")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(
                hasLiveHeartRate
                    ? BSTheme.coral.opacity(dimmed ? 0.65 : 1.0)
                    : BSTheme.mist.opacity(0.45)
            )
            .keyframeAnimator(initialValue: 1.0, trigger: beatCount) { content, scale in
                content.scaleEffect(animate ? scale : 1.0)
            } keyframes: { _ in
                KeyframeTrack {
                    // Lub-dub double beat, duration scaled to BPM so high HR never smears.
                    CubicKeyframe(1.20, duration: dur * 0.24)
                    CubicKeyframe(0.98, duration: dur * 0.20)
                    CubicKeyframe(1.10, duration: dur * 0.22)
                    CubicKeyframe(1.00, duration: dur * 0.34)
                }
            }
            .frame(width: size + 6, height: size + 6)
            .accessibilityHidden(true)
            .onAppear {
                latestBpm = bpm ?? 0
            }
            .onChange(of: bpm) { _, newValue in
                latestBpm = newValue ?? 0
            }
            .task(id: shouldAnimate) {
                guard shouldAnimate else { return }
                let clock = ContinuousClock()
                var nextBeat = clock.now
                while !Task.isCancelled {
                    beatCount &+= 1
                    let clamped = Double(min(220, max(30, latestBpm > 0 ? latestBpm : 60)))
                    let period = 60.0 / clamped
                    nextBeat = nextBeat.advanced(by: .seconds(period))
                    let now = clock.now
                    if nextBeat < now {
                        nextBeat = now.advanced(by: .seconds(period))
                    }
                    do {
                        try await clock.sleep(until: nextBeat, tolerance: .milliseconds(25))
                    } catch {
                        break
                    }
                }
            }
    }
}
