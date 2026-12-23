import Foundation

func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    precondition(actual == expected, "FAIL [\(label)]: expected \(expected), got \(actual)")
}

func assertClose(_ actual: Double?, _ expected: Double, _ label: String, accuracy: Double = 0.0001) {
    guard let actual else { preconditionFailure("FAIL [\(label)]: expected \(expected), got nil") }
    precondition(abs(actual - expected) <= accuracy, "FAIL [\(label)]: expected \(expected), got \(actual)")
}

func runRollingPowerWindowTests() {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // 1. Timestamp-based 3 s window (not "last 3 packets"), with expiry.
    do {
        var window = RollingPowerWindow()
        assertEqual(window.average(now: t0), nil, "empty window is nil")
        window.add(watts: 100, source: .ftms, at: t0)
        window.add(watts: 200, source: .ftms, at: t0.addingTimeInterval(1))
        window.add(watts: 300, source: .ftms, at: t0.addingTimeInterval(2))
        assertClose(window.average(now: t0.addingTimeInterval(2)), 200, "mean of 3 fresh samples")
        // At t0+3.5 the t0 sample is older than 3 s and expires.
        assertClose(window.average(now: t0.addingTimeInterval(3.5)), 250, "t0 sample expired")
        // At t0+5.1 every sample is older than 3 s: no fresh power, not a fake 0.
        assertEqual(window.average(now: t0.addingTimeInterval(5.1)), nil, "all samples expired -> nil")
    }

    // 2. A fast bike (4 Hz) contributes every packet in the last 3 s, not just 3 packets.
    do {
        var window = RollingPowerWindow()
        for i in 0..<12 {
            window.add(watts: i < 8 ? 100 : 300, source: .ftms, at: t0.addingTimeInterval(Double(i) * 0.25))
        }
        // now = t0+2.75: window (t0-0.25, t0+2.75] holds all 12 samples: (8*100 + 4*300)/12
        assertClose(window.average(now: t0.addingTimeInterval(2.75)), 2000.0 / 12.0, "4 Hz uses all samples in 3 s")
    }

    // 3. FTMS preferred over Cycling Power without double-counting the same strokes.
    do {
        var window = RollingPowerWindow()
        for i in 0..<3 {
            let at = t0.addingTimeInterval(Double(i))
            window.add(watts: 200, source: .ftms, at: at)
            window.add(watts: 260, source: .cyclingPower, at: at.addingTimeInterval(0.1))
        }
        assertClose(window.average(now: t0.addingTimeInterval(2.2)), 200, "CP ignored while FTMS power flows")
        assertEqual(window.samples.count, 3, "no CP duplicates stored")
        assertEqual(window.samples.allSatisfy { $0.source == .ftms }, true, "only FTMS samples kept")
    }

    // 4. CP first, then FTMS arrives: CP samples are dropped so the two never mix.
    do {
        var window = RollingPowerWindow()
        window.add(watts: 150, source: .cyclingPower, at: t0)
        window.add(watts: 150, source: .cyclingPower, at: t0.addingTimeInterval(1))
        window.add(watts: 240, source: .ftms, at: t0.addingTimeInterval(1.5))
        assertClose(window.average(now: t0.addingTimeInterval(1.5)), 240, "FTMS takes over from CP")
    }

    // 5. Falls back to Cycling Power when FTMS has no power (or stops reporting it).
    do {
        var window = RollingPowerWindow()
        window.add(watts: 180, source: .cyclingPower, at: t0)
        window.add(watts: 220, source: .cyclingPower, at: t0.addingTimeInterval(1))
        assertClose(window.average(now: t0.addingTimeInterval(1)), 200, "CP-only device")

        var switching = RollingPowerWindow()
        switching.add(watts: 300, source: .ftms, at: t0)
        switching.add(watts: 999, source: .cyclingPower, at: t0.addingTimeInterval(1)) // ignored (FTMS fresh)
        switching.add(watts: 120, source: .cyclingPower, at: t0.addingTimeInterval(4)) // FTMS stale -> accepted
        switching.add(watts: 140, source: .cyclingPower, at: t0.addingTimeInterval(5))
        assertClose(switching.average(now: t0.addingTimeInterval(5)), 130, "falls back to CP after FTMS power stops")
    }

    // 6. Genuine 0 W is a real value inside the window.
    do {
        var window = RollingPowerWindow()
        window.add(watts: 0, source: .ftms, at: t0)
        assertClose(window.average(now: t0), 0, "genuine 0 W averaged as 0")
    }

    print("RollingPowerWindowTests: all assertions passed")
}

func runLiveTelemetryStoreTests() {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // 1. Per-field merge: FTMS without power + CP power; omitted fields are not zeroed.
    do {
        var store = LiveTelemetryStore()
        store.ingestFTMS(BikeTelemetry(speedKmh: 30, cadenceRpm: 85, resistance: 40, watts: nil), at: t0)
        var snap = store.snapshot(now: t0)
        assertEqual(snap.watts, nil, "no power reported yet -> nil, not 0")
        assertEqual(snap.cadenceRpm, 85, "cadence present")

        store.ingestCyclingPower(watts: 175, at: t0.addingTimeInterval(0.5))
        snap = store.snapshot(now: t0.addingTimeInterval(0.5))
        assertEqual(snap.watts, 175, "CP fills power")
        assertEqual(snap.cadenceRpm, 85, "CP packet doesn't erase FTMS cadence")
        assertEqual(snap.resistance, 40, "CP packet doesn't erase FTMS resistance")

        // A later FTMS packet that omits resistance keeps the previous (still fresh) value.
        store.ingestFTMS(BikeTelemetry(speedKmh: 31, cadenceRpm: 88, resistance: nil, watts: 190), at: t0.addingTimeInterval(1))
        snap = store.snapshot(now: t0.addingTimeInterval(1))
        assertEqual(snap.watts, 190, "FTMS watts preferred over CP")
        assertEqual(snap.resistance, 40, "omitted field keeps last fresh value")
    }

    // 2. Freshness: stale fields read back nil (shown as —), never as 0.
    do {
        var store = LiveTelemetryStore(staleAfterSeconds: 5)
        store.ingestFTMS(BikeTelemetry(speedKmh: 30, cadenceRpm: 85, resistance: 40, watts: 200), at: t0)
        assertEqual(store.snapshot(now: t0.addingTimeInterval(5)).cadenceRpm, 85, "fresh at the boundary")
        let stale = store.snapshot(now: t0.addingTimeInterval(5.5))
        assertEqual(stale.cadenceRpm, nil, "stale cadence -> nil")
        assertEqual(stale.watts, nil, "stale watts -> nil")
        assertEqual(stale.resistance, nil, "stale resistance -> nil")
        assertEqual(stale.hasAnyField, false, "nothing fresh")
        assertEqual(store.rollingPower(now: t0.addingTimeInterval(5.5)), nil, "stale rolling power -> nil")
    }

    // 3. Genuine zero from a supported, fresh field stays 0.
    do {
        var store = LiveTelemetryStore()
        store.ingestFTMS(BikeTelemetry(speedKmh: 0, cadenceRpm: 0, resistance: 0, watts: 0), at: t0)
        let snap = store.snapshot(now: t0.addingTimeInterval(1))
        assertEqual(snap.watts, 0, "genuine 0 W")
        assertEqual(snap.cadenceRpm, 0, "genuine 0 RPM")
        assertEqual(snap.resistance, 0, "genuine 0 RES")
    }

    // 4. Strip layout settles once per connection and survives a mid-ride reconnect.
    do {
        let settle = LiveTelemetryStore.layoutSettleSeconds

        var full = LiveTelemetryStore()
        full.ingestFTMS(BikeTelemetry(speedKmh: 30, cadenceRpm: 80, resistance: 40, watts: 150), at: t0)
        assertEqual(full.stripLayout, .full, "full first packet settles immediately (RPM · W · RES)")

        var noRes = LiveTelemetryStore()
        noRes.ingestFTMS(BikeTelemetry(speedKmh: 30, cadenceRpm: 80, resistance: nil, watts: 150), at: t0)
        assertEqual(noRes.stripLayout, nil, "partial first packet waits for the settle window")
        noRes.settleLayoutIfDue(now: t0.addingTimeInterval(settle))
        assertEqual(noRes.stripLayout, .noResistance, "no resistance -> RPM · W")
        // A later packet with resistance must not shift a settled layout mid-ride.
        noRes.ingestFTMS(BikeTelemetry(speedKmh: 30, cadenceRpm: 80, resistance: 12, watts: 150), at: t0.addingTimeInterval(settle + 1))
        assertEqual(noRes.stripLayout, .noResistance, "late resistance never adds RES once settled")

        var cadenceOnly = LiveTelemetryStore()
        cadenceOnly.ingestFTMS(BikeTelemetry(speedKmh: 30, cadenceRpm: 80, resistance: 40, watts: nil), at: t0)
        assertEqual(cadenceOnly.stripLayout, nil, "cadence+resistance first packet waits")
        cadenceOnly.settleLayoutIfDue(now: t0.addingTimeInterval(settle - 0.1))
        assertEqual(cadenceOnly.stripLayout, nil, "still inside the settle window")
        cadenceOnly.settleLayoutIfDue(now: t0.addingTimeInterval(settle))
        assertEqual(cadenceOnly.stripLayout, .cadenceOnly(hasResistance: true), "cadence+resistance without watts")

        var powerOnly = LiveTelemetryStore()
        powerOnly.ingestCyclingPower(watts: 120, at: t0)
        assertEqual(powerOnly.stripLayout, nil, "CP-only waits before settling")
        powerOnly.settleLayoutIfDue(now: t0.addingTimeInterval(settle))
        assertEqual(powerOnly.stripLayout, .powerOnly, "CP-only -> centered W")

        powerOnly.reset(keepLayout: true)
        assertEqual(powerOnly.stripLayout, .powerOnly, "mid-ride reconnect keeps layout")
        assertEqual(powerOnly.snapshot(now: t0).hasAnyField, false, "reset clears measurements")
        powerOnly.reset(keepLayout: false)
        assertEqual(powerOnly.stripLayout, nil, "new connection re-settles")
    }

    // 5. Split FTMS (More Data): cadence+resistance first, watts in a later packet within the window.
    do {
        var store = LiveTelemetryStore()
        store.ingestFTMS(BikeTelemetry(speedKmh: 30, cadenceRpm: 80, resistance: 40, watts: nil), at: t0)
        assertEqual(store.stripLayout, nil, "first split packet does not lock the layout")
        store.ingestFTMS(BikeTelemetry(speedKmh: nil, cadenceRpm: nil, resistance: nil, watts: 160), at: t0.addingTimeInterval(0.25))
        assertEqual(store.stripLayout, .full, "split FTMS settles to the full strip")
    }

    // 6. FTMS cadence only, power only on Cycling Power within the window -> W included.
    do {
        var store = LiveTelemetryStore()
        store.ingestFTMS(BikeTelemetry(speedKmh: 30, cadenceRpm: 80, resistance: nil, watts: nil), at: t0)
        assertEqual(store.stripLayout, nil, "cadence-only FTMS waits for Cycling Power")
        store.ingestCyclingPower(watts: 175, at: t0.addingTimeInterval(1))
        store.settleLayoutIfDue(now: t0.addingTimeInterval(LiveTelemetryStore.layoutSettleSeconds))
        assertEqual(store.stripLayout, .noResistance, "FTMS cadence + CP power -> RPM · W")
    }

    // 7. Settled without power, then power arrives: W is added (grow-only), RES stays as settled.
    do {
        var withRes = LiveTelemetryStore()
        withRes.ingestFTMS(BikeTelemetry(speedKmh: 30, cadenceRpm: 80, resistance: 40, watts: nil), at: t0)
        withRes.settleLayoutIfDue(now: t0.addingTimeInterval(LiveTelemetryStore.layoutSettleSeconds))
        assertEqual(withRes.stripLayout, .cadenceOnly(hasResistance: true), "settled without power")
        withRes.ingestCyclingPower(watts: 200, at: t0.addingTimeInterval(10))
        assertEqual(withRes.stripLayout, .full, "late CP power adds W")

        var noRes = LiveTelemetryStore()
        noRes.ingestFTMS(BikeTelemetry(speedKmh: 30, cadenceRpm: 80, resistance: nil, watts: nil), at: t0)
        noRes.settleLayoutIfDue(now: t0.addingTimeInterval(LiveTelemetryStore.layoutSettleSeconds))
        assertEqual(noRes.stripLayout, .cadenceOnly(hasResistance: false), "settled cadence only")
        noRes.ingestFTMS(BikeTelemetry(speedKmh: 30, cadenceRpm: 80, resistance: 25, watts: 180), at: t0.addingTimeInterval(10))
        assertEqual(noRes.stripLayout, .noResistance, "late FTMS power adds W but never RES")
    }

    print("LiveTelemetryStoreTests: all assertions passed")
}

func runRideLinkMonitorTests() {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // Sustained loss warns exactly once; recovery only after valid telemetry (not just reconnect).
    do {
        var monitor = RideLinkMonitor(graceSeconds: 5)
        assertEqual(monitor.tick(isConnected: true, isPaused: false, now: t0), .none, "connected")
        assertEqual(monitor.tick(isConnected: false, isPaused: false, now: t0.addingTimeInterval(1)), .none, "loss starts")
        assertEqual(monitor.tick(isConnected: false, isPaused: false, now: t0.addingTimeInterval(5.9)), .none, "within grace")
        assertEqual(monitor.tick(isConnected: false, isPaused: false, now: t0.addingTimeInterval(6)), .lost, "sustained loss")
        assertEqual(monitor.tick(isConnected: false, isPaused: false, now: t0.addingTimeInterval(20)), .none, "warns only once")
        assertEqual(monitor.tick(isConnected: true, isPaused: false, now: t0.addingTimeInterval(21)), .none, "reconnect alone isn't recovery")
        assertEqual(monitor.isLinkLost, true, "still lost until telemetry")
        assertEqual(monitor.didReceiveValidTelemetry(), .recovered, "recovered on valid telemetry")
        assertEqual(monitor.didReceiveValidTelemetry(), .none, "recovery cue only once")
    }

    // Brief blips never alert.
    do {
        var monitor = RideLinkMonitor(graceSeconds: 5)
        _ = monitor.tick(isConnected: false, isPaused: false, now: t0)
        _ = monitor.tick(isConnected: true, isPaused: false, now: t0.addingTimeInterval(3))
        assertEqual(monitor.tick(isConnected: false, isPaused: false, now: t0.addingTimeInterval(4)), .none, "new blip restarts grace")
        assertEqual(monitor.tick(isConnected: false, isPaused: false, now: t0.addingTimeInterval(8)), .none, "still within new grace")
        assertEqual(monitor.didReceiveValidTelemetry(), .none, "no recovery cue without a warning")
    }

    // While paused, a disconnect (bike asleep) doesn't buzz.
    do {
        var monitor = RideLinkMonitor(graceSeconds: 5)
        _ = monitor.tick(isConnected: false, isPaused: true, now: t0)
        assertEqual(monitor.tick(isConnected: false, isPaused: true, now: t0.addingTimeInterval(60)), .none, "no warning while paused")
    }

    print("RideLinkMonitorTests: all assertions passed")
}

runRollingPowerWindowTests()
runLiveTelemetryStoreTests()
runRideLinkMonitorTests()
