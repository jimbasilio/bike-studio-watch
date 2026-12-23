import Foundation

/// Which BLE characteristic a power reading came from.
enum PowerSource: Equatable {
    /// FTMS Indoor Bike Data (0x2AD2) Instantaneous Power.
    case ftms
    /// Cycling Power Measurement (0x2A63) Instantaneous Power.
    case cyclingPower
}

/// True timestamp-based rolling power average (default 3 s).
///
/// Bikes that expose both FTMS and Cycling Power report the same pedal stroke twice, so the
/// window prefers FTMS: while FTMS power is flowing, Cycling Power samples are ignored instead of
/// double-counted. When FTMS stops reporting power (or never did), Cycling Power is used.
struct RollingPowerWindow: Equatable {
    struct Sample: Equatable {
        let watts: Double
        let source: PowerSource
        let at: Date
    }

    static let defaultWindowSeconds: TimeInterval = 3.0

    let windowSeconds: TimeInterval
    private(set) var samples: [Sample] = []
    private var lastFTMSPowerAt: Date?

    init(windowSeconds: TimeInterval = RollingPowerWindow.defaultWindowSeconds) {
        self.windowSeconds = windowSeconds
    }

    mutating func add(watts: Double, source: PowerSource, at date: Date) {
        let clamped = max(0, watts)
        switch source {
        case .ftms:
            lastFTMSPowerAt = date
            // FTMS takes over: drop any Cycling Power duplicates still in the window.
            samples.removeAll { $0.source == .cyclingPower }
        case .cyclingPower:
            if let ftmsAt = lastFTMSPowerAt, date.timeIntervalSince(ftmsAt) < windowSeconds {
                return
            }
        }
        samples.append(Sample(watts: clamped, source: source, at: date))
        prune(now: date)
    }

    /// Mean of the samples inside the window ending at `now`, or `nil` when none are fresh.
    func average(now: Date) -> Double? {
        let cutoff = now.addingTimeInterval(-windowSeconds)
        let fresh = samples.filter { $0.at > cutoff && $0.at <= now }
        guard !fresh.isEmpty else { return nil }
        let preferred = fresh.contains { $0.source == .ftms } ? fresh.filter { $0.source == .ftms } : fresh
        return preferred.reduce(0) { $0 + $1.watts } / Double(preferred.count)
    }

    mutating func prune(now: Date) {
        let cutoff = now.addingTimeInterval(-windowSeconds)
        samples.removeAll { $0.at <= cutoff }
    }

    mutating func reset() {
        samples.removeAll()
        lastFTMSPowerAt = nil
    }
}

/// Bottom strip on the Metrics page (bike metrics in OpenRide order), settled once per connection
/// so columns never jump mid-ride. The only later change is adding W when power arrives late.
enum MetricStripLayout: Equatable {
    /// RPM · W · RES
    case full
    /// RPM · W (bike reports cadence + power, no resistance)
    case noResistance
    /// W (power-only device without cadence)
    case powerOnly
    /// RPM (· RES) on a cadence bike without power
    case cadenceOnly(hasResistance: Bool)

    static func settle(hasCadence: Bool, hasPower: Bool, hasResistance: Bool) -> MetricStripLayout {
        if hasCadence && hasPower {
            return hasResistance ? .full : .noResistance
        }
        if hasCadence {
            return .cadenceOnly(hasResistance: hasResistance)
        }
        return .powerOnly
    }

    /// Adds the W column to a layout settled before any power arrived. RPM and RES never change.
    func addingPower() -> MetricStripLayout {
        switch self {
        case .cadenceOnly(let hasResistance):
            return hasResistance ? .full : .noResistance
        case .full, .noResistance, .powerOnly:
            return self
        }
    }
}

/// Merges FTMS and Cycling Power packets with per-field freshness tracking.
///
/// Fields are only ever updated from packets that actually contained them, and a field that has not
/// been refreshed within `staleAfterSeconds` reads back as `nil` (shown as `—`, never as `0`).
struct LiveTelemetryStore: Equatable {
    static let defaultStaleAfterSeconds: TimeInterval = 5.0
    /// Unless the first packets already show cadence, power and resistance, the layout waits this
    /// long after the first packet so split FTMS packets and Cycling Power can still contribute.
    static let layoutSettleSeconds: TimeInterval = 4.0

    struct Field<Value: Equatable>: Equatable {
        var value: Value
        var at: Date
    }

    let staleAfterSeconds: TimeInterval
    private(set) var speedKmh: Field<Double>?
    private(set) var cadenceRpm: Field<Double>?
    private(set) var resistance: Field<Int>?
    private(set) var ftmsWatts: Field<Double>?
    private(set) var cyclingPowerWatts: Field<Double>?
    private(set) var power = RollingPowerWindow()
    private(set) var stripLayout: MetricStripLayout?
    private var firstPacketAt: Date?
    private var everSawCadence = false
    private var everSawPower = false
    private var everSawResistance = false

    init(staleAfterSeconds: TimeInterval = LiveTelemetryStore.defaultStaleAfterSeconds) {
        self.staleAfterSeconds = staleAfterSeconds
    }

    /// Ingests an FTMS Indoor Bike Data packet. Omitted fields keep their previous timestamp.
    mutating func ingestFTMS(_ packet: BikeTelemetry, at date: Date) {
        noteFirstPacket(at: date)
        if let v = packet.speedKmh { speedKmh = Field(value: v, at: date) }
        if let v = packet.cadenceRpm { cadenceRpm = Field(value: v, at: date); everSawCadence = true }
        if let v = packet.resistance { resistance = Field(value: v, at: date); everSawResistance = true }
        if let v = packet.watts {
            ftmsWatts = Field(value: v, at: date)
            everSawPower = true
            power.add(watts: v, source: .ftms, at: date)
        }
        settleLayoutIfDue(now: date)
    }

    /// Ingests a Cycling Power Measurement packet.
    mutating func ingestCyclingPower(watts: Double, at date: Date) {
        noteFirstPacket(at: date)
        cyclingPowerWatts = Field(value: max(0, watts), at: date)
        everSawPower = true
        power.add(watts: watts, source: .cyclingPower, at: date)
        settleLayoutIfDue(now: date)
    }

    /// Call periodically so layouts still settle when no further packet arrives. Settles at once
    /// when every column has been seen (e.g. Grupetto), otherwise after `layoutSettleSeconds`.
    /// Once settled, only a late W column is ever added.
    mutating func settleLayoutIfDue(now: Date) {
        if let layout = stripLayout {
            if everSawPower { stripLayout = layout.addingPower() }
            return
        }
        guard let first = firstPacketAt else { return }
        let sawEveryColumn = everSawCadence && everSawPower && everSawResistance
        guard sawEveryColumn || now.timeIntervalSince(first) >= Self.layoutSettleSeconds else { return }
        stripLayout = .settle(hasCadence: everSawCadence, hasPower: everSawPower, hasResistance: everSawResistance)
    }

    /// Fresh snapshot: stale/unsupported fields are `nil`. Instantaneous watts prefer FTMS.
    func snapshot(now: Date) -> BikeTelemetry {
        func fresh<V>(_ f: Field<V>?) -> V? {
            guard let f, now.timeIntervalSince(f.at) <= staleAfterSeconds else { return nil }
            return f.value
        }
        let latest = [speedKmh?.at, cadenceRpm?.at, resistance?.at, ftmsWatts?.at, cyclingPowerWatts?.at]
            .compactMap { $0 }
            .max()
        return BikeTelemetry(
            speedKmh: fresh(speedKmh),
            cadenceRpm: fresh(cadenceRpm),
            resistance: fresh(resistance),
            watts: fresh(ftmsWatts) ?? fresh(cyclingPowerWatts),
            receivedAt: latest
        )
    }

    func rollingPower(now: Date) -> Double? {
        power.average(now: now)
    }

    /// Clears measurements. `keepLayout` preserves the settled strip across a mid-ride reconnect.
    mutating func reset(keepLayout: Bool) {
        let layout = stripLayout
        let sawCadence = everSawCadence
        let sawPower = everSawPower
        let sawResistance = everSawResistance
        self = LiveTelemetryStore(staleAfterSeconds: staleAfterSeconds)
        if keepLayout {
            stripLayout = layout
            everSawCadence = sawCadence
            everSawPower = sawPower
            everSawResistance = sawResistance
        }
    }

    private mutating func noteFirstPacket(at date: Date) {
        if firstPacketAt == nil { firstPacketAt = date }
    }
}

/// Tracks sustained mid-ride bike-link loss so the rider gets exactly one warning, and one distinct
/// recovery cue only once valid parsed telemetry resumes (not merely when the link reconnects).
struct RideLinkMonitor: Equatable {
    static let defaultGraceSeconds: TimeInterval = 5.0

    enum Event: Equatable {
        case none
        case lost
        case recovered
    }

    let graceSeconds: TimeInterval
    private(set) var disconnectedSince: Date?
    private(set) var isLinkLost = false

    init(graceSeconds: TimeInterval = RideLinkMonitor.defaultGraceSeconds) {
        self.graceSeconds = graceSeconds
    }

    /// Periodic check. Brief blips shorter than the grace period never alert. While paused, a new
    /// loss is not raised (the rider may have walked away and the bike gone to sleep).
    mutating func tick(isConnected: Bool, isPaused: Bool, now: Date) -> Event {
        if isConnected {
            disconnectedSince = nil
            return .none
        }
        if disconnectedSince == nil { disconnectedSince = now }
        guard !isLinkLost, !isPaused, let since = disconnectedSince,
              now.timeIntervalSince(since) >= graceSeconds else { return .none }
        isLinkLost = true
        return .lost
    }

    /// Call when a parsed packet carrying at least one measurement field arrives.
    mutating func didReceiveValidTelemetry() -> Event {
        disconnectedSince = nil
        guard isLinkLost else { return .none }
        isLinkLost = false
        return .recovered
    }

    mutating func reset() {
        disconnectedSince = nil
        isLinkLost = false
    }
}
