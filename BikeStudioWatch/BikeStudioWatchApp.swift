import SwiftUI

@main
struct BikeStudioWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var bleBridge = BikeBleBridge.shared
    @StateObject private var workoutManager = WorkoutManager.shared

    init() {
        StartRideIntent.invalidateSuggestedWorkouts()
        #if DEBUG
        Self.applyDemoScreenIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            ContentView(workout: workoutManager, ble: bleBridge)
        }
        .onChange(of: scenePhase) { _, newPhase in
            #if DEBUG
            if bleBridge.isDemoMode { return }
            #endif
            switch newPhase {
            case .active:
                if workoutManager.lastSummary == nil && workoutManager.finishPhase == nil {
                    bleBridge.resumeIfNeeded()
                }
            case .background:
                if !workoutManager.isRunning && workoutManager.finishPhase == nil {
                    bleBridge.pauseIdleRadio()
                }
            case .inactive:
                break
            @unknown default:
                break
            }
        }
    }

    #if DEBUG
    static var requestedDemoScreen: String? { launchArgument("-demoScreen") }

    private static func launchArgument(_ name: String) -> String? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: name), idx + 1 < args.count else {
            return nil
        }
        return args[idx + 1]
    }

    /// Stages deterministic screens for `scripts/capture-screenshots.sh`:
    /// searching, ready, picker, timeout, metrics, disconnected, controls, end, summary.
    /// `-demoBikeName <name>` stages a standard Bluetooth bike (no heart rate sharing) instead of
    /// Grupetto, so App Store screenshots don't show another product's name.
    @MainActor
    private static func applyDemoScreenIfRequested() {
        guard let screen = requestedDemoScreen else { return }
        let ble = BikeBleBridge.shared
        let workout = WorkoutManager.shared
        ble.isDemoMode = true
        ble.stopScanning()

        // Common baseline: Bluetooth on, nothing in flight.
        ble.bluetooth = .poweredOn
        ble.isIdlePaused = false
        ble.isConnected = false
        ble.isConnecting = false
        ble.isScanning = false
        ble.scanTimedOut = false
        ble.scanSecondsRemaining = 0
        ble.isPickingBike = false
        ble.hrInputReady = false
        ble.isSendingHeartRate = false
        ble.discoveredBikes = []
        ble.telemetry = BikeTelemetry()
        ble.powerRolling3s = nil
        ble.stripLayout = nil
        workout.isRunning = false
        workout.lastSummary = nil
        workout.errorMessage = nil

        let grupettoID = "GRUP-PLTN7C1E4F2A"
        let standardBikeName = launchArgument("-demoBikeName")
        let demoBikeName = standardBikeName ?? "Grupetto"
        let sharesHeartRate = standardBikeName == nil
        let liveTelemetry = BikeTelemetry(speedKmh: 33.8, cadenceRpm: 86, resistance: 44, watts: 184, receivedAt: Date())

        func stageSavedBike() {
            ble.savedBikeName = demoBikeName
            ble.savedBikeGrupettoID = standardBikeName == nil ? grupettoID : nil
        }

        func stageRide() {
            stageSavedBike()
            workout.isRunning = true
            workout.isPaused = false
            workout.elapsedSeconds = 28 * 60 + 14
            workout.heartRateBpm = 148
            workout.isHeartRateFresh = true
            workout.activeCalories = 342
            workout.distanceMeters = 16_770
            workout.hasDistanceData = true
            ble.isConnected = true
            ble.hrInputReady = sharesHeartRate
            ble.isSendingHeartRate = sharesHeartRate
            ble.bikeName = demoBikeName
            ble.telemetry = liveTelemetry
            ble.powerRolling3s = 184
            ble.stripLayout = .full
        }

        switch screen {
        case "searching":
            ble.savedBikeName = nil
            ble.savedBikeGrupettoID = nil
            ble.bikeName = nil
            ble.isPickingBike = true
            ble.isScanning = true
            ble.scanSecondsRemaining = 24
        case "picker":
            ble.savedBikeName = nil
            ble.savedBikeGrupettoID = nil
            ble.isPickingBike = true
            ble.isScanning = true
            ble.scanSecondsRemaining = 24
            ble.discoveredBikes = [
                DiscoveredBike(id: UUID(), name: "Grupetto", rssi: -52, grupettoID: grupettoID),
                DiscoveredBike(id: UUID(), name: "KICKR BIKE", rssi: -68),
                DiscoveredBike(id: UUID(), name: "IC4 Bike", rssi: -81)
            ]
        case "timeout":
            stageSavedBike()
            ble.bikeName = nil
            ble.scanTimedOut = true
        case "ready":
            stageSavedBike()
            ble.isConnected = true
            ble.hrInputReady = sharesHeartRate
            ble.bikeName = demoBikeName
            ble.telemetry = BikeTelemetry(speedKmh: 31.4, cadenceRpm: 84, resistance: 42, watts: 162, receivedAt: Date())
            ble.powerRolling3s = 162
            ble.stripLayout = .full
        case "metrics", "controls", "end":
            stageRide()
        case "autosave":
            stageRide()
            workout.isPaused = true
            workout.autoEndBanner = AutoEndBannerState(
                kind: .bikeFinished(source: .openRide, isDiscardedOnBike: false),
                deadline: Date().addingTimeInterval(15)
            )
        case "disconnected":
            stageRide()
            ble.isConnected = false
            ble.isScanning = true
            ble.hrInputReady = false
            ble.isSendingHeartRate = false
            ble.bikeName = nil
            ble.telemetry = BikeTelemetry()
            ble.powerRolling3s = nil
            workout.isBikeLinkLost = true
        case "summary":
            stageSavedBike()
            workout.lastSummary = RideSummary(
                durationSeconds: 30 * 60,
                avgWatts: 176,
                maxWatts: 294,
                avgHeartRate: 146,
                distanceMeters: 16_770,
                activeCalories: 368,
                estimatedEffort: 7,
                supportsEffort: true
            )
        default:
            break
        }
    }
    #endif
}
