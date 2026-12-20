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

    func perform() async throws -> some IntentResult {
        await WorkoutManager.shared.startRide()
        return .result(actionButtonIntent: PauseRideIntent())
    }
}

struct PauseRideIntent: PauseWorkoutIntent {
    static var title: LocalizedStringResource = "Pause Ride"

    func perform() async throws -> some IntentResult {
        await WorkoutManager.shared.pause()
        return .result(actionButtonIntent: ResumeRideIntent())
    }
}

struct ResumeRideIntent: ResumeWorkoutIntent {
    static var title: LocalizedStringResource = "Resume Ride"

    func perform() async throws -> some IntentResult {
        await WorkoutManager.shared.resume()
        return .result(actionButtonIntent: PauseRideIntent())
    }
}
