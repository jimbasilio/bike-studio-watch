import Foundation

/// One parsed telemetry packet (or a merged fresh snapshot of several packets).
///
/// Every field is optional: `nil` means the bike did not report it (flag omitted,
/// unsupported, still waiting, or stale), which the UI renders as `—` and HealthKit
/// never receives. A genuine reported `0` stays `0`.
struct BikeTelemetry: Equatable {
    var speedKmh: Double? = nil
    var cadenceRpm: Double? = nil
    var resistance: Int? = nil
    var watts: Double? = nil
    var receivedAt: Date? = nil

    var hasSpeed: Bool { speedKmh != nil }
    var hasCadence: Bool { cadenceRpm != nil }
    var hasResistance: Bool { resistance != nil }
    var hasWatts: Bool { watts != nil }

    /// True when at least one measurement field is present.
    var hasAnyField: Bool { hasSpeed || hasCadence || hasResistance || hasWatts }
}

/// Standard Bluetooth SIG FTMS Fitness Machine Status (0x2ADA) events relevant to ride lifecycle.
enum FTMSMachineStatusEvent: Equatable {
    case stoppedByUser
    case pausedByUser
    case startedOrResumed
}

/// Custom Grupetto Ride Lifecycle state carried on characteristic `7A4C0003-8C3D-4E5B-9F12-3A6B7C8D9E0F`.
enum BikeRideLifecycleState: UInt8, Equatable {
    case idle = 0
    case active = 1
    case paused = 2
    case finished = 3
    case discarded = 4
}

struct BikeRideLifecycleEvent: Equatable {
    let version: UInt8
    let state: BikeRideLifecycleState
    let rideId: UInt32
    let sequence: UInt16
}

enum FTMSParser {
    static let rideLifecycleProtocolVersion: UInt8 = 1

    /// Parses a Bluetooth SIG FTMS Indoor Bike Data (0x2AD2) payload.
    static func parseIndoorBikeData(_ data: Data, receivedAt: Date? = Date()) -> BikeTelemetry? {
        let bytes = [UInt8](data)
        guard bytes.count >= 2 else { return nil }

        let flags = UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)
        var offset = 2
        var result = BikeTelemetry(receivedAt: receivedAt)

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
    /// Instantaneous Power (sint16) is mandatory in this characteristic, so a reported `0` is genuine.
    static func parseCyclingPowerWatts(_ data: Data) -> Double? {
        let bytes = [UInt8](data)
        guard bytes.count >= 4 else { return nil }
        let raw = Int16(bitPattern: UInt16(bytes[2]) | (UInt16(bytes[3]) << 8))
        return max(0, Double(raw))
    }

    /// Parses Bluetooth SIG FTMS Fitness Machine Status (0x2ADA).
    /// - 0x02 0x01: Stopped by the User
    /// - 0x02 0x02: Paused by the User
    /// - 0x04: Started or Resumed by the User
    static func parseMachineStatus(_ data: Data) -> FTMSMachineStatusEvent? {
        let bytes = [UInt8](data)
        guard let opcode = bytes.first else { return nil }
        switch opcode {
        case 0x02:
            guard bytes.count >= 2 else { return nil }
            switch bytes[1] {
            case 0x01: return .stoppedByUser
            case 0x02: return .pausedByUser
            default: return nil
            }
        case 0x04:
            return .startedOrResumed
        default:
            return nil
        }
    }

    /// Parses Grupetto's 8-byte little-endian Ride Lifecycle payload (`7A4C0003`):
    /// `[version: u8, state: u8, rideId: u32 LE, sequence: u16 LE]`.
    static func parseRideLifecycle(_ data: Data) -> BikeRideLifecycleEvent? {
        let bytes = [UInt8](data)
        guard bytes.count >= 8 else { return nil }
        let version = bytes[0]
        guard version == rideLifecycleProtocolVersion else { return nil }
        guard let state = BikeRideLifecycleState(rawValue: bytes[1]) else { return nil }
        let rideId = UInt32(bytes[2])
            | (UInt32(bytes[3]) << 8)
            | (UInt32(bytes[4]) << 16)
            | (UInt32(bytes[5]) << 24)
        let sequence = UInt16(bytes[6]) | (UInt16(bytes[7]) << 8)
        return BikeRideLifecycleEvent(
            version: version,
            state: state,
            rideId: rideId,
            sequence: sequence
        )
    }
}
