import Foundation

func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    precondition(actual == expected, "FAIL [\(label)]: expected \(expected), got \(actual)")
}

func makeTelemetry(cadence: Double?, watts: Double?, at date: Date) -> BikeTelemetry {
    BikeTelemetry(
        speedKmh: (cadence ?? 0) > 0 ? 30.0 : 0.0,
        cadenceRpm: cadence,
        resistance: 40,
        watts: watts,
        receivedAt: date
    )
}

func runRideAutoStateEngineTests() {
    let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    // 1. Arming + Auto-Pause (15s) + Auto-Resume (2.5s hysteresis) + Zero-sample flush/drop
    do {
        let engine = RideAutoStateEngine(settings: RideAutoSettings(autoPauseEnabled: true, autoEndMinutes: 5, followBikeFinish: true))
        engine.startWorkout(at: t0)
        assertEqual(engine.state, .unarmed, "starts unarmed")

        // 20s of 0/0 before riding must NOT auto-pause
        for sec in 1...20 {
            let actions = engine.handleTelemetry(makeTelemetry(cadence: 0, watts: 0, at: t0.addingTimeInterval(Double(sec))), now: t0.addingTimeInterval(Double(sec)))
            assertEqual(actions, [], "unarmed zero sec \(sec)")
        }
        assertEqual(engine.state, .unarmed, "still unarmed")

        // 10s of credible pedaling arms the detector
        for sec in 21...31 {
            _ = engine.handleTelemetry(makeTelemetry(cadence: 80, watts: 150, at: t0.addingTimeInterval(Double(sec))), now: t0.addingTimeInterval(Double(sec)))
        }
        assertEqual(engine.state, .riding, "armed into riding")

        // 10s of zero buffers samples, then resumes -> flushes buffered samples without pausing
        for sec in 32...41 {
            let actions = engine.handleTelemetry(makeTelemetry(cadence: 0, watts: 0, at: t0.addingTimeInterval(Double(sec))), now: t0.addingTimeInterval(Double(sec)))
            assertEqual(actions, [], "pre-pause zero sec \(sec)")
            assertEqual(engine.isBufferingZeroSamples, true, "buffering zero samples")
        }
        let resumeFlush = engine.handleTelemetry(makeTelemetry(cadence: 75, watts: 140, at: t0.addingTimeInterval(42)), now: t0.addingTimeInterval(42))
        assertEqual(resumeFlush, [.flushPendingZeroSamples], "flush buffered samples when pedaling resumes early")
        assertEqual(engine.isBufferingZeroSamples, false, "stopped buffering")

        // 15s of verified zero triggers auto-pause & drops zero tail
        var pauseActions: [RideAutoAction] = []
        for sec in 43...58 {
            pauseActions = engine.handleTelemetry(makeTelemetry(cadence: 0, watts: 0, at: t0.addingTimeInterval(Double(sec))), now: t0.addingTimeInterval(Double(sec)))
        }
        assertEqual(pauseActions, [.pauseSession(dropPendingZeroSamples: true)], "auto-pause at 15s")
        assertEqual(engine.state.isAutoPaused, true, "state is autoPaused")

        // Accidental crank bump (10 RPM) does not resume
        let bumpActions = engine.handleTelemetry(makeTelemetry(cadence: 10, watts: 5, at: t0.addingTimeInterval(65)), now: t0.addingTimeInterval(65))
        assertEqual(bumpActions, [], "crank bump ignored")
        assertEqual(engine.state.isAutoPaused, true, "still autoPaused")

        // Sustained 2.5s pedaling auto-resumes
        assertEqual(engine.handleTelemetry(makeTelemetry(cadence: 60, watts: 110, at: t0.addingTimeInterval(70)), now: t0.addingTimeInterval(70)), [], "resume pedal start")
        assertEqual(engine.handleTelemetry(makeTelemetry(cadence: 62, watts: 115, at: t0.addingTimeInterval(72.6)), now: t0.addingTimeInterval(72.6)), [.resumeSession], "auto-resume after 2.5s")
        assertEqual(engine.state, .riding, "back to riding")
    }

    // 2. Nudge at 3m + Auto-End at 5m even after BLE disconnects while paused
    do {
        let engine = RideAutoStateEngine(settings: RideAutoSettings(autoPauseEnabled: true, autoEndMinutes: 5, followBikeFinish: true))
        engine.startWorkout(at: t0)
        for sec in 1...11 {
            _ = engine.handleTelemetry(makeTelemetry(cadence: 85, watts: 180, at: t0.addingTimeInterval(Double(sec))), now: t0.addingTimeInterval(Double(sec)))
        }
        // Trigger auto-pause at t0 + 27s
        for sec in 12...27 {
            _ = engine.handleTelemetry(makeTelemetry(cadence: 0, watts: 0, at: t0.addingTimeInterval(Double(sec))), now: t0.addingTimeInterval(Double(sec)))
        }
        assertEqual(engine.state.isAutoPaused, true, "paused")

        // Rider walks away -> BLE disconnects! Nudge fires at +180s, Auto-End fires at +300s
        let beforeNudge = engine.tick(now: t0.addingTimeInterval(27 + 179), isConnected: false, lastPacketAt: t0.addingTimeInterval(27))
        assertEqual(beforeNudge, [], "no nudge yet")
        let atNudge = engine.tick(now: t0.addingTimeInterval(27 + 180), isConnected: false, lastPacketAt: t0.addingTimeInterval(27))
        assertEqual(atNudge, [.playNudgeHaptic], "nudge at 3m")
        assertEqual(engine.isNudgeActive, true, "nudge active")

        let atEnd = engine.tick(now: t0.addingTimeInterval(27 + 300), isConnected: false, lastPacketAt: t0.addingTimeInterval(27))
        assertEqual(atEnd, [.finishAndSave(reason: .autoInactivity(minutes: 5))], "auto-end at 5m")
    }

    // 3. Manual Pause & "Keep Paused" never auto-resume or auto-end
    do {
        let engine = RideAutoStateEngine(settings: RideAutoSettings(autoPauseEnabled: true, autoEndMinutes: 5, followBikeFinish: true))
        engine.startWorkout(at: t0)
        for sec in 1...11 {
            _ = engine.handleTelemetry(makeTelemetry(cadence: 85, watts: 180, at: t0.addingTimeInterval(Double(sec))), now: t0.addingTimeInterval(Double(sec)))
        }
        engine.userDidPause()
        assertEqual(engine.state, .manualPaused, "manualPaused")
        assertEqual(engine.tick(now: t0.addingTimeInterval(3600), isConnected: true, lastPacketAt: t0.addingTimeInterval(11)), [], "never auto-ends manual pause")
        assertEqual(engine.handleTelemetry(makeTelemetry(cadence: 90, watts: 200, at: t0.addingTimeInterval(3601)), now: t0.addingTimeInterval(3601)), [], "never auto-resumes manual pause")
    }

    // 4. Phase 2: Stale retained FINISHED ignored; live ACTIVE -> FINISHED triggers 15s countdown & auto-save
    do {
        let engine = RideAutoStateEngine(settings: RideAutoSettings(autoPauseEnabled: true, autoEndMinutes: 5, followBikeFinish: true))
        let staleFinish = BikeRideLifecycleEvent(version: 1, state: .finished, rideId: 99, sequence: 4)
        engine.startWorkout(at: t0, initialLifecycle: staleFinish)
        assertEqual(engine.state, .unarmed, "stale finish at start ignored")

        // Duplicate initial read also ignored
        let dupRead = engine.handleBikeLifecycle(staleFinish, isInitialRead: true, now: t0.addingTimeInterval(1))
        assertEqual(dupRead, [], "duplicate stale read ignored")

        // New ride starts in OpenRide
        let activeEvt = BikeRideLifecycleEvent(version: 1, state: .active, rideId: 100, sequence: 5)
        assertEqual(engine.handleBikeLifecycle(activeEvt, isInitialRead: false, now: t0.addingTimeInterval(2)), [], "binds rideId 100")

        // OpenRide finishes ride 100 (even if delivered via reconnect read!)
        let finishEvt = BikeRideLifecycleEvent(version: 1, state: .finished, rideId: 100, sequence: 6)
        let finishActions = engine.handleBikeLifecycle(finishEvt, isInitialRead: true, now: t0.addingTimeInterval(100))
        assertEqual(finishActions, [.pauseSession(dropPendingZeroSamples: false), .playNudgeHaptic], "immediate pause + haptic on bike finish")
        assertEqual(engine.state.isBikeFinishCountdown, true, "entered countdown")

        // Spin-down / post-ride pedaling during countdown must NOT cancel an explicit bike finish
        for sec in 101...114 {
            let pedalActions = engine.handleTelemetry(
                makeTelemetry(cadence: 65, watts: 110, at: t0.addingTimeInterval(Double(sec))),
                now: t0.addingTimeInterval(Double(sec))
            )
            assertEqual(pedalActions, [], "pedaling sec \(sec) must not cancel bike finish")
            assertEqual(engine.state.isBikeFinishCountdown, true, "still in bike finish countdown at sec \(sec)")
        }

        // Countdown completes after 15s
        assertEqual(engine.tick(now: t0.addingTimeInterval(114), isConnected: true, lastPacketAt: t0.addingTimeInterval(114)), [], "not finished at 14s")
        assertEqual(engine.tick(now: t0.addingTimeInterval(115), isConnected: true, lastPacketAt: t0.addingTimeInterval(114)), [.finishAndSave(reason: .bikeFinished)], "auto-saved at 15s")
    }

    // 5. Explicit "Keep Riding" cancels bike-finish countdown and ignores duplicate finish for same ride
    do {
        let engine = RideAutoStateEngine(settings: RideAutoSettings(autoPauseEnabled: true, autoEndMinutes: 5, followBikeFinish: true))
        engine.startWorkout(at: t0)
        for sec in 1...11 {
            _ = engine.handleTelemetry(makeTelemetry(cadence: 80, watts: 150, at: t0.addingTimeInterval(Double(sec))), now: t0.addingTimeInterval(Double(sec)))
        }
        // Even if ACTIVE was missed, FINISHED still records rideId so Keep Riding ignores duplicates
        _ = engine.handleBikeLifecycle(BikeRideLifecycleEvent(version: 1, state: .finished, rideId: 200, sequence: 2), isInitialRead: false, now: t0.addingTimeInterval(20))
        assertEqual(engine.state.isBikeFinishCountdown, true, "countdown active")

        // Spin-down pedaling stays in countdown
        assertEqual(engine.handleTelemetry(makeTelemetry(cadence: 70, watts: 120, at: t0.addingTimeInterval(22)), now: t0.addingTimeInterval(22)), [], "spin-down does not cancel")
        assertEqual(engine.handleTelemetry(makeTelemetry(cadence: 72, watts: 125, at: t0.addingTimeInterval(25)), now: t0.addingTimeInterval(25)), [], "continued pedaling does not cancel")
        assertEqual(engine.state.isBikeFinishCountdown, true, "still in countdown until explicit Keep Riding")

        // Rider explicitly taps "Keep Riding" -> cancels cleanly
        let cancelActions = engine.cancelBikeFinish(now: t0.addingTimeInterval(26))
        assertEqual(cancelActions, [.resumeSession], "Keep Riding canceled bike finish")
        assertEqual(engine.state, .riding, "resumed riding")

        // Re-reading same rideId finish (even with higher seq) stays ignored
        let reFinish = engine.handleBikeLifecycle(BikeRideLifecycleEvent(version: 1, state: .finished, rideId: 200, sequence: 3), isInitialRead: false, now: t0.addingTimeInterval(27))
        assertEqual(reFinish, [], "ignored cancelled rideId finish")
    }

    // 6. Missing cadence & power flags must never trigger false auto-pause
    do {
        let engine = RideAutoStateEngine(settings: RideAutoSettings(autoPauseEnabled: true, autoEndMinutes: 5, followBikeFinish: true))
        engine.startWorkout(at: t0)
        for sec in 1...11 {
            _ = engine.handleTelemetry(makeTelemetry(cadence: 80, watts: 150, at: t0.addingTimeInterval(Double(sec))), now: t0.addingTimeInterval(Double(sec)))
        }
        for sec in 12...40 {
            let actions = engine.handleTelemetry(makeTelemetry(cadence: nil, watts: nil, at: t0.addingTimeInterval(Double(sec))), now: t0.addingTimeInterval(Double(sec)))
            assertEqual(actions, [], "missing fields never trigger auto-pause")
        }
        assertEqual(engine.state, .riding, "still riding despite missing fields")
    }

    print("RideAutoStateEngineTests: all assertions passed")
}

runRideAutoStateEngineTests()
