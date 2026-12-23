import AppIntents
import Foundation

enum RideStyle: String, AppEnum {
    case indoorCycling

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        "Workout"
    }

    static var caseDisplayRepresentations: [RideStyle: DisplayRepresentation] {
        [
            .indoorCycling: DisplayRepresentation(
                title: "Indoor Cycling",
                image: .init(systemName: "figure.indoor.cycle")
            )
        ]
    }
}

struct StartRideIntent: StartWorkoutIntent {
    static var title: LocalizedStringResource = "Start Indoor Cycling"
    static var openAppWhenRun: Bool = true

    @Parameter(title: "Workout")
    var workoutStyle: RideStyle

    init() {
        self.workoutStyle = .indoorCycling
    }

    init(style: RideStyle) {
        self.workoutStyle = style
    }

    static var suggestedWorkouts: [StartRideIntent] {
        [StartRideIntent(style: .indoorCycling)]
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: "Indoor Cycling",
            image: .init(systemName: "figure.indoor.cycle")
        )
    }

    /// First-ever launch with no saved bike opens bike selection instead of starting an unconnected
    /// ride. The Action Button is only re-mapped to Pause once the workout is confirmed running.
    @MainActor
    func perform() async throws -> some IntentResult {
        let isRunning = await WorkoutManager.shared.startRideFromIntent()
        if isRunning {
            return .result(actionButtonIntent: PauseRideIntent())
        }
        return .result()
    }
}

struct PauseRideIntent: PauseWorkoutIntent {
    static var title: LocalizedStringResource = "Pause Ride"

    @MainActor
    func perform() async throws -> some IntentResult {
        let manager = WorkoutManager.shared
        manager.pause()
        guard manager.isRunning else { return .result() }
        if manager.isPaused {
            return .result(actionButtonIntent: ResumeRideIntent())
        }
        return .result(actionButtonIntent: PauseRideIntent())
    }
}

struct ResumeRideIntent: ResumeWorkoutIntent {
    static var title: LocalizedStringResource = "Resume Ride"

    @MainActor
    func perform() async throws -> some IntentResult {
        let manager = WorkoutManager.shared
        manager.resume()
        guard manager.isRunning else { return .result() }
        if manager.isPaused {
            return .result(actionButtonIntent: ResumeRideIntent())
        }
        return .result(actionButtonIntent: PauseRideIntent())
    }
}
