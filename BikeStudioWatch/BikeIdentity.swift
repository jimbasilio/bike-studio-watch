import Foundation

/// Explicit, truthful bike-link state rendered by the Picker and Ready screens.
enum BikeConnectionState: Equatable {
    case bluetoothOff
    case unauthorized
    /// Radio stopped to save battery (app backgrounded or 5-minute idle disconnect).
    case idlePaused
    case scanning
    case connecting
    case timedOut
    case connected

    /// Only these states may show an animated search ring.
    var isSearching: Bool { self == .scanning || self == .connecting }

    /// States where the user must act (tap Reconnect / Scan Again, or fix Settings).
    var needsUserAction: Bool {
        switch self {
        case .bluetoothOff, .unauthorized, .idlePaused, .timedOut: return true
        case .scanning, .connecting, .connected: return false
        }
    }
}

/// Mirrors the subset of `CBManagerState` the UI cares about, without importing CoreBluetooth.
enum BluetoothAvailability: Equatable {
    case unknown
    case poweredOn
    case poweredOff
    case unauthorized
    case unsupported
}

extension BikeConnectionState {
    static func derive(
        bluetooth: BluetoothAvailability,
        isConnected: Bool,
        isConnecting: Bool,
        isScanning: Bool,
        scanTimedOut: Bool,
        isIdlePaused: Bool
    ) -> BikeConnectionState {
        switch bluetooth {
        case .poweredOff, .unsupported: return .bluetoothOff
        case .unauthorized: return .unauthorized
        case .unknown:
            // CoreBluetooth is still starting up; nothing has failed yet.
            return isIdlePaused ? .idlePaused : .scanning
        case .poweredOn:
            break
        }
        if isConnected { return .connected }
        if isConnecting { return .connecting }
        if scanTimedOut { return .timedOut }
        if isIdlePaused { return .idlePaused }
        if isScanning { return .scanning }
        // Radio idle without an explicit reason: surface a Reconnect path rather than a fake spinner.
        return .idlePaused
    }
}

struct DiscoveredBike: Identifiable, Equatable {
    let id: UUID
    var name: String
    var rssi: Int
    /// Full Grupetto identifier (`GRUP-<serial>`) when advertised.
    var grupettoID: String? = nil

    static let genericName = "Indoor Bike"

    var isGrupetto: Bool {
        grupettoID != nil || name.localizedCaseInsensitiveContains("grupetto")
    }

    /// Picker label, e.g. `Grupetto · 4F2A`.
    var displayName: String {
        BikeIdentity.displayName(name: name, grupettoID: grupettoID)
    }

    /// 0...3 signal bars, for `cellularbars` variable value.
    var signalBars: Int { BikeIdentity.signalBars(rssi: rssi) }
}

/// Saved-bike identity and the rules for auto-adopting a rotated BLE UUID.
enum BikeIdentity {
    static let grupettoPrefix = "GRUP-"

    /// Extracts `GRUP-<serial>` from Grupetto's scan-response manufacturer data (0xFFFF + UTF-8).
    static func grupettoID(fromManufacturerData data: Data?) -> String? {
        guard let data, data.count >= 2 + grupettoPrefix.count + 1 else { return nil }
        let bytes = [UInt8](data)
        guard bytes[0] == 0xFF, bytes[1] == 0xFF,
              let text = String(bytes: bytes.dropFirst(2), encoding: .utf8) else { return nil }
        return normalizedGrupettoID(text)
    }

    /// Accepts an advertised/peripheral name that *is* a full Grupetto identifier.
    static func grupettoID(fromName name: String?) -> String? {
        normalizedGrupettoID(name)
    }

    /// Normalizes a Grupetto GATT Device Information Serial Number (`0x2A25`), which carries
    /// the raw `<serial>` suffix without the `GRUP-` prefix (or accepts `GRUP-<serial>` directly).
    static func grupettoID(fromDeviceInfoSerial raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        guard !trimmed.isEmpty else { return nil }
        if trimmed.uppercased().hasPrefix(grupettoPrefix) {
            return normalizedGrupettoID(trimmed)
        }
        return normalizedGrupettoID(grupettoPrefix + trimmed)
    }

    /// Returns a trimmed `GRUP-<serial>` only when a non-empty serial follows the prefix.
    static func normalizedGrupettoID(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        guard trimmed.uppercased().hasPrefix(grupettoPrefix) else { return nil }
        let serial = trimmed.dropFirst(grupettoPrefix.count)
        guard !serial.isEmpty, serial.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }) else {
            return nil
        }
        return grupettoPrefix + serial
    }

    /// Last 4 characters of the serial, uppercased (e.g. `GRUP-PLTN7C1E4F2A` → `4F2A`).
    static func shortSerial(_ grupettoID: String?) -> String? {
        guard let id = normalizedGrupettoID(grupettoID) else { return nil }
        let serial = id.dropFirst(grupettoPrefix.count)
        return String(serial.suffix(4)).uppercased()
    }

    static func displayName(name: String, grupettoID: String?) -> String {
        guard let suffix = shortSerial(grupettoID) else { return name }
        let base = name.isEmpty || name.caseInsensitiveCompare(DiscoveredBike.genericName) == .orderedSame
            || normalizedGrupettoID(name) != nil ? "Grupetto" : name
        return "\(base) · \(suffix)"
    }

    static func signalBars(rssi: Int) -> Int {
        switch rssi {
        case (-60)...: return 3
        case (-72)...: return 2
        case (-85)...: return 1
        default: return 0
        }
    }

    static func serialsMatch(_ a: String?, _ b: String?) -> Bool {
        guard let a = normalizedGrupettoID(a), let b = normalizedGrupettoID(b) else { return false }
        return a.caseInsensitiveCompare(b) == .orderedSame
    }

    /// A peripheral candidate for reconnecting to the saved bike.
    struct Candidate: Equatable {
        let id: UUID
        /// Exact `GRUP-<serial>` advertised (manufacturer data) or carried as the peripheral name.
        let grupettoID: String?
    }

    enum Match: Equatable {
        /// Same CoreBluetooth identifier as the saved bike.
        case exactID(UUID)
        /// Different (rotated) UUID, but the only candidate carrying the saved exact serial.
        case adoptRotated(UUID)
        case none
    }

    /// Decides which candidate (if any) is the saved bike.
    ///
    /// Auto-adoption of a rotated UUID requires an exact, unique `GRUP-<serial>` match. A name-only or
    /// `GRUP-`-prefix-only resemblance never auto-switches; the user must pick explicitly.
    static func match(savedID: UUID?, savedGrupettoID: String?, candidates: [Candidate]) -> Match {
        if let savedID, candidates.contains(where: { $0.id == savedID }) {
            return .exactID(savedID)
        }
        guard normalizedGrupettoID(savedGrupettoID) != nil else { return .none }
        var seen = Set<UUID>()
        let serialMatches = candidates.filter {
            serialsMatch($0.grupettoID, savedGrupettoID) && seen.insert($0.id).inserted
        }
        guard serialMatches.count == 1, let only = serialMatches.first else { return .none }
        return .adoptRotated(only.id)
    }

    /// Inserts or updates a discovered bike without ever re-sorting the list.
    ///
    /// New bikes append in discovery order; existing rows update in place, so nothing jumps under a
    /// tapping finger. A generic later packet (nameless primary ADV) never erases a known name/serial,
    /// and RSSI jitter within the same signal-bar bucket is ignored to avoid needless redraws.
    static func upsert(_ bike: DiscoveredBike, into list: [DiscoveredBike]) -> [DiscoveredBike] {
        var result = list
        guard let idx = result.firstIndex(where: { $0.id == bike.id }) else {
            result.append(bike)
            return result
        }
        var existing = result[idx]
        let incomingIsGeneric = bike.name.isEmpty
            || bike.name.caseInsensitiveCompare(DiscoveredBike.genericName) == .orderedSame
        if !incomingIsGeneric { existing.name = bike.name }
        if let id = bike.grupettoID { existing.grupettoID = id }
        if existing.signalBars != bike.signalBars { existing.rssi = bike.rssi }
        result[idx] = existing
        return result
    }
}
