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

    let parsed = FTMSParser.parseIndoorBikeData(Data(bytes))!
    assertEqual(parsed.speedKmh, 32.18, "speedKmh")
    assertEqual(parsed.cadenceRpm, 85.0, "cadenceRpm")
    assertEqual(parsed.resistance, 45, "resistance")
    assertEqual(parsed.watts, 182.0, "watts")

    // Cycling Power 0x2A63 fallback (flags=0x0000, power=215W)
    let cpBytes: [UInt8] = [0x00, 0x00, 215, 0x00]
    assertEqual(FTMSParser.parseCyclingPowerWatts(Data(cpBytes)), 215.0, "cpWatts")

    // Truncated packet returns nil
    assertEqual(FTMSParser.parseIndoorBikeData(Data([0x00])) == nil, true, "truncated")

    print("FTMSParserTests: all assertions passed")
}

runFTMSParserTests()
