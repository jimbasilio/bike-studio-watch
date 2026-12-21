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
                if workoutManager.lastSummary == nil {
                    bleBridge.resumeIfNeeded()
                }
            case .background:
                if !workoutManager.isRunning {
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
    static var requestedDemoScreen: String? {
        let args = ProcessInfo.processInfo.arguments
        guard let idx = args.firstIndex(of: "-demoScreen"), idx + 1 < args.count else {
            return nil
        }
        return args[idx + 1]
    }

    @MainActor
    private static func applyDemoScreenIfRequested() {
        guard let screen = requestedDemoScreen else { return }
        let ble = BikeBleBridge.shared
        let workout = WorkoutManager.shared
        ble.isDemoMode = true
        ble.stopScanning()

        switch screen {
        case "searching":
            workout.isRunning = false
            workout.lastSummary = nil
            ble.isPickingBike = true
            ble.discoveredBikes = []
            ble.isConnected = false
            ble.hrInputReady = false
            ble.scanTimedOut = false
            ble.savedBikeName = nil
            ble.bikeName = nil
            ble.isScanning = true
            ble.scanSecondsRemaining = 24
        case "picker":
            workout.isRunning = false
            workout.lastSummary = nil
            ble.isPickingBike = true
            ble.isConnected = false
            ble.scanTimedOut = false
            ble.isScanning = true
            ble.scanSecondsRemaining = 24
            ble.discoveredBikes = [
                DiscoveredBike(id: UUID(), name: "Grupetto", rssi: -52),
                DiscoveredBike(id: UUID(), name: "KICKR BIKE", rssi: -74)
            ]
        case "ready":
            workout.isRunning = false
            workout.lastSummary = nil
            ble.isPickingBike = false
            ble.isConnected = true
            ble.hrInputReady = true
            ble.scanTimedOut = false
            ble.isScanning = false
            ble.savedBikeName = "Grupetto"
            ble.bikeName = "Grupetto"
            ble.telemetry = BikeTelemetry(speedKmh: 31.4, cadenceRpm: 84, resistance: 42, watts: 162)
            ble.powerRolling3s = 162
        case "metrics", "controls":
            workout.isRunning = true
            workout.isPaused = false
            workout.lastSummary = nil
            workout.elapsedSeconds = 28 * 60 + 14
            workout.heartRateBpm = 148
            workout.activeCalories = 342
            ble.isPickingBike = false
            ble.isConnected = true
            ble.hrInputReady = true
            ble.savedBikeName = "Grupetto"
            ble.bikeName = "Grupetto"
            ble.telemetry = BikeTelemetry(speedKmh: 33.8, cadenceRpm: 86, resistance: 44, watts: 184)
            ble.powerRolling3s = 184
        case "summary":
            workout.isRunning = false
            workout.lastSummary = RideSummary(
                durationSeconds: 30 * 60,
                avgWatts: 176,
                maxWatts: 294,
                avgHeartRate: 146,
                distanceMiles: 10.42,
                activeCalories: 368,
                effortScore: 7
            )
        default:
            break
        }
    }
    #endif
}
