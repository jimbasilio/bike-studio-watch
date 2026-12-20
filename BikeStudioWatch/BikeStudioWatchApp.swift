import SwiftUI

@main
struct BikeStudioWatchApp: App {
    @StateObject private var bleBridge = BikeBleBridge.shared
    @StateObject private var workoutManager = WorkoutManager.shared

    init() {
        StartRideIntent.invalidateSuggestedWorkouts()
    }

    var body: some Scene {
        WindowGroup {
            ContentView(workout: workoutManager, ble: bleBridge)
        }
    }
}
