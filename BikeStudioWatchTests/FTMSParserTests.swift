import Foundation

// Quick standalone verification runnable via `swift` on macOS without a Watch simulator.
func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    precondition(actual == expected, "FAIL [\(label)]: expected \(expected), got \(actual)")
}

func runFTMSParserTests() {
    // Matches Grupetto FitnessMachineData.encode(cadence=85, power=182, speed=20 mph -> 32.18 km/h, resistance=45)
    // flags = InstantaneousCadence(1<<2) | ResistanceLevel(1<<5) | InstantaneousPower(1<<6) = 0x0064
    let flags: UInt16 = 0x0064
    let speedRaw: UInt16 = 3218   // 32.18 km/h
    let cadenceRaw: UInt16 = 170  // 85.0 rpm
    let resistanceRaw: Int16 = 45
    let powerRaw: Int16 = 182

    var bytes: [UInt8] = []
    func append16(_ v: UInt16) { bytes.append(UInt8(v & 0xFF)); bytes.append(UInt8(v >> 8)) }
    append16(flags)
    append16(speedRaw)
    append16(cadenceRaw)
    append16(UInt16(bitPattern: resistanceRaw))
    append16(UInt16(bitPattern: powerRaw))

    let now = Date(timeIntervalSince1970: 1_700_000_000)
    let parsed = FTMSParser.parseIndoorBikeData(Data(bytes), receivedAt: now)!
    assertEqual(parsed.speedKmh, 32.18, "speedKmh")
    assertEqual(parsed.cadenceRpm, 85.0, "cadenceRpm")
    assertEqual(parsed.resistance, 45, "resistance")
    assertEqual(parsed.watts, 182.0, "watts")
    assertEqual(parsed.hasSpeed, true, "hasSpeed")
    assertEqual(parsed.hasCadence, true, "hasCadence")
    assertEqual(parsed.hasResistance, true, "hasResistance")
    assertEqual(parsed.hasWatts, true, "hasWatts")
    assertEqual(parsed.receivedAt, now, "receivedAt")

    // Missing cadence & power flags must report hasCadence=false, hasWatts=false (not measured 0)
    let speedOnlyFlags: UInt16 = 0x0000
    var speedOnlyBytes: [UInt8] = []
    speedOnlyBytes.append(UInt8(speedOnlyFlags & 0xFF))
    speedOnlyBytes.append(UInt8(speedOnlyFlags >> 8))
    speedOnlyBytes.append(UInt8(speedRaw & 0xFF))
    speedOnlyBytes.append(UInt8(speedRaw >> 8))
    let speedOnly = FTMSParser.parseIndoorBikeData(Data(speedOnlyBytes), receivedAt: now)!
    assertEqual(speedOnly.hasSpeed, true, "speedOnly.hasSpeed")
    assertEqual(speedOnly.hasCadence, false, "speedOnly.hasCadence")
    assertEqual(speedOnly.hasWatts, false, "speedOnly.hasWatts")

    // Cycling Power 0x2A63 fallback (flags=0x0000, power=215W)
    let cpBytes: [UInt8] = [0x00, 0x00, 215, 0x00]
    assertEqual(FTMSParser.parseCyclingPowerWatts(Data(cpBytes)), 215.0, "cpWatts")

    // Truncated packet returns nil
    assertEqual(FTMSParser.parseIndoorBikeData(Data([0x00])) == nil, true, "truncated")

    // FTMS Machine Status 0x2ADA
    assertEqual(FTMSParser.parseMachineStatus(Data([0x02, 0x01])), .stoppedByUser, "ftmsStop")
    assertEqual(FTMSParser.parseMachineStatus(Data([0x02, 0x02])), .pausedByUser, "ftmsPause")
    assertEqual(FTMSParser.parseMachineStatus(Data([0x04])), .startedOrResumed, "ftmsResume")
    assertEqual(FTMSParser.parseMachineStatus(Data([0x02])), nil, "ftmsTruncatedStop")

    // Custom Ride Lifecycle 7A4C0003: version=1, state=finished(3), rideId=0x12345678, seq=42
    let lifecycleBytes: [UInt8] = [0x01, 0x03, 0x78, 0x56, 0x34, 0x12, 0x2A, 0x00]
    let lifecycle = FTMSParser.parseRideLifecycle(Data(lifecycleBytes))!
    assertEqual(lifecycle.version, 1, "lifecycle.version")
    assertEqual(lifecycle.state, .finished, "lifecycle.state")
    assertEqual(lifecycle.rideId, 0x1234_5678, "lifecycle.rideId")
    assertEqual(lifecycle.sequence, 42, "lifecycle.sequence")
    assertEqual(FTMSParser.parseRideLifecycle(Data([0x02, 0x03, 0, 0, 0, 0, 1, 0])), nil, "lifecycleBadVersion")
    assertEqual(FTMSParser.parseRideLifecycle(Data([0x01, 0x03, 0, 0])), nil, "lifecycleShort")

    print("FTMSParserTests: all assertions passed")
}

runFTMSParserTests()
