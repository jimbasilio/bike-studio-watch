import Foundation

enum RideEndReason: Equatable {
    case manual
    case autoInactivity(minutes: Int)
    case bikeFinished
    case bikeDisconnected(minutes: Int)
    /// watchOS ended the workout session unexpectedly; the ride was saved instead of being lost.
    case sessionEnded

    var isAutomatic: Bool {
        self != .manual
    }

    var summaryBannerTitle: String {
        switch self {
        case .manual:
            return ""
        case .autoInactivity(let minutes):
            return "Auto-saved · \(minutes)m inactive"
        case .bikeFinished:
            return "Auto-saved · Ride ended on bike"
        case .bikeDisconnected(let minutes):
            return "Auto-saved · Bike disconnected \(minutes)m"
        case .sessionEnded:
            return "Saved · watchOS ended the workout"
        }
    }
}

enum BikeFinishSource: Equatable {
    case openRide
    case ftmsBike

    var label: String {
        switch self {
        case .openRide: return "Ride finished on bike"
        case .ftmsBike: return "Bike stopped"
        }
    }
}

struct RideAutoSettings: Equatable {
    static let autoPauseKey = "bikestudiowatch.autoPauseEnabled"
    static let autoEndMinutesKey = "bikestudiowatch.autoEndMinutes"
    static let followBikeFinishKey = "bikestudiowatch.followBikeFinish"

    static let allowedAutoEndMinutes: [Int] = [0, 5, 10, 15]

    var autoPauseEnabled: Bool = true
    /// 0 disables watch-only auto-end; otherwise minutes paused before auto-saving.
    var autoEndMinutes: Int = 5
    var followBikeFinish: Bool = true

    static func load(from defaults: UserDefaults = .standard) -> RideAutoSettings {
        let autoPause = defaults.object(forKey: autoPauseKey) as? Bool ?? true
        let rawEnd = defaults.object(forKey: autoEndMinutesKey) as? Int ?? 5
        let autoEnd = allowedAutoEndMinutes.contains(rawEnd) ? rawEnd : 5
        let followBike = defaults.object(forKey: followBikeFinishKey) as? Bool ?? true
        return RideAutoSettings(
            autoPauseEnabled: autoPause,
            autoEndMinutes: autoEnd,
            followBikeFinish: followBike
        )
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(autoPauseEnabled, forKey: Self.autoPauseKey)
        defaults.set(autoEndMinutes, forKey: Self.autoEndMinutesKey)
        defaults.set(followBikeFinish, forKey: Self.followBikeFinishKey)
    }
}

enum RideAutoState: Equatable {
    case inactive
    case unarmed
    case riding
    case manualPaused
    case autoPaused(since: Date, endDeadline: Date?, nudgeAt: Date?)
    case bikeFinishCountdown(deadline: Date, source: BikeFinishSource, isDiscardedOnBike: Bool)

    var isAutoPaused: Bool {
        if case .autoPaused = self { return true }
        return false
    }

    var isBikeFinishCountdown: Bool {
        if case .bikeFinishCountdown = self { return true }
        return false
    }
}

enum RideAutoAction: Equatable {
    case pauseSession(dropPendingZeroSamples: Bool)
    case resumeSession
    case flushPendingZeroSamples
    case clearPendingZeroSamples
    case playNudgeHaptic
    case finishAndSave(reason: RideEndReason)
}

/// Pure, wall-clock-driven state machine for Phase 1 (watch-only auto-pause / auto-end)
/// and Phase 2 (explicit bike-triggered finish over BLE).
final class RideAutoStateEngine {
    // Thresholds tuned for indoor cycling with hysteresis against accidental crank bumps.
    static let armingRequiredSeconds: TimeInterval = 10.0
    static let credibleCadenceRpm: Double = 20.0
    static let credibleWatts: Double = 20.0
    static let autoPauseIdleSeconds: TimeInterval = 15.0
    static let autoResumePedalSeconds: TimeInterval = 2.5
    static let telemetryStaleSeconds: TimeInterval = 5.0
    static let nudgeDelaySeconds: TimeInterval = 180.0       // 3 minutes paused
    static let disconnectSafetyMinutes: Int = 10             // 10 minutes disconnected while riding
    static let bikeFinishGraceSeconds: TimeInterval = 15.0   // 15s grace window after explicit bike finish

    private(set) var state: RideAutoState = .inactive
    var settings: RideAutoSettings

    private(set) var isNudgeActive: Bool = false
    private(set) var isBufferingZeroSamples: Bool = false

    private var cumulativeActiveSeconds: TimeInterval = 0
    private var lastTelemetryProcessedAt: Date?
    private var zeroSince: Date?
    private var resumePedalSince: Date?
    private var disconnectedWhileRidingSince: Date?
    private var didFireNudgeHaptic: Bool = false

    // Phase 2 ride-lifecycle tracking (prevents stale/duplicate finish triggers)
    private var baselineSequence: UInt16?
    private var lastSeenSequence: UInt16?
    private var trackedRideId: UInt32?
    private var ignoredFinishRideIds: Set<UInt32> = []
    private var pausedByBike: Bool = false

    init(settings: RideAutoSettings = RideAutoSettings()) {
        self.settings = settings
    }

    func startWorkout(at now: Date, initialLifecycle: BikeRideLifecycleEvent? = nil) {
        resetInternalTracking()
        state = .unarmed
        if let initial = initialLifecycle {
            baselineSequence = initial.sequence
            lastSeenSequence = initial.sequence
            if initial.state == .active && initial.rideId != 0 {
                trackedRideId = initial.rideId
            }
        }
    }

    func stopWorkout() {
        resetInternalTracking()
        state = .inactive
    }

    private func resetInternalTracking() {
        cumulativeActiveSeconds = 0
        lastTelemetryProcessedAt = nil
        zeroSince = nil
        resumePedalSince = nil
        disconnectedWhileRidingSince = nil
        didFireNudgeHaptic = false
        isNudgeActive = false
        isBufferingZeroSamples = false
        baselineSequence = nil
        lastSeenSequence = nil
        trackedRideId = nil
        ignoredFinishRideIds.removeAll()
        pausedByBike = false
    }

    func updateSettings(_ newSettings: RideAutoSettings, now: Date) {
        settings = newSettings
        if case .autoPaused(let since, _, _) = state {
            let newEnd = endDeadline(from: since)
            let newNudge = nudgeDate(from: since, endDeadline: newEnd)
            state = .autoPaused(since: since, endDeadline: newEnd, nudgeAt: newNudge)
            if let newNudge, now >= newNudge {
                isNudgeActive = true
            } else {
                isNudgeActive = false
                didFireNudgeHaptic = false
            }
        }
    }

    /// User manually tapped Pause (or Action Button / two-button press).
    func userDidPause() {
        guard state != .inactive else { return }
        zeroSince = nil
        resumePedalSince = nil
        disconnectedWhileRidingSince = nil
        isNudgeActive = false
        didFireNudgeHaptic = false
        isBufferingZeroSamples = false
        pausedByBike = false
        state = .manualPaused
    }

    /// User manually tapped Resume (or Action Button / two-button press).
    func userDidResume() {
        guard state != .inactive else { return }
        zeroSince = nil
        resumePedalSince = nil
        disconnectedWhileRidingSince = nil
        isNudgeActive = false
        didFireNudgeHaptic = false
        isBufferingZeroSamples = false
        pausedByBike = false
        state = cumulativeActiveSeconds >= Self.armingRequiredSeconds ? .riding : .unarmed
    }

    /// User tapped "Keep Paused" on the inactivity nudge banner — hands off auto-end cleanly.
    func keepPaused() {
        guard case .autoPaused = state else { return }
        userDidPause()
    }

    /// User tapped "Keep Riding" on the bike-finish countdown banner.
    @discardableResult
    func cancelBikeFinish(now: Date) -> [RideAutoAction] {
        guard case .bikeFinishCountdown = state else { return [] }
        if let rid = trackedRideId, rid != 0 {
            ignoredFinishRideIds.insert(rid)
        }
        zeroSince = nil
        resumePedalSince = nil
        isNudgeActive = false
        didFireNudgeHaptic = false
        isBufferingZeroSamples = false
        pausedByBike = false
        state = cumulativeActiveSeconds >= Self.armingRequiredSeconds ? .riding : .unarmed
        return [.resumeSession]
    }

    /// Evaluates an incoming FTMS / Cycling Power telemetry packet.
    func handleTelemetry(_ telemetry: BikeTelemetry, now: Date) -> [RideAutoAction] {
        guard state != .inactive, state != .manualPaused else { return [] }
        disconnectedWhileRidingSince = nil

        let dt: TimeInterval
        if let prev = lastTelemetryProcessedAt {
            dt = min(max(0, now.timeIntervalSince(prev)), 3.0)
        } else {
            dt = 1.0
        }
        lastTelemetryProcessedAt = now

        let credible = isCrediblePedaling(telemetry)
        let verifiedZero = isVerifiedZero(telemetry)

        switch state {
        case .unarmed:
            if credible {
                cumulativeActiveSeconds += dt
                if cumulativeActiveSeconds >= Self.armingRequiredSeconds {
                    state = .riding
                }
            }
            return []

        case .riding:
            if credible {
                let wasBuffering = isBufferingZeroSamples
                zeroSince = nil
                isBufferingZeroSamples = false
                return wasBuffering ? [.flushPendingZeroSamples] : []
            }
            if verifiedZero && settings.autoPauseEnabled {
                if zeroSince == nil {
                    zeroSince = now
                    isBufferingZeroSamples = true
                }
                if let zSince = zeroSince, now.timeIntervalSince(zSince) >= Self.autoPauseIdleSeconds {
                    return enterAutoPause(at: now, dropPendingZero: true)
                }
            }
            return []

        case .autoPaused:
            if credible {
                if resumePedalSince == nil {
                    resumePedalSince = now
                }
                if let rSince = resumePedalSince, now.timeIntervalSince(rSince) >= Self.autoResumePedalSeconds {
                    return exitAutoPauseToRiding()
                }
            } else {
                resumePedalSince = nil
            }
            return []

        case .bikeFinishCountdown:
            // Sustained pedaling cancels a bike-triggered finish countdown (e.g. cooldown / second class).
            if credible {
                if resumePedalSince == nil {
                    resumePedalSince = now
                }
                if let rSince = resumePedalSince, now.timeIntervalSince(rSince) >= 2.0 {
                    return cancelBikeFinish(now: now)
                }
            } else {
                resumePedalSince = nil
            }
            return []

        case .inactive, .manualPaused:
            return []
        }
    }

    /// Periodic wall-clock tick (safe across wrist-down / AOD throttling).
    func tick(now: Date, isConnected: Bool, lastPacketAt: Date?) -> [RideAutoAction] {
        guard state != .inactive, state != .manualPaused else { return [] }

        switch state {
        case .unarmed:
            return []

        case .riding:
            if !isConnected {
                if disconnectedWhileRidingSince == nil {
                    disconnectedWhileRidingSince = now
                }
                if settings.autoEndMinutes > 0,
                   let discSince = disconnectedWhileRidingSince,
                   now.timeIntervalSince(discSince) >= TimeInterval(Self.disconnectSafetyMinutes * 60) {
                    state = .inactive
                    return [.finishAndSave(reason: .bikeDisconnected(minutes: Self.disconnectSafetyMinutes))]
                }
                return []
            }
            disconnectedWhileRidingSince = nil

            // Connected bike stopped sending notifications (some FTMS trainers stop notifying at 0 RPM).
            if settings.autoPauseEnabled,
               let lastPkt = lastPacketAt,
               now.timeIntervalSince(lastPkt) >= Self.telemetryStaleSeconds {
                if zeroSince == nil {
                    zeroSince = lastPkt.addingTimeInterval(Self.telemetryStaleSeconds)
                    isBufferingZeroSamples = true
                }
                if let zSince = zeroSince, now.timeIntervalSince(zSince) >= Self.autoPauseIdleSeconds {
                    return enterAutoPause(at: now, dropPendingZero: true)
                }
            }
            return []

        case .autoPaused(_, let endDeadline, let nudgeAt):
            var actions: [RideAutoAction] = []
            if let endDeadline, now >= endDeadline {
                let mins = max(1, settings.autoEndMinutes)
                state = .inactive
                isNudgeActive = false
                return [.finishAndSave(reason: .autoInactivity(minutes: mins))]
            }
            if let nudgeAt, now >= nudgeAt, !didFireNudgeHaptic {
                didFireNudgeHaptic = true
                isNudgeActive = true
                actions.append(.playNudgeHaptic)
            }
            return actions

        case .bikeFinishCountdown(let deadline, _, _):
            if now >= deadline {
                state = .inactive
                return [.finishAndSave(reason: .bikeFinished)]
            }
            return []

        case .inactive, .manualPaused:
            return []
        }
    }

    /// Handles a custom Grupetto `7A4C0003` ride-lifecycle notification or read.
    func handleBikeLifecycle(
        _ event: BikeRideLifecycleEvent,
        isInitialRead: Bool,
        now: Date
    ) -> [RideAutoAction] {
        guard state != .inactive else { return [] }

        // Baseline read when connecting/starting: record state without acting on stale finished events.
        if isInitialRead && baselineSequence == nil {
            baselineSequence = event.sequence
            lastSeenSequence = event.sequence
            if event.state == .active && event.rideId != 0 {
                trackedRideId = event.rideId
            }
            return []
        }

        // Ignore duplicate sequence numbers we already processed.
        if let lastSeq = lastSeenSequence, event.sequence == lastSeq {
            return []
        }
        lastSeenSequence = event.sequence

        switch event.state {
        case .idle:
            return []

        case .active:
            if event.rideId != 0 {
                trackedRideId = event.rideId
                ignoredFinishRideIds.remove(event.rideId)
            }
            // If we were paused because the bike paused, or in a countdown, resume cleanly.
            if pausedByBike, case .autoPaused = state {
                pausedByBike = false
                return exitAutoPauseToRiding()
            }
            return []

        case .paused:
            guard settings.followBikeFinish else { return [] }
            if state == .riding || state == .unarmed {
                pausedByBike = true
                return enterAutoPause(at: now, dropPendingZero: isBufferingZeroSamples)
            }
            return []

        case .finished, .discarded:
            guard settings.followBikeFinish else { return [] }
            // Ignore stale finish if we have already cancelled this ride ID, or if it belongs to a different known ride.
            if event.rideId != 0 && ignoredFinishRideIds.contains(event.rideId) {
                return []
            }
            if let tracked = trackedRideId, tracked != 0, event.rideId != 0, event.rideId != tracked {
                return []
            }
            // Never auto-delete on discard; both pause and ask/auto-save safely.
            return enterBikeFinishCountdown(
                now: now,
                source: .openRide,
                isDiscardedOnBike: event.state == .discarded
            )
        }
    }

    /// Handles standard Bluetooth SIG FTMS Machine Status (`0x2ADA`) notifications.
    func handleFTMSMachineStatus(_ event: FTMSMachineStatusEvent, now: Date) -> [RideAutoAction] {
        guard state != .inactive, settings.followBikeFinish else { return [] }
        switch event {
        case .stoppedByUser:
            // Only act on generic FTMS stop if we actually rode (or are already auto-paused).
            guard state == .riding || state.isAutoPaused else { return [] }
            return enterBikeFinishCountdown(now: now, source: .ftmsBike, isDiscardedOnBike: false)
        case .pausedByUser:
            guard state == .riding else { return [] }
            pausedByBike = true
            return enterAutoPause(at: now, dropPendingZero: isBufferingZeroSamples)
        case .startedOrResumed:
            if pausedByBike, case .autoPaused = state {
                pausedByBike = false
                return exitAutoPauseToRiding()
            }
            return []
        }
    }

    // MARK: - Helpers

    private func isCrediblePedaling(_ t: BikeTelemetry) -> Bool {
        if let rpm = t.cadenceRpm, rpm >= Self.credibleCadenceRpm { return true }
        if let watts = t.watts, watts >= Self.credibleWatts { return true }
        return false
    }

    /// Only fields the bike actually reported can verify a stop; missing fields never imply zero.
    private func isVerifiedZero(_ t: BikeTelemetry) -> Bool {
        switch (t.cadenceRpm, t.watts) {
        case let (rpm?, watts?): return rpm <= 0 && watts <= 0
        case let (rpm?, nil): return rpm <= 0
        case let (nil, watts?): return watts <= 0
        case (nil, nil): return false
        }
    }

    private func endDeadline(from pausedSince: Date) -> Date? {
        guard settings.autoEndMinutes > 0 else { return nil }
        return pausedSince.addingTimeInterval(TimeInterval(settings.autoEndMinutes * 60))
    }

    private func nudgeDate(from pausedSince: Date, endDeadline: Date?) -> Date? {
        guard let endDeadline else { return nil }
        let preferred = pausedSince.addingTimeInterval(Self.nudgeDelaySeconds)
        // If autoEndMinutes is shorter than nudgeDelaySeconds, nudge halfway.
        let latest = endDeadline.addingTimeInterval(-30.0)
        return min(preferred, latest)
    }

    private func enterAutoPause(at now: Date, dropPendingZero: Bool) -> [RideAutoAction] {
        zeroSince = nil
        resumePedalSince = nil
        isBufferingZeroSamples = false
        isNudgeActive = false
        didFireNudgeHaptic = false
        let end = endDeadline(from: now)
        let nudge = nudgeDate(from: now, endDeadline: end)
        state = .autoPaused(since: now, endDeadline: end, nudgeAt: nudge)
        return [.pauseSession(dropPendingZeroSamples: dropPendingZero)]
    }

    private func exitAutoPauseToRiding() -> [RideAutoAction] {
        zeroSince = nil
        resumePedalSince = nil
        isNudgeActive = false
        didFireNudgeHaptic = false
        isBufferingZeroSamples = false
        pausedByBike = false
        state = cumulativeActiveSeconds >= Self.armingRequiredSeconds ? .riding : .unarmed
        return [.resumeSession]
    }

    private func enterBikeFinishCountdown(
        now: Date,
        source: BikeFinishSource,
        isDiscardedOnBike: Bool
    ) -> [RideAutoAction] {
        let alreadyPaused: Bool
        switch state {
        case .autoPaused, .manualPaused, .bikeFinishCountdown:
            alreadyPaused = true
        default:
            alreadyPaused = false
        }
        let dropPending = isBufferingZeroSamples
        zeroSince = nil
        resumePedalSince = nil
        isBufferingZeroSamples = false
        isNudgeActive = false
        didFireNudgeHaptic = false
        let deadline = now.addingTimeInterval(Self.bikeFinishGraceSeconds)
        state = .bikeFinishCountdown(
            deadline: deadline,
            source: source,
            isDiscardedOnBike: isDiscardedOnBike
        )
        var actions: [RideAutoAction] = []
        if !alreadyPaused {
            actions.append(.pauseSession(dropPendingZeroSamples: dropPending))
        } else if dropPending {
            actions.append(.clearPendingZeroSamples)
        }
        actions.append(.playNudgeHaptic)
        return actions
    }
}
