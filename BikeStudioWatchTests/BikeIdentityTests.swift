import Foundation

func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    precondition(actual == expected, "FAIL [\(label)]: expected \(expected), got \(actual)")
}

func manufacturerData(companyLo: UInt8 = 0xFF, companyHi: UInt8 = 0xFF, _ text: String) -> Data {
    Data([companyLo, companyHi] + Array(text.utf8))
}

func runGrupettoSerialTests() {
    // Exact GRUP-<serial> extraction from 0xFFFF manufacturer data.
    assertEqual(BikeIdentity.grupettoID(fromManufacturerData: manufacturerData("GRUP-PLTN7C1E4F2A")),
                "GRUP-PLTN7C1E4F2A", "parses full serial")
    assertEqual(BikeIdentity.grupettoID(fromManufacturerData: manufacturerData("GRUP-PLTN7C1E4F2A\u{0}")),
                "GRUP-PLTN7C1E4F2A", "trims trailing NUL")
    assertEqual(BikeIdentity.grupettoID(fromManufacturerData: manufacturerData("GRUP-")), nil, "prefix-only rejected")
    assertEqual(BikeIdentity.grupettoID(fromManufacturerData: manufacturerData("GRUPETTO")), nil, "no dash rejected")
    assertEqual(BikeIdentity.grupettoID(fromManufacturerData: manufacturerData(companyLo: 0x4C, companyHi: 0x00, "GRUP-ABCD")),
                nil, "other company ID rejected")
    assertEqual(BikeIdentity.grupettoID(fromManufacturerData: nil), nil, "missing data")
    assertEqual(BikeIdentity.grupettoID(fromName: "GRUP-PLTN7C1E4F2A"), "GRUP-PLTN7C1E4F2A", "serial carried as name")
    assertEqual(BikeIdentity.grupettoID(fromName: "Grupetto"), nil, "plain name isn't a serial")

    // Device Information Serial Number (0x2A25) backfill for Grupetto.
    assertEqual(BikeIdentity.grupettoID(fromDeviceInfoSerial: "4F2A"), "GRUP-4F2A", "raw 4-hex serial prefixed")
    assertEqual(BikeIdentity.grupettoID(fromDeviceInfoSerial: "GRUP-4F2A"), "GRUP-4F2A", "already prefixed serial accepted")
    assertEqual(BikeIdentity.grupettoID(fromDeviceInfoSerial: " 4F2A\u{0}\n"), "GRUP-4F2A", "trims whitespace and NUL")
    assertEqual(BikeIdentity.grupettoID(fromDeviceInfoSerial: ""), nil, "empty serial rejected")
    assertEqual(BikeIdentity.grupettoID(fromDeviceInfoSerial: "GRUP-"), nil, "prefix-only device info rejected")
    assertEqual(BikeIdentity.grupettoID(fromDeviceInfoSerial: "bad serial!"), nil, "invalid chars rejected")
    assertEqual(BikeIdentity.grupettoID(fromDeviceInfoSerial: nil), nil, "nil device info rejected")

    // Short suffix for the picker.
    assertEqual(BikeIdentity.shortSerial("GRUP-PLTN7C1E4F2A"), "4F2A", "last 4")
    assertEqual(BikeIdentity.shortSerial("GRUP-ab"), "AB", "short serial uppercased")
    assertEqual(DiscoveredBike(id: UUID(), name: "Grupetto", rssi: -50, grupettoID: "GRUP-PLTN7C1E4F2A").displayName,
                "Grupetto · 4F2A", "picker label")
    assertEqual(BikeIdentity.displayName(name: "Indoor Bike", grupettoID: "GRUP-PLTN7C1E4F2A"),
                "Grupetto · 4F2A", "generic name becomes Grupetto")
    assertEqual(DiscoveredBike(id: UUID(), name: "KICKR BIKE", rssi: -70).displayName, "KICKR BIKE", "no serial, no suffix")

    print("GrupettoSerialTests: all assertions passed")
}

func runSavedBikeMatchingTests() {
    let saved = UUID()
    let rotated = UUID()
    let other = UUID()
    let serial = "GRUP-PLTN7C1E4F2A"

    // Exact UUID always wins.
    assertEqual(BikeIdentity.match(savedID: saved, savedGrupettoID: serial, candidates: [
        .init(id: rotated, grupettoID: serial),
        .init(id: saved, grupettoID: nil),
    ]), .exactID(saved), "exact UUID match")

    // Rotated UUID adopted only on an exact, unique serial match.
    assertEqual(BikeIdentity.match(savedID: saved, savedGrupettoID: serial, candidates: [
        .init(id: other, grupettoID: "GRUP-PLTN00000000"),
        .init(id: rotated, grupettoID: serial),
    ]), .adoptRotated(rotated), "unique exact serial adopts rotated UUID")

    assertEqual(BikeIdentity.match(savedID: saved, savedGrupettoID: serial.lowercased().replacingOccurrences(of: "grup-", with: "GRUP-"), candidates: [
        .init(id: rotated, grupettoID: serial),
    ]), .adoptRotated(rotated), "serial comparison is case-insensitive")

    // The same peripheral reported twice is still one candidate.
    assertEqual(BikeIdentity.match(savedID: saved, savedGrupettoID: serial, candidates: [
        .init(id: rotated, grupettoID: serial),
        .init(id: rotated, grupettoID: serial),
    ]), .adoptRotated(rotated), "duplicate reports of one UUID are unique")

    // Ambiguous: two different peripherals claim the saved serial -> require explicit selection.
    assertEqual(BikeIdentity.match(savedID: saved, savedGrupettoID: serial, candidates: [
        .init(id: rotated, grupettoID: serial),
        .init(id: other, grupettoID: serial),
    ]), .none, "ambiguous serial rejected")

    // Prefix-only: another Grupetto bike nearby (different serial) must never auto-switch.
    assertEqual(BikeIdentity.match(savedID: saved, savedGrupettoID: serial, candidates: [
        .init(id: other, grupettoID: "GRUP-NEIGHBOR9999"),
    ]), .none, "GRUP- prefix-only rejected")

    // Partial serial (prefix of the saved one) is not an exact match.
    assertEqual(BikeIdentity.match(savedID: saved, savedGrupettoID: serial, candidates: [
        .init(id: other, grupettoID: "GRUP-PLTN7C1E"),
    ]), .none, "partial serial rejected")

    // Name-only: saved bike without a serial never adopts a rotated UUID.
    assertEqual(BikeIdentity.match(savedID: saved, savedGrupettoID: nil, candidates: [
        .init(id: rotated, grupettoID: serial),
    ]), .none, "no saved serial -> name-only never matches")

    // Candidates without a serial never match a saved serial.
    assertEqual(BikeIdentity.match(savedID: saved, savedGrupettoID: serial, candidates: [
        .init(id: rotated, grupettoID: nil),
    ]), .none, "candidate without serial rejected")

    assertEqual(BikeIdentity.match(savedID: nil, savedGrupettoID: nil, candidates: []), .none, "nothing saved")

    print("SavedBikeMatchingTests: all assertions passed")
}

func runUpsertOrderingTests() {
    let a = UUID(), b = UUID(), c = UUID()

    // Discovery order is preserved even when names would sort differently.
    var list: [DiscoveredBike] = []
    list = BikeIdentity.upsert(DiscoveredBike(id: a, name: "Zwift Ride", rssi: -60), into: list)
    list = BikeIdentity.upsert(DiscoveredBike(id: b, name: "Indoor Bike", rssi: -80), into: list)
    list = BikeIdentity.upsert(DiscoveredBike(id: c, name: "Alpha Bike", rssi: -50), into: list)
    assertEqual(list.map(\.id), [a, b, c], "appends in discovery order, no re-sort")

    // Scan response for B arrives with its real name + serial: updated in place.
    list = BikeIdentity.upsert(DiscoveredBike(id: b, name: "Grupetto", rssi: -79, grupettoID: "GRUP-PLTN7C1E4F2A"), into: list)
    assertEqual(list.map(\.id), [a, b, c], "update keeps row position")
    assertEqual(list[1].name, "Grupetto", "name updated in place")
    assertEqual(list[1].grupettoID, "GRUP-PLTN7C1E4F2A", "serial learned in place")

    // A later nameless primary ADV never erases the learned name/serial.
    list = BikeIdentity.upsert(DiscoveredBike(id: b, name: "Indoor Bike", rssi: -78), into: list)
    assertEqual(list[1].name, "Grupetto", "generic packet keeps name")
    assertEqual(list[1].grupettoID, "GRUP-PLTN7C1E4F2A", "generic packet keeps serial")

    // RSSI jitter inside the same signal bucket doesn't churn the list.
    let before = list
    list = BikeIdentity.upsert(DiscoveredBike(id: a, name: "Zwift Ride", rssi: -58), into: list)
    assertEqual(list, before, "same-bucket RSSI jitter ignored")
    list = BikeIdentity.upsert(DiscoveredBike(id: a, name: "Zwift Ride", rssi: -90), into: list)
    assertEqual(list[0].signalBars, 0, "bucket change updates signal")
    assertEqual(list.map(\.id), [a, b, c], "signal change keeps order")

    print("UpsertOrderingTests: all assertions passed")
}

func runConnectionStateTests() {
    func derive(
        _ bt: BluetoothAvailability,
        connected: Bool = false,
        connecting: Bool = false,
        scanning: Bool = false,
        timedOut: Bool = false,
        paused: Bool = false
    ) -> BikeConnectionState {
        BikeConnectionState.derive(
            bluetooth: bt, isConnected: connected, isConnecting: connecting,
            isScanning: scanning, scanTimedOut: timedOut, isIdlePaused: paused
        )
    }

    assertEqual(derive(.poweredOff, scanning: true), .bluetoothOff, "BT off beats stale scanning flag")
    assertEqual(derive(.unsupported), .bluetoothOff, "unsupported treated as off")
    assertEqual(derive(.unauthorized, scanning: true), .unauthorized, "denied")
    assertEqual(derive(.poweredOn, connected: true, scanning: true), .connected, "connected")
    assertEqual(derive(.poweredOn, connecting: true), .connecting, "connecting")
    assertEqual(derive(.poweredOn, timedOut: true), .timedOut, "timed out")
    assertEqual(derive(.poweredOn, paused: true), .idlePaused, "idle paused (5-minute disconnect)")
    assertEqual(derive(.poweredOn, scanning: true), .scanning, "scanning")
    assertEqual(derive(.poweredOn), .idlePaused, "radio idle surfaces Reconnect, not a spinner")
    assertEqual(derive(.unknown), .scanning, "CoreBluetooth starting up")

    for state in [BikeConnectionState.bluetoothOff, .unauthorized, .idlePaused, .timedOut] {
        assertEqual(state.isSearching, false, "\(state) never spins")
        assertEqual(state.needsUserAction, true, "\(state) offers a recovery path")
    }
    assertEqual(BikeConnectionState.scanning.isSearching, true, "scanning spins")
    assertEqual(BikeConnectionState.connected.needsUserAction, false, "connected needs nothing")

    print("ConnectionStateTests: all assertions passed")
}

runGrupettoSerialTests()
runSavedBikeMatchingTests()
runUpsertOrderingTests()
runConnectionStateTests()
