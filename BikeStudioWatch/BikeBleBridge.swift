import CoreBluetooth
import Foundation
import WatchKit

struct DiscoveredBike: Identifiable, Equatable {
    let id: UUID
    let name: String
    let rssi: Int
}

final class BikeBleBridge: NSObject, ObservableObject {
    static let shared = BikeBleBridge()

    static let ftmsServiceUUID = CBUUID(string: "1826")
    static let indoorBikeDataUUID = CBUUID(string: "2AD2")
    static let ftmsMachineStatusUUID = CBUUID(string: "2ADA")
    static let cyclingPowerServiceUUID = CBUUID(string: "1818")
    static let cyclingPowerMeasurementUUID = CBUUID(string: "2A63")

    // Custom inbound BLE Heart Rate Input + Ride Lifecycle Service (optional; supported by Grupetto)
    static let hrInputServiceUUID = CBUUID(string: "7A4C0001-8C3D-4E5B-9F12-3A6B7C8D9E0F")
    static let hrInputWriteUUID = CBUUID(string: "7A4C0002-8C3D-4E5B-9F12-3A6B7C8D9E0F")
    static let rideLifecycleUUID = CBUUID(string: "7A4C0003-8C3D-4E5B-9F12-3A6B7C8D9E0F")

    private static let savedBikeIDKey = "bikestudiowatch.savedBikeUUID"
    private static let savedBikeNameKey = "bikestudiowatch.savedBikeName"
    private static let savedBikeIsGrupettoKey = "bikestudiowatch.savedBikeIsGrupetto"
    static let idleScanTimeoutSeconds: TimeInterval = 30.0
    static let idleConnectedTimeoutSeconds: TimeInterval = 300.0
    var scanDuration: Int { Int(Self.idleScanTimeoutSeconds) }

    @Published var statusText: String = "Starting Bluetooth…"
    @Published var isConnected: Bool = false
    @Published var isScanning: Bool = false
    @Published var scanTimedOut: Bool = false
    @Published var scanSecondsRemaining: Int = 0
    @Published var hrInputReady: Bool = false
    @Published var rideLifecycleReady: Bool = false
    @Published var bikeName: String? = nil
    @Published var savedBikeName: String? = nil
    @Published var isPickingBike: Bool = false
    @Published var discoveredBikes: [DiscoveredBike] = []
    @Published var telemetry: BikeTelemetry = BikeTelemetry()
    @Published var powerRolling3s: Double = 0

    var isWorkoutActive: Bool = false {
        didSet {
            if isWorkoutActive {
                stopScanCountdown()
                stopIdleConnectedTimeout()
                scanTimedOut = false
            } else if isConnected {
                scheduleIdleConnectedTimeoutIfNeeded()
            }
        }
    }

    #if DEBUG
    var isDemoMode: Bool = false
    #endif

    var onTelemetry: ((BikeTelemetry) -> Void)?
    var onMachineStatus: ((FTMSMachineStatusEvent) -> Void)?
    var onRideLifecycle: ((BikeRideLifecycleEvent, Bool) -> Void)?
    private(set) var latestLifecycleEvent: BikeRideLifecycleEvent?
    var lastTelemetryPacketAt: Date? { lastPacketAt }

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var peripheralsByID: [UUID: CBPeripheral] = [:]
    private var hrWriteCharacteristic: CBCharacteristic?
    private var rideLifecycleCharacteristic: CBCharacteristic?
    private var expectingInitialLifecycleRead: Bool = false
    private var latestBpm: Int?
    private var keepaliveTimer: Timer?
    private var linkWatchdogTimer: Timer?
    private var scanTimeoutTimer: Timer?
    private var scanDeadline: Date?
    private var idleConnectedTimer: Timer?
    private var idleConnectedDeadline: Date?
    private var nameFallbackWorkItem: DispatchWorkItem?
    private var connectTimeoutWorkItem: DispatchWorkItem?
    private var lastPacketAt: Date?
    private var playedLockHaptic: Bool = false
    private var idlePaused: Bool = false
    private var recentWatts: [Double] = []

    private var savedBikeID: UUID? {
        get {
            guard let raw = UserDefaults.standard.string(forKey: Self.savedBikeIDKey) else { return nil }
            return UUID(uuidString: raw)
        }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue.uuidString, forKey: Self.savedBikeIDKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.savedBikeIDKey)
            }
        }
    }

    private var savedBikeIsGrupetto: Bool {
        get { UserDefaults.standard.bool(forKey: Self.savedBikeIsGrupettoKey) }
        set { UserDefaults.standard.set(newValue, forKey: Self.savedBikeIsGrupettoKey) }
    }

    private func updateSavedBikeMetadata(id: UUID? = nil, name: String, isGrupetto: Bool = false) {
        if let id {
            savedBikeID = id
        }
        let isGeneric = name.caseInsensitiveCompare("Indoor Bike") == .orderedSame
        if !isGeneric || savedBikeName == nil {
            savedBikeName = name
            UserDefaults.standard.set(name, forKey: Self.savedBikeNameKey)
        }
        if isGrupetto || name.localizedCaseInsensitiveContains("grupetto") {
            savedBikeIsGrupetto = true
        }
    }

    override init() {
        super.init()
        savedBikeName = UserDefaults.standard.string(forKey: Self.savedBikeNameKey)
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demoScreen") {
            isDemoMode = true
            idlePaused = true
        }
        #endif
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func startScanning() {
        guard central.state == .poweredOn else { return }
        guard peripheral == nil else { return }
        idlePaused = false
        scanTimedOut = false

        nameFallbackWorkItem?.cancel()
        nameFallbackWorkItem = nil

        if !isPickingBike, let targetID = savedBikeID {
            if let existing = matchingConnectedPeripheral(targetID: targetID) {
                connect(to: existing, displayName: existing.name ?? savedBikeName ?? "Bike")
                return
            }
            // Note: Do NOT blindly call retrievePeripherals + connect() without scanning.
            // Android BLE servers (e.g. Peloton/Grupetto) rotate their BLE address on restart
            // or every ~15 minutes, turning the cached UUID into a 30-second black hole.
            statusText = "Looking for \(savedBikeName ?? "bike")…"
        } else {
            statusText = "Looking for bike…"
        }

        isScanning = true
        beginCoreBluetoothScan()
        scheduleIdleTimeoutIfNeeded()
    }

    private func matchingConnectedPeripheral(targetID: UUID) -> CBPeripheral? {
        let alreadyConnected = central.retrieveConnectedPeripherals(withServices: [
            Self.ftmsServiceUUID,
            Self.cyclingPowerServiceUUID
        ])
        if let exact = alreadyConnected.first(where: { $0.identifier == targetID }) {
            return exact
        }
        if let expected = savedBikeName,
           expected.caseInsensitiveCompare("Indoor Bike") != .orderedSame {
            return alreadyConnected.first(where: {
                ($0.name ?? "").caseInsensitiveCompare(expected) == .orderedSame
            })
        }
        return nil
    }

    private func beginCoreBluetoothScan() {
        // Allow duplicates so scan-response updates (e.g. Android/Grupetto sending only FTMS UUIDs
        // in the primary ADV packet and "Grupetto" + GRUP- manufacturer data in the scan response)
        // are delivered instead of dropped after the first nameless primary packet.
        central.scanForPeripherals(
            withServices: [Self.ftmsServiceUUID, Self.cyclingPowerServiceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: true]
        )
    }

    /// Stops all idle BLE scanning and pending connects when the Watch app leaves the foreground
    /// outside an active workout so watchOS can dim, return to clock, and enter Sleep Focus normally.
    func pauseIdleRadio() {
        guard !isWorkoutActive else { return }
        idlePaused = true
        stopScanning()
        stopScanCountdown()
        stopIdleConnectedTimeout()
        if let active = peripheral {
            central.cancelPeripheralConnection(active)
        }
        resetConnection(rescan: false)
        statusText = "Tap Retry to connect"
    }

    func resumeIfNeeded() {
        refreshScanCountdown()
        guard central.state == .poweredOn else { return }
        if idlePaused || (!isConnected && !isScanning && !scanTimedOut) {
            idlePaused = false
            scanTimedOut = false
            if let active = peripheral, !isConnected {
                central.cancelPeripheralConnection(active)
                resetConnection(rescan: false)
            }
            startScanning()
        } else if isScanning && !isConnected && !scanTimedOut {
            // Re-kick active foreground scanning after wrist-down (.inactive) without resetting the
            // wall-clock 30s countdown, since watchOS throttles scan-response/duplicate delivery while dimmed.
            if !isPickingBike, let targetID = savedBikeID,
               let existing = matchingConnectedPeripheral(targetID: targetID) {
                connect(to: existing, displayName: existing.name ?? savedBikeName ?? "Bike")
                return
            }
            beginCoreBluetoothScan()
        } else if isConnected && !isWorkoutActive {
            scheduleIdleConnectedTimeoutIfNeeded()
        }
    }

    func retryScan() {
        scanTimedOut = false
        idlePaused = false
        if let active = peripheral, !isConnected {
            central.cancelPeripheralConnection(active)
            resetConnection(rescan: false)
        }
        startScanning()
    }

    func beginBikeSwitch() {
        if let active = peripheral {
            central.cancelPeripheralConnection(active)
        }
        discoveredBikes.removeAll()
        peripheralsByID.removeAll()
        isPickingBike = true
        scanTimedOut = false
        resetConnection(rescan: true)
    }

    func cancelBikeSwitch() {
        isPickingBike = false
        stopScanning()
        if savedBikeID != nil {
            startScanning()
        }
    }

    func selectBike(_ bike: DiscoveredBike) {
        guard let target = peripheralsByID[bike.id] else { return }
        savedBikeIsGrupetto = bike.name.localizedCaseInsensitiveContains("grupetto")
        updateSavedBikeMetadata(id: bike.id, name: bike.name, isGrupetto: savedBikeIsGrupetto)
        isPickingBike = false
        connect(to: target, displayName: bike.name)
    }

    func stopScanning() {
        nameFallbackWorkItem?.cancel()
        nameFallbackWorkItem = nil
        isScanning = false
        if central.isScanning {
            central.stopScan()
        }
    }

    func sendHeartRate(_ bpm: Int) {
        guard bpm >= 25, bpm <= 250 else { return }
        latestBpm = bpm
        writeCurrentHeartRate()
    }

    func startKeepalive() {
        keepaliveTimer?.invalidate()
        keepaliveTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.writeCurrentHeartRate()
        }
    }

    func stopKeepalive() {
        keepaliveTimer?.invalidate()
        keepaliveTimer = nil
        latestBpm = nil
    }

    private func stopScanCountdown() {
        scanTimeoutTimer?.invalidate()
        scanTimeoutTimer = nil
        scanDeadline = nil
        scanSecondsRemaining = 0
    }

    private func scheduleIdleTimeoutIfNeeded() {
        stopScanCountdown()
        guard !isWorkoutActive else { return }
        scanDeadline = Date().addingTimeInterval(Self.idleScanTimeoutSeconds)
        scanSecondsRemaining = Int(Self.idleScanTimeoutSeconds)
        scanTimeoutTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.refreshScanCountdown()
        }
    }

    private func refreshScanCountdown() {
        guard let deadline = scanDeadline else { return }
        if isWorkoutActive || isConnected {
            stopScanCountdown()
            return
        }
        let remaining = Int(ceil(deadline.timeIntervalSinceNow))
        if remaining > 0 {
            scanSecondsRemaining = remaining
        } else {
            stopScanCountdown()
            stopScanning()
            if let pending = peripheral {
                central.cancelPeripheralConnection(pending)
                peripheral = nil
            }
            scanTimedOut = true
            statusText = "Bike not found"
        }
    }

    private func stopIdleConnectedTimeout() {
        idleConnectedTimer?.invalidate()
        idleConnectedTimer = nil
        idleConnectedDeadline = nil
    }

    private func scheduleIdleConnectedTimeoutIfNeeded() {
        stopIdleConnectedTimeout()
        guard !isWorkoutActive, isConnected else { return }
        idleConnectedDeadline = Date().addingTimeInterval(Self.idleConnectedTimeoutSeconds)
        idleConnectedTimer = Timer.scheduledTimer(withTimeInterval: 15.0, repeats: true) { [weak self] _ in
            self?.checkIdleConnectedTimeout()
        }
    }

    private func checkIdleConnectedTimeout() {
        guard let deadline = idleConnectedDeadline else { return }
        if isWorkoutActive || !isConnected {
            stopIdleConnectedTimeout()
            return
        }
        if Date() >= deadline {
            pauseIdleRadio()
        }
    }

    private func connect(to target: CBPeripheral, displayName: String) {
        connectTimeoutWorkItem?.cancel()
        peripheral = target
        target.delegate = self
        bikeName = displayName
        statusText = "Connecting to \(displayName)…"
        stopScanning()
        central.connect(target, options: nil)

        // Guard against a rotated Android BLE address wedging central.connect() indefinitely.
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.peripheral?.identifier == target.identifier, !self.isConnected else { return }
            self.statusText = "Connect timed out · retrying…"
            self.central.cancelPeripheralConnection(target)
            self.resetConnection(rescan: !self.idlePaused)
        }
        connectTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0, execute: timeout)
    }

    private func writeCurrentHeartRate() {
        guard let bpm = latestBpm,
              let peripheral = peripheral,
              peripheral.state == .connected,
              let char = hrWriteCharacteristic else { return }
        let payload = Data([0x00, UInt8(clamping: bpm)])
        let writeType: CBCharacteristicWriteType =
            char.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        peripheral.writeValue(payload, for: char, type: writeType)
    }

    private func startLinkWatchdog() {
        linkWatchdogTimer?.invalidate()
        lastPacketAt = Date()
        linkWatchdogTimer = Timer.scheduledTimer(withTimeInterval: 4.0, repeats: true) { [weak self] _ in
            guard let self, self.isConnected, let peripheral = self.peripheral else { return }
            if let last = self.lastPacketAt, Date().timeIntervalSince(last) > 10.0 {
                self.statusText = "Link stalled · reconnecting…"
                self.central.cancelPeripheralConnection(peripheral)
                self.resetConnection(rescan: !self.idlePaused)
            }
        }
    }

    private func resetConnection(rescan: Bool) {
        connectTimeoutWorkItem?.cancel()
        connectTimeoutWorkItem = nil
        linkWatchdogTimer?.invalidate()
        linkWatchdogTimer = nil
        stopIdleConnectedTimeout()
        lastPacketAt = nil
        playedLockHaptic = false
        isConnected = false
        hrInputReady = false
        rideLifecycleReady = false
        hrWriteCharacteristic = nil
        rideLifecycleCharacteristic = nil
        expectingInitialLifecycleRead = false
        peripheral = nil
        bikeName = nil
        telemetry = BikeTelemetry()
        recentWatts.removeAll()
        powerRolling3s = 0
        if rescan && !idlePaused {
            startScanning()
        }
    }

    private func upsertDiscovered(_ discovered: CBPeripheral, name: String, rssi: Int) {
        peripheralsByID[discovered.identifier] = discovered
        let entry = DiscoveredBike(id: discovered.identifier, name: name, rssi: rssi)
        if let idx = discoveredBikes.firstIndex(where: { $0.id == entry.id }) {
            discoveredBikes[idx] = entry
        } else {
            discoveredBikes.append(entry)
            // Keep stable order once discovered so rows never jump under a tapping finger.
            discoveredBikes.sort {
                if $0.name.localizedCaseInsensitiveCompare($1.name) != .orderedSame {
                    return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
                }
                return $0.id.uuidString < $1.id.uuidString
            }
        }
    }

    /// Matches Grupetto BleServer scan-response manufacturer payload: 0xFFFF + UTF-8 "GRUP-<serial>".
    private static func isGrupettoManufacturerData(_ data: Data?) -> Bool {
        guard let data, data.count >= 7 else { return false }
        return data[0] == 0xFF && data[1] == 0xFF && String(data: data.dropFirst(2), encoding: .utf8)?.hasPrefix("GRUP-") == true
    }

    private func updateRollingPower(_ watts: Double) {
        recentWatts.append(max(0, watts))
        if recentWatts.count > 3 {
            recentWatts.removeFirst(recentWatts.count - 3)
        }
        powerRolling3s = recentWatts.reduce(0, +) / Double(recentWatts.count)
    }
}

extension BikeBleBridge: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        #if DEBUG
        if isDemoMode { return }
        #endif
        switch central.state {
        case .poweredOn:
            if !idlePaused {
                startScanning()
            }
        case .unauthorized:
            stopScanning()
            statusText = "Allow Bluetooth in Settings"
        case .poweredOff:
            stopScanning()
            statusText = "Bluetooth is off"
            resetConnection(rescan: false)
        default:
            stopScanning()
            statusText = "Bluetooth unavailable"
        }
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover discovered: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let rssiVal = RSSI.intValue == 127 ? -100 : RSSI.intValue
        let rawName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? discovered.name ?? ""
        let cleanName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let isGrupettoAdv = Self.isGrupettoManufacturerData(
            advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        )
        let displayName: String
        if !cleanName.isEmpty {
            displayName = cleanName
        } else if isGrupettoAdv {
            displayName = "Grupetto"
        } else {
            displayName = "Indoor Bike"
        }

        upsertDiscovered(discovered, name: displayName, rssi: rssiVal)

        if peripheral != nil || isPickingBike { return }

        if let targetID = savedBikeID {
            let expectedName = savedBikeName
            let matchesName = expectedName != nil &&
                expectedName?.caseInsensitiveCompare("Indoor Bike") != .orderedSame &&
                displayName.caseInsensitiveCompare(expectedName!) == .orderedSame
            let matchesGrupetto = isGrupettoAdv && (
                savedBikeIsGrupetto ||
                expectedName == nil ||
                expectedName?.caseInsensitiveCompare("Indoor Bike") == .orderedSame ||
                expectedName?.localizedCaseInsensitiveContains("grupetto") == true
            )

            if discovered.identifier == targetID {
                nameFallbackWorkItem?.cancel()
                nameFallbackWorkItem = nil
                updateSavedBikeMetadata(name: displayName, isGrupetto: isGrupettoAdv)
                connect(to: discovered, displayName: displayName == "Indoor Bike" ? (savedBikeName ?? displayName) : displayName)
            } else if (matchesName || matchesGrupetto), nameFallbackWorkItem == nil {
                // Likely the same Android/Peloton bike after a BLE MAC rotation or app restart.
                // Wait 1.5s in case an exact-UUID bike also answers, then auto-adopt the new UUID.
                let work = DispatchWorkItem { [weak self] in
                    guard let self, self.peripheral == nil, !self.isPickingBike, !self.idlePaused else { return }
                    self.nameFallbackWorkItem = nil
                    self.updateSavedBikeMetadata(id: discovered.identifier, name: displayName, isGrupetto: isGrupettoAdv)
                    self.connect(to: discovered, displayName: displayName)
                }
                nameFallbackWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
            }
        } else {
            statusText = discoveredBikes.count == 1 ? "Select your bike" : "\(discoveredBikes.count) bikes nearby"
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect connected: CBPeripheral) {
        connectTimeoutWorkItem?.cancel()
        connectTimeoutWorkItem = nil
        if idlePaused && !isWorkoutActive {
            central.cancelPeripheralConnection(connected)
            resetConnection(rescan: false)
            return
        }
        stopScanCountdown()
        scanTimedOut = false
        isConnected = true
        statusText = "Connected · discovering…"
        startLinkWatchdog()
        scheduleIdleConnectedTimeoutIfNeeded()
        connected.discoverServices([
            Self.ftmsServiceUUID,
            Self.cyclingPowerServiceUUID,
            Self.hrInputServiceUUID
        ])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard !idlePaused else {
            resetConnection(rescan: false)
            return
        }
        statusText = "Connect failed · retrying…"
        resetConnection(rescan: true)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        guard !idlePaused, !isPickingBike else {
            if idlePaused {
                resetConnection(rescan: false)
            }
            return
        }
        statusText = "Bike disconnected · reconnecting…"
        resetConnection(rescan: true)
    }
}

extension BikeBleBridge: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral, error == nil, let services = peripheral.services else { return }
        for service in services {
            switch service.uuid {
            case Self.ftmsServiceUUID:
                peripheral.discoverCharacteristics([Self.indoorBikeDataUUID, Self.ftmsMachineStatusUUID], for: service)
            case Self.cyclingPowerServiceUUID:
                peripheral.discoverCharacteristics([Self.cyclingPowerMeasurementUUID], for: service)
            case Self.hrInputServiceUUID:
                savedBikeIsGrupetto = true
                peripheral.discoverCharacteristics([Self.hrInputWriteUUID, Self.rideLifecycleUUID], for: service)
            default:
                break
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard peripheral === self.peripheral, error == nil, let chars = service.characteristics else { return }
        for char in chars {
            switch char.uuid {
            case Self.indoorBikeDataUUID, Self.cyclingPowerMeasurementUUID, Self.ftmsMachineStatusUUID:
                peripheral.setNotifyValue(true, for: char)
            case Self.hrInputWriteUUID:
                hrWriteCharacteristic = char
                hrInputReady = true
                statusText = "Linked · \(bikeName ?? "Bike")"
                if !playedLockHaptic {
                    playedLockHaptic = true
                    WKInterfaceDevice.current().play(.success)
                }
                writeCurrentHeartRate()
            case Self.rideLifecycleUUID:
                rideLifecycleCharacteristic = char
                rideLifecycleReady = true
                if char.properties.contains(.notify) {
                    peripheral.setNotifyValue(true, for: char)
                }
                if char.properties.contains(.read) {
                    expectingInitialLifecycleRead = true
                    peripheral.readValue(for: char)
                }
            default:
                break
            }
        }
        if !hrInputReady {
            statusText = "Connected · \(bikeName ?? "Bike")"
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard peripheral === self.peripheral else { return }
        hrInputReady = false
        rideLifecycleReady = false
        hrWriteCharacteristic = nil
        rideLifecycleCharacteristic = nil
        expectingInitialLifecycleRead = false
        statusText = "Bike restarted · refreshing…"
        peripheral.discoverServices([
            Self.ftmsServiceUUID,
            Self.cyclingPowerServiceUUID,
            Self.hrInputServiceUUID
        ])
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, error == nil, let data = characteristic.value else { return }
        lastPacketAt = Date()
        if !playedLockHaptic {
            playedLockHaptic = true
            WKInterfaceDevice.current().play(.success)
        }
        if characteristic.uuid == Self.indoorBikeDataUUID,
           let parsed = FTMSParser.parseIndoorBikeData(data, receivedAt: Date()) {
            telemetry = parsed
            updateRollingPower(parsed.watts)
            onTelemetry?(parsed)
        } else if characteristic.uuid == Self.cyclingPowerMeasurementUUID,
                  let watts = FTMSParser.parseCyclingPowerWatts(data) {
            var updated = telemetry
            updated.watts = watts
            updated.hasWatts = true
            updated.receivedAt = Date()
            telemetry = updated
            updateRollingPower(watts)
            onTelemetry?(updated)
        } else if characteristic.uuid == Self.ftmsMachineStatusUUID,
                  let statusEvent = FTMSParser.parseMachineStatus(data) {
            onMachineStatus?(statusEvent)
        } else if characteristic.uuid == Self.rideLifecycleUUID,
                  let lifecycleEvent = FTMSParser.parseRideLifecycle(data) {
            let isInitial = expectingInitialLifecycleRead
            expectingInitialLifecycleRead = false
            latestLifecycleEvent = lifecycleEvent
            onRideLifecycle?(lifecycleEvent, isInitial)
        }
    }
}
