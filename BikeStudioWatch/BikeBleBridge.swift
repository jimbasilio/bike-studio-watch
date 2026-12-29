import CoreBluetooth
import Foundation
import WatchKit

final class BikeBleBridge: NSObject, ObservableObject {
    static let shared = BikeBleBridge()

    static let ftmsServiceUUID = CBUUID(string: "1826")
    static let indoorBikeDataUUID = CBUUID(string: "2AD2")
    static let ftmsMachineStatusUUID = CBUUID(string: "2ADA")
    static let cyclingPowerServiceUUID = CBUUID(string: "1818")
    static let cyclingPowerMeasurementUUID = CBUUID(string: "2A63")
    static let deviceInfoServiceUUID = CBUUID(string: "180A")
    static let serialNumberStringUUID = CBUUID(string: "2A25")

    // Custom inbound BLE Heart Rate Input + Ride Lifecycle Service (optional; supported by Grupetto)
    static let hrInputServiceUUID = CBUUID(string: "7A4C0001-8C3D-4E5B-9F12-3A6B7C8D9E0F")
    static let hrInputWriteUUID = CBUUID(string: "7A4C0002-8C3D-4E5B-9F12-3A6B7C8D9E0F")
    static let rideLifecycleUUID = CBUUID(string: "7A4C0003-8C3D-4E5B-9F12-3A6B7C8D9E0F")

    // Saved-bike identity lives only in this watch's UserDefaults.
    private static let savedBikeIDKey = "bikestudiowatch.savedBikeUUID"
    private static let savedBikeNameKey = "bikestudiowatch.savedBikeName"
    private static let savedBikeIsGrupettoKey = "bikestudiowatch.savedBikeIsGrupetto"
    private static let savedBikeGrupettoIDKey = "bikestudiowatch.savedBikeGrupettoID"

    static let idleScanTimeoutSeconds: TimeInterval = 30.0
    static let idleConnectedTimeoutSeconds: TimeInterval = 300.0
    static let linkStallSeconds: TimeInterval = 10.0
    /// A BPM older than this is never sent to the bike (watch off wrist, HR sensor gap, pause).
    static let heartRateStaleSeconds: TimeInterval = 10.0
    /// "Sharing HR" only while a write actually happened this recently.
    static let heartRateSharingWindowSeconds: TimeInterval = 5.0
    var scanDuration: Int { Int(Self.idleScanTimeoutSeconds) }

    // Raw link facts; `connectionState` derives the single truthful state from them.
    // Setters stay internal so DEBUG `-demoScreen` can stage screenshots.
    @Published var bluetooth: BluetoothAvailability = .unknown
    @Published var isConnected: Bool = false
    @Published var isConnecting: Bool = false
    @Published var isScanning: Bool = false
    @Published var scanTimedOut: Bool = false
    @Published var isIdlePaused: Bool = false
    @Published var scanSecondsRemaining: Int = 0

    @Published var hrInputReady: Bool = false
    @Published var isSendingHeartRate: Bool = false
    @Published var rideLifecycleReady: Bool = false
    @Published var bikeName: String? = nil
    @Published var savedBikeName: String? = nil
    @Published var savedBikeGrupettoID: String? = nil
    @Published var isPickingBike: Bool = false
    @Published var discoveredBikes: [DiscoveredBike] = []

    /// Fresh merged snapshot: stale/unsupported fields are `nil`.
    @Published var telemetry: BikeTelemetry = BikeTelemetry()
    /// Timestamp-based 3 s rolling power, `nil` when no fresh power.
    @Published var powerRolling3s: Double? = nil
    /// Metrics strip layout settled once per connection (kept across a mid-ride reconnect).
    @Published var stripLayout: MetricStripLayout? = nil

    var connectionState: BikeConnectionState {
        BikeConnectionState.derive(
            bluetooth: bluetooth,
            isConnected: isConnected,
            isConnecting: isConnecting,
            isScanning: isScanning,
            scanTimedOut: scanTimedOut,
            isIdlePaused: isIdlePaused
        )
    }

    var hasSavedBike: Bool { savedBikeName != nil }

    /// e.g. `Grupetto · 4F2A`.
    var savedBikeDisplayName: String? {
        guard let name = savedBikeName else { return nil }
        return BikeIdentity.displayName(name: name, grupettoID: savedBikeGrupettoID)
    }

    var hasFreshTelemetry: Bool { telemetry.hasAnyField }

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

    var isDemoPreview: Bool {
        #if DEBUG
        isDemoMode
        #else
        false
        #endif
    }

    /// Fresh merged snapshot, delivered only for packets that carried at least one measurement.
    var onTelemetry: ((BikeTelemetry) -> Void)?
    var onMachineStatus: ((FTMSMachineStatusEvent) -> Void)?
    var onRideLifecycle: ((BikeRideLifecycleEvent, Bool) -> Void)?
    /// The bike link dropped (disconnect, stall, Bluetooth off). Used to break sample intervals.
    var onLinkDown: (() -> Void)?
    private(set) var latestLifecycleEvent: BikeRideLifecycleEvent?
    /// Last FTMS/Cycling Power measurement packet (lifecycle/status packets don't count).
    private(set) var lastTelemetryPacketAt: Date?

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var peripheralsByID: [UUID: CBPeripheral] = [:]
    private var hrWriteCharacteristic: CBCharacteristic?
    private var rideLifecycleCharacteristic: CBCharacteristic?
    private var expectingInitialLifecycleRead: Bool = false
    private var latestBpm: Int?
    private var latestBpmAt: Date?
    private var lastHeartRateWriteAt: Date?
    private var keepaliveTimer: Timer?
    private var linkTimer: Timer?
    private var scanTimeoutTimer: Timer?
    private var scanDeadline: Date?
    private var idleConnectedTimer: Timer?
    private var idleConnectedDeadline: Date?
    private var serialAdoptWorkItem: DispatchWorkItem?
    private var connectTimeoutWorkItem: DispatchWorkItem?
    private var lastAnyPacketAt: Date?
    private var playedLockHaptic: Bool = false
    private var store = LiveTelemetryStore()
    private var selfCancelledLinks = SelfCancelledLinks()
    private var failedConnectedCheckIDs: Set<UUID> = []
    private var connectingFromConnectedCheck: Bool = false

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

    private func updateSavedBikeMetadata(id: UUID? = nil, name: String, grupettoID: String? = nil) {
        if let id {
            savedBikeID = id
        }
        let isGeneric = name.caseInsensitiveCompare(DiscoveredBike.genericName) == .orderedSame
        if !isGeneric || savedBikeName == nil {
            savedBikeName = name
            UserDefaults.standard.set(name, forKey: Self.savedBikeNameKey)
        }
        if let exact = BikeIdentity.normalizedGrupettoID(grupettoID) {
            savedBikeGrupettoID = exact
            UserDefaults.standard.set(exact, forKey: Self.savedBikeGrupettoIDKey)
            savedBikeIsGrupetto = true
        } else if name.localizedCaseInsensitiveContains("grupetto") {
            savedBikeIsGrupetto = true
        }
    }

    override init() {
        super.init()
        savedBikeName = UserDefaults.standard.string(forKey: Self.savedBikeNameKey)
        savedBikeGrupettoID = BikeIdentity.normalizedGrupettoID(
            UserDefaults.standard.string(forKey: Self.savedBikeGrupettoIDKey)
        )
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-demoScreen") {
            isDemoMode = true
            isIdlePaused = true
        }
        #endif
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - Scanning & Connecting

    func startScanning() {
        guard central.state == .poweredOn else { return }
        guard peripheral == nil else { return }
        isIdlePaused = false
        scanTimedOut = false

        serialAdoptWorkItem?.cancel()
        serialAdoptWorkItem = nil
        // Drop peripherals from prior scans/connections so a rotated Grupetto BLE address
        // cannot be shadowed by its dead pre-rotation UUID in `scheduleSerialAdoption()`.
        discoveredBikes.removeAll()
        peripheralsByID.removeAll()

        // Preserve any active 30 s scan deadline across internal connect-failure retries so
        // failed connects cannot reset the idle scan budget indefinitely.
        if !isWorkoutActive {
            if scanDeadline != nil {
                refreshScanCountdown()
                if scanTimedOut { return }
            } else {
                scheduleIdleTimeoutIfNeeded()
            }
        }

        if !isPickingBike, savedBikeID != nil || savedBikeGrupettoID != nil,
           let (existing, adopted) = matchingConnectedPeripheral() {
            if adopted {
                updateSavedBikeMetadata(id: existing.identifier, name: savedBikeName ?? "Grupetto")
            }
            connect(to: existing, displayName: savedBikeName ?? existing.name ?? "Bike", fromConnectedCheck: true)
            return
        }
        // Note: Do NOT blindly call retrievePeripherals + connect() without scanning.
        // Android BLE servers (e.g. Peloton/Grupetto) rotate their BLE address on restart
        // or every ~15 minutes, turning the cached UUID into a 30-second black hole.

        isScanning = true
        beginCoreBluetoothScan()
    }

    /// Finds the saved bike among peripherals the system already has connected.
    /// Returns `adopted = true` when it is a rotated UUID matched by exact, unique Grupetto serial.
    private func matchingConnectedPeripheral() -> (CBPeripheral, adopted: Bool)? {
        let alreadyConnected = central.retrieveConnectedPeripherals(withServices: [
            Self.ftmsServiceUUID,
            Self.cyclingPowerServiceUUID
        ]).filter { !failedConnectedCheckIDs.contains($0.identifier) }
        let candidates = alreadyConnected.map {
            BikeIdentity.Candidate(id: $0.identifier, grupettoID: BikeIdentity.grupettoID(fromName: $0.name))
        }
        switch BikeIdentity.match(savedID: savedBikeID, savedGrupettoID: savedBikeGrupettoID, candidates: candidates) {
        case .exactID(let id):
            return alreadyConnected.first { $0.identifier == id }.map { ($0, false) }
        case .adoptRotated(let id):
            return alreadyConnected.first { $0.identifier == id }.map { ($0, true) }
        case .none:
            return nil
        }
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
        isIdlePaused = true
        failedConnectedCheckIDs.removeAll()
        stopScanning()
        stopScanCountdown()
        stopIdleConnectedTimeout()
        if let active = peripheral {
            cancelLink(active)
        }
        resetConnection(rescan: false)
    }

    func resumeIfNeeded(restartIfTimedOut: Bool = false) {
        refreshScanCountdown()
        let shouldRestart = isIdlePaused
            || (restartIfTimedOut && scanTimedOut)
            || (!isConnected && !isConnecting && !isScanning && !scanTimedOut)
        if shouldRestart {
            isIdlePaused = false
            scanTimedOut = false
            failedConnectedCheckIDs.removeAll()
            stopScanCountdown()
            guard central.state == .poweredOn else { return }
            if let active = peripheral, !isConnected {
                cancelLink(active)
                resetConnection(rescan: false)
            }
            startScanning()
        } else if isScanning && !isConnected && !scanTimedOut {
            guard central.state == .poweredOn else { return }
            // Re-kick active foreground scanning after wrist-down (.inactive) without resetting the
            // wall-clock 30s countdown, since watchOS throttles scan-response/duplicate delivery while dimmed.
            if !isPickingBike, let (existing, adopted) = matchingConnectedPeripheral() {
                if adopted {
                    updateSavedBikeMetadata(id: existing.identifier, name: savedBikeName ?? "Grupetto")
                }
                connect(to: existing, displayName: savedBikeName ?? existing.name ?? "Bike", fromConnectedCheck: true)
                return
            }
            beginCoreBluetoothScan()
        } else if isConnected && !isWorkoutActive {
            scheduleIdleConnectedTimeoutIfNeeded()
        }
    }

    /// Reconnect / Scan Again.
    func retryScan() {
        scanTimedOut = false
        isIdlePaused = false
        failedConnectedCheckIDs.removeAll()
        stopScanCountdown()
        if let active = peripheral, !isConnected {
            cancelLink(active)
            resetConnection(rescan: false)
        }
        startScanning()
    }

    /// Opens the bike picker (Switch Bike, or first-run selection from the Action Button).
    func beginBikeSwitch() {
        if let active = peripheral {
            cancelLink(active)
        }
        discoveredBikes.removeAll()
        peripheralsByID.removeAll()
        failedConnectedCheckIDs.removeAll()
        stopScanCountdown()
        isPickingBike = true
        scanTimedOut = false
        isIdlePaused = false
        resetConnection(rescan: true)
    }

    func cancelBikeSwitch() {
        isPickingBike = false
        failedConnectedCheckIDs.removeAll()
        stopScanning()
        stopScanCountdown()
        if hasSavedBike {
            startScanning()
        }
    }

    /// Removes the saved bike from this watch and keeps the picker open to choose another.
    func forgetSavedBike() {
        if let active = peripheral {
            cancelLink(active)
        }
        serialAdoptWorkItem?.cancel()
        serialAdoptWorkItem = nil
        savedBikeID = nil
        savedBikeIsGrupetto = false
        UserDefaults.standard.removeObject(forKey: Self.savedBikeNameKey)
        UserDefaults.standard.removeObject(forKey: Self.savedBikeGrupettoIDKey)
        savedBikeName = nil
        savedBikeGrupettoID = nil
        discoveredBikes.removeAll()
        peripheralsByID.removeAll()
        failedConnectedCheckIDs.removeAll()
        stopScanCountdown()
        isPickingBike = true
        scanTimedOut = false
        isIdlePaused = false
        resetConnection(rescan: true)
    }

    func selectBike(_ bike: DiscoveredBike) {
        guard let target = peripheralsByID[bike.id] else { return }
        // Explicit choice: replace identity entirely (never inherit a previous bike's serial).
        savedBikeGrupettoID = nil
        UserDefaults.standard.removeObject(forKey: Self.savedBikeGrupettoIDKey)
        savedBikeIsGrupetto = bike.isGrupetto
        savedBikeName = nil
        updateSavedBikeMetadata(id: bike.id, name: bike.name, grupettoID: bike.grupettoID)
        isPickingBike = false
        connect(to: target, displayName: bike.name)
    }

    func stopScanning() {
        serialAdoptWorkItem?.cancel()
        serialAdoptWorkItem = nil
        isScanning = false
        if central.isScanning {
            central.stopScan()
        }
    }

    // MARK: - Heart Rate Sharing

    /// Forwards live BPM to the bike. Ignored unless keepalive is active (riding, not paused).
    func sendHeartRate(_ bpm: Int) {
        guard keepaliveTimer != nil, bpm >= 25, bpm <= 250 else { return }
        latestBpm = bpm
        latestBpmAt = Date()
        writeCurrentHeartRate()
    }

    func startKeepalive() {
        keepaliveTimer?.invalidate()
        keepaliveTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            self?.writeCurrentHeartRate()
        }
    }

    /// Stops sharing and forgets the last BPM so nothing stale is sent after pause/end.
    func stopKeepalive() {
        keepaliveTimer?.invalidate()
        keepaliveTimer = nil
        latestBpm = nil
        latestBpmAt = nil
        lastHeartRateWriteAt = nil
        if isSendingHeartRate { isSendingHeartRate = false }
    }

    private func writeCurrentHeartRate() {
        guard let bpm = latestBpm, let at = latestBpmAt,
              Date().timeIntervalSince(at) <= Self.heartRateStaleSeconds else {
            latestBpm = nil
            latestBpmAt = nil
            refreshHeartRateSharing(now: Date())
            return
        }
        guard let peripheral = peripheral,
              peripheral.state == .connected,
              let char = hrWriteCharacteristic else { return }
        let payload = Data([0x00, UInt8(clamping: bpm)])
        let writeType: CBCharacteristicWriteType =
            char.properties.contains(.writeWithoutResponse) ? .withoutResponse : .withResponse
        peripheral.writeValue(payload, for: char, type: writeType)
        lastHeartRateWriteAt = Date()
        refreshHeartRateSharing(now: Date())
    }

    private func refreshHeartRateSharing(now: Date) {
        let sending = hrInputReady && isConnected
            && lastHeartRateWriteAt.map { now.timeIntervalSince($0) <= Self.heartRateSharingWindowSeconds } == true
        if sending != isSendingHeartRate { isSendingHeartRate = sending }
    }

    // MARK: - Timers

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
            connectTimeoutWorkItem?.cancel()
            connectTimeoutWorkItem = nil
            connectingFromConnectedCheck = false
            if let pending = peripheral {
                cancelLink(pending)
                peripheral = nil
            }
            isConnecting = false
            scanTimedOut = true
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

    /// Cancels a link we are abandoning ourselves so its late disconnect callback is ignored.
    private func cancelLink(_ target: CBPeripheral) {
        selfCancelledLinks.markCancelled(target.identifier)
        central.cancelPeripheralConnection(target)
    }

    private func connect(to target: CBPeripheral, displayName: String, fromConnectedCheck: Bool = false) {
        connectTimeoutWorkItem?.cancel()
        peripheral = target
        target.delegate = self
        bikeName = displayName
        connectingFromConnectedCheck = fromConnectedCheck
        stopScanning()
        isConnecting = true
        central.connect(target, options: nil)

        // Guard against a rotated Android BLE address wedging central.connect() indefinitely.
        let timeout = DispatchWorkItem { [weak self] in
            guard let self, self.peripheral?.identifier == target.identifier, !self.isConnected else { return }
            if self.connectingFromConnectedCheck {
                self.failedConnectedCheckIDs.insert(target.identifier)
            }
            self.cancelLink(target)
            self.resetConnection(rescan: !self.isIdlePaused)
        }
        connectTimeoutWorkItem = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + 8.0, execute: timeout)
    }

    /// 1 Hz while connected: expires stale fields, settles layout, updates HR-sharing state, and
    /// reconnects a stalled link.
    private func startLinkTimer() {
        linkTimer?.invalidate()
        lastAnyPacketAt = Date()
        linkTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            guard let self, self.isConnected, let peripheral = self.peripheral else { return }
            let now = Date()
            self.store.settleLayoutIfDue(now: now)
            self.publishTelemetry(now: now)
            self.refreshHeartRateSharing(now: now)
            if let last = self.lastAnyPacketAt, now.timeIntervalSince(last) > Self.linkStallSeconds {
                self.cancelLink(peripheral)
                self.resetConnection(rescan: !self.isIdlePaused)
            }
        }
    }

    private func publishTelemetry(now: Date) {
        let snapshot = store.snapshot(now: now)
        if snapshot != telemetry { telemetry = snapshot }
        let rolling = store.rollingPower(now: now)
        if rolling != powerRolling3s { powerRolling3s = rolling }
        if store.stripLayout != stripLayout { stripLayout = store.stripLayout }
    }

    private func resetConnection(rescan: Bool) {
        let wasLinked = isConnected || isConnecting
        connectTimeoutWorkItem?.cancel()
        connectTimeoutWorkItem = nil
        connectingFromConnectedCheck = false
        linkTimer?.invalidate()
        linkTimer = nil
        stopIdleConnectedTimeout()
        lastAnyPacketAt = nil
        lastTelemetryPacketAt = nil
        playedLockHaptic = false
        isConnected = false
        isConnecting = false
        hrInputReady = false
        lastHeartRateWriteAt = nil
        isSendingHeartRate = false
        rideLifecycleReady = false
        hrWriteCharacteristic = nil
        rideLifecycleCharacteristic = nil
        expectingInitialLifecycleRead = false
        peripheral = nil
        bikeName = nil
        // Keep the settled strip layout through a mid-ride reconnect so the Metrics page never shifts.
        store.reset(keepLayout: isWorkoutActive)
        telemetry = BikeTelemetry()
        powerRolling3s = nil
        stripLayout = store.stripLayout
        if wasLinked { onLinkDown?() }
        if rescan && !isIdlePaused {
            startScanning()
        }
    }

    private func upsertDiscovered(_ discovered: CBPeripheral, bike: DiscoveredBike) {
        peripheralsByID[discovered.identifier] = discovered
        let updated = BikeIdentity.upsert(bike, into: discoveredBikes)
        if updated != discoveredBikes {
            discoveredBikes = updated
        }
    }

    /// After seeing the saved serial on a new UUID, wait briefly in case the exact UUID also answers,
    /// then adopt only if the serial match is still exact and unique.
    private func scheduleSerialAdoption() {
        guard serialAdoptWorkItem == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.serialAdoptWorkItem = nil
            guard self.peripheral == nil, !self.isPickingBike, !self.isIdlePaused else { return }
            let candidates = self.discoveredBikes.map {
                BikeIdentity.Candidate(id: $0.id, grupettoID: $0.grupettoID)
            }
            let decision = BikeIdentity.match(
                savedID: self.savedBikeID,
                savedGrupettoID: self.savedBikeGrupettoID,
                candidates: candidates
            )
            switch decision {
            case .exactID(let id), .adoptRotated(let id):
                guard let target = self.peripheralsByID[id],
                      let bike = self.discoveredBikes.first(where: { $0.id == id }) else { return }
                self.updateSavedBikeMetadata(id: id, name: bike.name, grupettoID: bike.grupettoID)
                self.connect(to: target, displayName: bike.name)
            case .none:
                break // Ambiguous or no exact serial: require explicit selection.
            }
        }
        serialAdoptWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }
}

extension BikeBleBridge: CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        #if DEBUG
        if isDemoMode { return }
        #endif
        switch central.state {
        case .poweredOn:
            bluetooth = .poweredOn
            if !isIdlePaused {
                startScanning()
            }
        case .unauthorized:
            bluetooth = .unauthorized
            radioUnavailable()
        case .poweredOff:
            bluetooth = .poweredOff
            radioUnavailable()
        case .unsupported:
            bluetooth = .unsupported
            radioUnavailable()
        case .resetting, .unknown:
            bluetooth = .unknown
        @unknown default:
            bluetooth = .unknown
        }
    }

    private func radioUnavailable() {
        stopScanning()
        stopScanCountdown()
        scanTimedOut = false
        resetConnection(rescan: false)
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
        let grupettoID = BikeIdentity.grupettoID(
            fromManufacturerData: advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data
        ) ?? BikeIdentity.grupettoID(fromName: cleanName)

        let displayName: String
        if !cleanName.isEmpty && BikeIdentity.grupettoID(fromName: cleanName) == nil {
            displayName = cleanName
        } else if grupettoID != nil {
            displayName = "Grupetto"
        } else {
            displayName = DiscoveredBike.genericName
        }

        upsertDiscovered(
            discovered,
            bike: DiscoveredBike(id: discovered.identifier, name: displayName, rssi: rssiVal, grupettoID: grupettoID)
        )

        if peripheral != nil || isPickingBike { return }

        if let targetID = savedBikeID, discovered.identifier == targetID {
            serialAdoptWorkItem?.cancel()
            serialAdoptWorkItem = nil
            // Same UUID: learn the exact serial if this bike advertises one (upgrades older saves).
            updateSavedBikeMetadata(name: displayName, grupettoID: grupettoID)
            let shownName = displayName == DiscoveredBike.genericName ? (savedBikeName ?? displayName) : displayName
            connect(to: discovered, displayName: shownName)
        } else if BikeIdentity.serialsMatch(grupettoID, savedBikeGrupettoID) {
            // Likely the same Grupetto bike after a BLE address rotation: exact serial only.
            scheduleSerialAdoption()
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect connected: CBPeripheral) {
        selfCancelledLinks.didConnect(connected.identifier)
        connectTimeoutWorkItem?.cancel()
        connectTimeoutWorkItem = nil
        connectingFromConnectedCheck = false
        failedConnectedCheckIDs.removeAll()
        if isIdlePaused && !isWorkoutActive {
            cancelLink(connected)
            resetConnection(rescan: false)
            return
        }
        stopScanCountdown()
        scanTimedOut = false
        isConnecting = false
        isConnected = true
        startLinkTimer()
        scheduleIdleConnectedTimeoutIfNeeded()
        var serviceUUIDs = [
            Self.ftmsServiceUUID,
            Self.cyclingPowerServiceUUID,
            Self.hrInputServiceUUID
        ]
        if savedBikeGrupettoID == nil {
            serviceUUIDs.append(Self.deviceInfoServiceUUID)
        }
        connected.discoverServices(serviceUUIDs)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard !selfCancelledLinks.consumeDisconnect(peripheral.identifier) else { return }
        guard peripheral.identifier == self.peripheral?.identifier else { return }
        if connectingFromConnectedCheck {
            failedConnectedCheckIDs.insert(peripheral.identifier)
        }
        guard !isIdlePaused else {
            resetConnection(rescan: false)
            return
        }
        resetConnection(rescan: true)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        // We already reset for a link we cancelled; its late report must not tear down a newer connect.
        guard !selfCancelledLinks.consumeDisconnect(peripheral.identifier) else { return }
        guard peripheral.identifier == self.peripheral?.identifier || self.peripheral == nil else { return }
        guard !isIdlePaused, !isPickingBike else {
            if isIdlePaused {
                resetConnection(rescan: false)
            }
            return
        }
        // Mid-ride the workout keeps recording; this just reconnects.
        resetConnection(rescan: true)
    }
}

extension BikeBleBridge: CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard peripheral === self.peripheral, error == nil, let services = peripheral.services else { return }
        let hasHrInput = services.contains { $0.uuid == Self.hrInputServiceUUID }
        for service in services {
            switch service.uuid {
            case Self.ftmsServiceUUID:
                peripheral.discoverCharacteristics([Self.indoorBikeDataUUID, Self.ftmsMachineStatusUUID], for: service)
            case Self.cyclingPowerServiceUUID:
                peripheral.discoverCharacteristics([Self.cyclingPowerMeasurementUUID], for: service)
            case Self.hrInputServiceUUID:
                savedBikeIsGrupetto = true
                peripheral.discoverCharacteristics([Self.hrInputWriteUUID, Self.rideLifecycleUUID], for: service)
            case Self.deviceInfoServiceUUID where hasHrInput && savedBikeGrupettoID == nil:
                peripheral.discoverCharacteristics([Self.serialNumberStringUUID], for: service)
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
                playLockHapticIfIdle()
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
            case Self.serialNumberStringUUID:
                if savedBikeGrupettoID == nil, char.properties.contains(.read) {
                    peripheral.readValue(for: char)
                }
            default:
                break
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard peripheral === self.peripheral else { return }
        hrInputReady = false
        isSendingHeartRate = false
        rideLifecycleReady = false
        hrWriteCharacteristic = nil
        rideLifecycleCharacteristic = nil
        expectingInitialLifecycleRead = false
        var serviceUUIDs = [
            Self.ftmsServiceUUID,
            Self.cyclingPowerServiceUUID,
            Self.hrInputServiceUUID
        ]
        if savedBikeGrupettoID == nil {
            serviceUUIDs.append(Self.deviceInfoServiceUUID)
        }
        peripheral.discoverServices(serviceUUIDs)
    }

    /// Idle connection confirmation. Mid-ride, WorkoutManager plays the recovery cue instead, and
    /// only once valid parsed telemetry resumes.
    private func playLockHapticIfIdle() {
        guard !playedLockHaptic else { return }
        playedLockHaptic = true
        if !isWorkoutActive {
            WKInterfaceDevice.current().play(.success)
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard peripheral === self.peripheral, error == nil, let data = characteristic.value else { return }
        let now = Date()
        lastAnyPacketAt = now

        if characteristic.uuid == Self.indoorBikeDataUUID,
           let parsed = FTMSParser.parseIndoorBikeData(data, receivedAt: now) {
            store.ingestFTMS(parsed, at: now)
            deliverTelemetry(packetHadFields: parsed.hasAnyField, now: now)
        } else if characteristic.uuid == Self.cyclingPowerMeasurementUUID,
                  let watts = FTMSParser.parseCyclingPowerWatts(data) {
            store.ingestCyclingPower(watts: watts, at: now)
            deliverTelemetry(packetHadFields: true, now: now)
        } else if characteristic.uuid == Self.ftmsMachineStatusUUID,
                  let statusEvent = FTMSParser.parseMachineStatus(data) {
            onMachineStatus?(statusEvent)
        } else if characteristic.uuid == Self.rideLifecycleUUID,
                  let lifecycleEvent = FTMSParser.parseRideLifecycle(data) {
            let isInitial = expectingInitialLifecycleRead
            expectingInitialLifecycleRead = false
            latestLifecycleEvent = lifecycleEvent
            onRideLifecycle?(lifecycleEvent, isInitial)
        } else if characteristic.uuid == Self.serialNumberStringUUID {
            if savedBikeGrupettoID == nil,
               savedBikeIsGrupetto,
               let raw = String(data: data, encoding: .utf8),
               let grupettoID = BikeIdentity.grupettoID(fromDeviceInfoSerial: raw) {
                updateSavedBikeMetadata(
                    id: peripheral.identifier,
                    name: bikeName ?? savedBikeName ?? "Grupetto",
                    grupettoID: grupettoID
                )
            }
        }
    }

    private func deliverTelemetry(packetHadFields: Bool, now: Date) {
        publishTelemetry(now: now)
        guard packetHadFields else { return }
        lastTelemetryPacketAt = now
        playLockHapticIfIdle()
        onTelemetry?(telemetry)
    }
}
