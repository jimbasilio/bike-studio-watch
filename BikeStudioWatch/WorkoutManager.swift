import Foundation
import HealthKit
import WatchKit

struct RideSummary: Identifiable {
    let id = UUID()
    let durationSeconds: TimeInterval
    let avgWatts: Int?
    let maxWatts: Int?
    let avgHeartRate: Int?
    let distanceMiles: Double
    let activeCalories: Int
    var effortScore: Int? = nil
}

@MainActor
final class WorkoutManager: NSObject, ObservableObject {
    static let shared = WorkoutManager(bleBridge: BikeBleBridge.shared)

    @Published var isRunning: Bool = false
    @Published var isPaused: Bool = false
    @Published var isEnding: Bool = false
    @Published var heartRateBpm: Int = 0
    @Published var activeCalories: Double = 0
    @Published var distanceMeters: Double = 0
    @Published var elapsedSeconds: TimeInterval = 0
    @Published var lastSummary: RideSummary? = nil
    @Published var errorMessage: String? = nil

    let bleBridge: BikeBleBridge

    private let healthStore = HKHealthStore()
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var elapsedTimer: Timer?
    private var lastSampleWriteAt: Date?
    private var wattsSum: Double = 0
    private var wattsCount: Int = 0
    private var maxWattsSeen: Double = 0
    private var hrSum: Int = 0
    private var hrCount: Int = 0
    private var maxHrSeen: Int = 0
    private var lastSavedWorkout: HKWorkout?
    private var lastEffortSample: HKQuantitySample?
    private var desiredEffortScore: Int?
    private var isSyncingEffort: Bool = false

    init(bleBridge: BikeBleBridge) {
        self.bleBridge = bleBridge
        super.init()
        bleBridge.onTelemetry = { [weak self] telemetry in
            Task { @MainActor in
                self?.recordBikeTelemetry(telemetry)
            }
        }
    }

    func requestAuthorization() async -> Bool {
        guard HKHealthStore.isHealthDataAvailable() else {
            errorMessage = "HealthKit unavailable"
            return false
        }
        var shareTypes: Set<HKSampleType> = [
            HKObjectType.workoutType(),
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.cyclingPower),
            HKQuantityType(.cyclingCadence),
            HKQuantityType(.cyclingSpeed),
            HKQuantityType(.distanceCycling),
        ]
        var readTypes: Set<HKObjectType> = [
            HKQuantityType(.heartRate),
            HKQuantityType(.activeEnergyBurned),
            HKQuantityType(.cyclingPower),
            HKQuantityType(.cyclingCadence),
            HKQuantityType(.cyclingSpeed),
            HKQuantityType(.distanceCycling),
            HKCharacteristicType(.dateOfBirth),
        ]
        if #available(watchOS 11.0, *) {
            shareTypes.insert(HKQuantityType(.workoutEffortScore))
            readTypes.insert(HKQuantityType(.workoutEffortScore))
        }
        do {
            try await healthStore.requestAuthorization(toShare: shareTypes, read: readTypes)
            guard healthStore.authorizationStatus(for: HKObjectType.workoutType()) == .sharingAuthorized else {
                errorMessage = "Enable Health → Workouts in Settings"
                return false
            }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func startRide() async {
        guard !isRunning, !isEnding else { return }
        errorMessage = nil
        let authorized = await requestAuthorization()
        guard authorized else { return }

        let config = HKWorkoutConfiguration()
        config.activityType = .cycling
        config.locationType = .indoor

        do {
            let newSession = try HKWorkoutSession(healthStore: healthStore, configuration: config)
            let newBuilder = newSession.associatedWorkoutBuilder()
            newBuilder.dataSource = HKLiveWorkoutDataSource(healthStore: healthStore, workoutConfiguration: config)
            newSession.delegate = self
            newBuilder.delegate = self

            session = newSession
            builder = newBuilder
            heartRateBpm = 0
            activeCalories = 0
            distanceMeters = 0
            elapsedSeconds = 0
            lastSampleWriteAt = nil
            wattsSum = 0
            wattsCount = 0
            maxWattsSeen = 0
            hrSum = 0
            hrCount = 0
            maxHrSeen = 0
            lastSummary = nil
            lastSavedWorkout = nil
            lastEffortSample = nil
            desiredEffortScore = nil

            let start = Date()
            newSession.startActivity(with: start)
            try await newBuilder.beginCollection(at: start)

            isRunning = true
            isPaused = false
            bleBridge.isWorkoutActive = true
            WKInterfaceDevice.current().play(.start)
            if !bleBridge.isConnected {
                bleBridge.retryScan()
            }
            bleBridge.startKeepalive()
            startElapsedTimer()
        } catch {
            session?.end()
            session = nil
            builder = nil
            errorMessage = "Start failed: \(error.localizedDescription)"
        }
    }

    func pause() {
        guard let session, !isPaused else { return }
        session.pause()
        isPaused = true
        WKInterfaceDevice.current().play(.click)
    }

    func resume() {
        guard let session, isPaused else { return }
        session.resume()
        isPaused = false
        WKInterfaceDevice.current().play(.start)
    }

    func togglePause() {
        if isPaused {
            resume()
        } else {
            pause()
        }
    }

    func endRide(save: Bool) async {
        guard !isEnding else { return }
        isEnding = true
        defer { isEnding = false }

        elapsedTimer?.invalidate()
        elapsedTimer = nil
        bleBridge.isWorkoutActive = false
        bleBridge.stopKeepalive()

        let activeSession = session
        let activeBuilder = builder
        session = nil
        builder = nil
        isPaused = false

        let finalDuration = activeBuilder?.elapsedTime ?? elapsedSeconds
        let finalDistanceMiles = distanceMeters / 1609.344
        let finalCalories = Int(activeCalories.rounded())
        let finalAvgW = wattsCount > 0 ? Int((wattsSum / Double(wattsCount)).rounded()) : nil
        let finalMaxW = wattsCount > 0 ? Int(maxWattsSeen.rounded()) : nil
        let finalAvgHr = hrCount > 0 ? Int((Double(hrSum) / Double(hrCount)).rounded()) : nil
        let finalMaxHr = maxHrSeen > 0 ? maxHrSeen : nil

        let endDate = Date()
        activeSession?.stopActivity(with: endDate)
        if let activeBuilder {
            if save {
                do {
                    try await activeBuilder.endCollection(at: endDate)
                    let savedWorkout = try await activeBuilder.finishWorkout()
                    var initialEffort: Int? = nil
                    if #available(watchOS 11.0, *), let savedWorkout {
                        let estimated = estimateEffortScore(
                            durationSeconds: finalDuration,
                            avgHeartRate: finalAvgHr,
                            maxHeartRate: finalMaxHr,
                            avgWatts: finalAvgW
                        )
                        lastSavedWorkout = savedWorkout
                        lastEffortSample = nil
                        initialEffort = estimated
                        await persistEffortScore(estimated, for: savedWorkout)
                    }
                    lastSummary = RideSummary(
                        durationSeconds: finalDuration,
                        avgWatts: finalAvgW,
                        maxWatts: finalMaxW,
                        avgHeartRate: finalAvgHr,
                        distanceMiles: finalDistanceMiles,
                        activeCalories: finalCalories,
                        effortScore: initialEffort
                    )
                } catch {
                    errorMessage = "Save failed: \(error.localizedDescription)"
                }
            } else {
                activeBuilder.discardWorkout()
            }
        }
        activeSession?.end()
        WKInterfaceDevice.current().play(.stop)
        isRunning = false
    }

    func dismissSummary() {
        lastSummary = nil
        lastSavedWorkout = nil
        lastEffortSample = nil
        desiredEffortScore = nil
    }

    func updateSavedEffort(to score: Int) {
        let clamped = min(max(score, 1), 10)
        if var summary = lastSummary {
            summary.effortScore = clamped
            lastSummary = summary
        }
        guard #available(watchOS 11.0, *), lastSavedWorkout != nil else { return }
        desiredEffortScore = clamped
        guard !isSyncingEffort else { return }
        isSyncingEffort = true
        Task { @MainActor in
            defer { isSyncingEffort = false }
            while let target = desiredEffortScore {
                desiredEffortScore = nil
                guard let workout = lastSavedWorkout else { break }
                await persistEffortScore(target, for: workout)
            }
        }
    }

    /// Estimates a 1–10 Apple Fitness Effort score from heart rate reserve/max %, power fallback, and ride length.
    private func estimateEffortScore(
        durationSeconds: TimeInterval,
        avgHeartRate: Int?,
        maxHeartRate: Int?,
        avgWatts: Int?
    ) -> Int {
        var score: Int
        if let avgHr = avgHeartRate, avgHr > 0 {
            let estimatedMaxHr = estimatedUserMaxHeartRate()
            let avgPct = Double(avgHr) / estimatedMaxHr
            let peakPct = Double(max(avgHr, maxHeartRate ?? avgHr)) / estimatedMaxHr
            let intensity = 0.85 * avgPct + 0.15 * peakPct

            switch intensity {
            case ..<0.55: score = 2
            case ..<0.62: score = 3
            case ..<0.68: score = 4
            case ..<0.74: score = 5
            case ..<0.80: score = 6
            case ..<0.85: score = 7
            case ..<0.90: score = 8
            case ..<0.94: score = 9
            default:      score = 10
            }
        } else if let watts = avgWatts, watts > 0 {
            switch watts {
            case ..<80:  score = 3
            case ..<120: score = 4
            case ..<160: score = 5
            case ..<200: score = 6
            case ..<240: score = 7
            default:     score = 8
            }
        } else {
            score = 5
        }

        if durationSeconds >= 45 * 60, (4...8).contains(score) {
            score += 1
        } else if durationSeconds < 5 * 60, score > 3 {
            score -= 1
        }
        return min(max(score, 1), 10)
    }

    private func estimatedUserMaxHeartRate() -> Double {
        if let dob = try? healthStore.dateOfBirthComponents(),
           let birthDate = Calendar.current.date(from: dob),
           let years = Calendar.current.dateComponents([.year], from: birthDate, to: Date()).year,
           (15...95).contains(years) {
            // Tanaka formula (208 - 0.7 * age)
            return min(max(208.0 - 0.7 * Double(years), 150.0), 205.0)
        }
        return 185.0
    }

    @available(watchOS 11.0, *)
    private func persistEffortScore(_ score: Int, for workout: HKWorkout) async {
        let clamped = min(max(score, 1), 10)
        let effortType = HKQuantityType(.workoutEffortScore)
        let quantity = HKQuantity(unit: .appleEffortScore(), doubleValue: Double(clamped))
        let newSample = HKQuantitySample(
            type: effortType,
            quantity: quantity,
            start: workout.startDate,
            end: workout.endDate
        )

        if let previous = lastEffortSample {
            try? await healthStore.unrelateWorkoutEffortSample(previous, from: workout, activity: nil)
            try? await healthStore.delete(previous)
            lastEffortSample = nil
        }

        do {
            try await healthStore.save(newSample)
            try await healthStore.relateWorkoutEffortSample(newSample, with: workout, activity: nil)
            lastEffortSample = newSample
        } catch {
            // Leave ride saved cleanly if effort write permission wasn't granted.
        }
    }

    private func startElapsedTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, let builder = self.builder else { return }
                self.elapsedSeconds = builder.elapsedTime
            }
        }
    }

    private func recordBikeTelemetry(_ t: BikeTelemetry) {
        guard isRunning, !isPaused, let builder else { return }
        let now = Date()
        if let last = lastSampleWriteAt, now.timeIntervalSince(last) < 0.9 {
            return
        }
        let dt = lastSampleWriteAt.map { min(5.0, now.timeIntervalSince($0)) } ?? 1.0
        let intervalStart = now.addingTimeInterval(-dt)
        lastSampleWriteAt = now

        var samples: [HKSample] = []
        if t.watts >= 0 {
            wattsSum += t.watts
            wattsCount += 1
            if t.watts > maxWattsSeen { maxWattsSeen = t.watts }
            samples.append(HKQuantitySample(
                type: HKQuantityType(.cyclingPower),
                quantity: HKQuantity(unit: .watt(), doubleValue: t.watts),
                start: intervalStart,
                end: now
            ))
        }
        if t.cadenceRpm >= 0 {
            let rpmUnit = HKUnit.count().unitDivided(by: .minute())
            samples.append(HKQuantitySample(
                type: HKQuantityType(.cyclingCadence),
                quantity: HKQuantity(unit: rpmUnit, doubleValue: t.cadenceRpm),
                start: intervalStart,
                end: now
            ))
        }
        let speedMps = max(0, t.speedKmh / 3.6)
        if speedMps > 0 {
            let mpsUnit = HKUnit.meter().unitDivided(by: .second())
            samples.append(HKQuantitySample(
                type: HKQuantityType(.cyclingSpeed),
                quantity: HKQuantity(unit: mpsUnit, doubleValue: speedMps),
                start: intervalStart,
                end: now
            ))
            let deltaMeters = speedMps * dt
            distanceMeters += deltaMeters
            samples.append(HKQuantitySample(
                type: HKQuantityType(.distanceCycling),
                quantity: HKQuantity(unit: .meter(), doubleValue: deltaMeters),
                start: intervalStart,
                end: now
            ))
        }
        if !samples.isEmpty {
            builder.add(samples) { _, _ in }
        }
    }
}

extension WorkoutManager: HKWorkoutSessionDelegate {
    nonisolated func workoutSession(
        _ workoutSession: HKWorkoutSession,
        didChangeTo toState: HKWorkoutSessionState,
        from fromState: HKWorkoutSessionState,
        date: Date
    ) {
        Task { @MainActor in
            self.isPaused = (toState == .paused)
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didGenerate event: HKWorkoutEvent) {
        if event.type == .pauseOrResumeRequest {
            Task { @MainActor in
                self.togglePause()
            }
        }
    }

    nonisolated func workoutSession(_ workoutSession: HKWorkoutSession, didFailWithError error: Error) {
        Task { @MainActor in
            self.errorMessage = error.localizedDescription
        }
    }
}

extension WorkoutManager: HKLiveWorkoutBuilderDelegate {
    nonisolated func workoutBuilderDidCollectEvent(_ workoutBuilder: HKLiveWorkoutBuilder) {}

    nonisolated func workoutBuilder(
        _ workoutBuilder: HKLiveWorkoutBuilder,
        didCollectDataOf collectedTypes: Set<HKSampleType>
    ) {
        for type in collectedTypes {
            guard let quantityType = type as? HKQuantityType else { continue }
            let stats = workoutBuilder.statistics(for: quantityType)
            Task { @MainActor in
                switch quantityType {
                case HKQuantityType(.heartRate):
                    let bpmUnit = HKUnit.count().unitDivided(by: .minute())
                    if let val = stats?.mostRecentQuantity()?.doubleValue(for: bpmUnit) {
                        let bpm = Int(val.rounded())
                        self.heartRateBpm = bpm
                        if bpm > 0 {
                            self.hrSum += bpm
                            self.hrCount += 1
                            if bpm > self.maxHrSeen { self.maxHrSeen = bpm }
                        }
                        self.bleBridge.sendHeartRate(bpm)
                    }
                case HKQuantityType(.activeEnergyBurned):
                    if let val = stats?.sumQuantity()?.doubleValue(for: .kilocalorie()) {
                        self.activeCalories = val
                    }
                default:
                    break
                }
            }
        }
    }
}
