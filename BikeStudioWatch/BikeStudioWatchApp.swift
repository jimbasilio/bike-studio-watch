import SwiftUI

@main
struct BikeStudioWatchApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @StateObject private var bleBridge = BikeBleBridge.shared
    @StateObject private var workoutManager = WorkoutManager.shared

    init() {
        StartRideIntent.invalidateSuggestedWorkouts()
    }

    var body: some Scene {
        WindowGroup {
            ContentView(workout: workoutManager, ble: bleBridge)
        }
        .onChange(of: scenePhase) { _, newPhase in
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
}
