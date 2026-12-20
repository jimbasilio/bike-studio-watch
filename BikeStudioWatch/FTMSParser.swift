import Foundation

struct BikeTelemetry {
    var speedKmh: Double = 0
    var cadenceRpm: Double = 0
    var resistance: Int = 0
    var watts: Double = 0
}

enum FTMSParser {
    /// Parses a Bluetooth SIG FTMS Indoor Bike Data (0x2AD2) payload.
    static func parseIndoorBikeData(_ data: Data) -> BikeTelemetry? {
        let bytes = [UInt8](data)
        guard bytes.count >= 2 else { return nil }

        let flags = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        var offset = 2
        var result = BikeTelemetry()

        func readUInt16() -> UInt16? {
            guard offset + 2 <= bytes.count else { return nil }
            let val = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
            offset += 2
            return val
        }

        func readSInt16() -> Int16? {
            guard let u = readUInt16() else { return nil }
            return Int16(bitPattern: u)
        }

        // Bit 0 (More Data) is inverted: 0 means Instantaneous Speed (uint16, 0.01 km/h) is present.
        if (flags & (1 << 0)) == 0 {
            if let rawSpeed = readUInt16() {
                result.speedKmh = Double(rawSpeed) / 100.0
            }
        }
        // Bit 1: Average Speed (uint16)
        if (flags & (1 << 1)) != 0 { _ = readUInt16() }
        // Bit 2: Instantaneous Cadence (uint16, 0.5 rpm)
        if (flags & (1 << 2)) != 0 {
            if let rawCadence = readUInt16() {
                result.cadenceRpm = Double(rawCadence) / 2.0
            }
        }
        // Bit 3: Average Cadence (uint16)
        if (flags & (1 << 3)) != 0 { _ = readUInt16() }
        // Bit 4: Total Distance (uint24)
        if (flags & (1 << 4)) != 0 { offset += 3 }
        // Bit 5: Resistance Level (sint16)
        if (flags & (1 << 5)) != 0 {
            if let rawRes = readSInt16() {
                result.resistance = Int(rawRes)
            }
        }
        // Bit 6: Instantaneous Power (sint16, watts)
        if (flags & (1 << 6)) != 0 {
            if let rawPower = readSInt16() {
                result.watts = max(0, Double(rawPower))
            }
        }
        return result
    }

    /// Parses standard Cycling Power Measurement (0x2A63) instantaneous watts as a fallback.
    static func parseCyclingPowerWatts(_ data: Data) -> Double? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { return nil }
        let raw = Int16(bitPattern: UInt16(bytes[2]) | (UInt16(bytes[3]) << 8))
        return max(0, Double(raw))
    }
}
