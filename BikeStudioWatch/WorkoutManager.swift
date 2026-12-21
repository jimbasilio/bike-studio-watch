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
    var endReason: RideEndReason = .manual
}

struct AutoEndBannerState: Equatable {
    enum Kind: Equatable {
        case inactivityNudge
        case bikeFinished(source: BikeFinishSource, isDiscardedOnBike: Bool)
    }

    let kind: Kind
    let deadline: Date
}

@MainActor
final class WorkoutManager: NSObject, ObservableObject {
    static let shared = WorkoutManager(bleBridge: BikeBleBridge.shared)

    @Published var isRunning: Bool = false
    @Published var isPaused: Bool = false
    @Published var isAutoPaused: Bool = false
    @Published var isEnding: Bool = false
    @Published var heartRateBpm: Int = 0
    @Published var activeCalories: Double = 0
    @Published var distanceMeters: Double = 0
    @Published var elapsedSeconds: TimeInterval = 0
    @Published var lastSummary: RideSummary? = nil
    @Published var errorMessage: String? = nil
    @Published var autoEndBanner: AutoEndBannerState? = nil
    @Published var autoSettings: RideAutoSettings

    let bleBridge: BikeBleBridge

    private let healthStore = HKHealthStore()
    private let autoEngine: RideAutoStateEngine
    private var session: HKWorkoutSession?
    private var builder: HKLiveWorkoutBuilder?
    private var elapsedTimer: Timer?
    private var lastSampleWriteAt: Date?
    private var pendingZeroSamples: [PendingTelemetryBatch] = []
    private var stopContinuation: CheckedContinuation<Void, Never>?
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

    private struct PendingTelemetryBatch {
        let samples: [HKSample]
        let watts: Double?
        let deltaMeters: Double
    }

    init(bleBridge: BikeBleBridge) {
        let loaded = RideAutoSettings.load()
        self.bleBridge = bleBridge
        self.autoSettings = loaded
        self.autoEngine = RideAutoStateEngine(settings: loaded)
        super.init()

        bleBridge.onTelemetry = { [weak self] telemetry in
            Task { @MainActor in
                self?.handleIncomingTelemetry(telemetry)
            }
        }
        bleBridge.onMachineStatus = { [weak self] status in
            Task { @MainActor in
                self?.handleMachineStatus(status)
            }
        }
        bleBridge.onRideLifecycle = { [weak self] event, isInitial in
            Task { @MainActor in
                self?.handleRideLifecycle(event, isInitialRead: isInitial)
            }
        }
    }

    func updateAutoSettings(_ newSettings: RideAutoSettings) {
        autoSettings = newSettings
        newSettings.save()
        autoEngine.updateSettings(newSettings, now: Date())
        syncAutoUiState()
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
            pendingZeroSamples.removeAll()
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
            isAutoPaused = false
            autoEndBanner = nil
            autoEngine.startWorkout(at: start, initialLifecycle: bleBridge.latestLifecycleEvent)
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
        flushPendingZeroSamples()
        autoEngine.userDidPause()
        session.pause()
        isPaused = true
        lastSampleWriteAt = nil
        syncAutoUiState()
        WKInterfaceDevice.current().play(.click)
    }

    func resume() {
        guard let session, isPaused else { return }
        autoEngine.userDidResume()
        lastSampleWriteAt = nil
        session.resume()
        isPaused = false
        syncAutoUiState()
        WKInterfaceDevice.current().play(.start)
    }

    func togglePause() {
        if isPaused {
            resume()
        } else {
            pause()
        }
    }

    func keepPausedFromBanner() {
        guard isRunning else { return }
        autoEngine.keepPaused()
        syncAutoUiState()
        WKInterfaceDevice.current().play(.click)
    }

    func cancelBikeFinishFromBanner() {
        guard isRunning else { return }
        let actions = autoEngine.cancelBikeFinish(now: Date())
        applyAutoActions(actions)
    }

    func saveNowFromBanner() async {
        guard isRunning else { return }
        let reason: RideEndReason
        switch autoEngine.state {
        case .bikeFinishCountdown:
            reason = .bikeFinished
        default:
            reason = .manual
        }
        await endRide(save: true, reason: reason)
    }

    func endRide(save: Bool, reason: RideEndReason = .manual) async {
        guard !isEnding else { return }
        isEnding = true
        defer { isEnding = false }

        elapsedTimer?.invalidate()
        elapsedTimer = nil
        autoEngine.stopWorkout()
        pendingZeroSamples.removeAll()
        isAutoPaused = false
        autoEndBanner = nil
        bleBridge.isWorkoutActive = false
        bleBridge.stopKeepalive()

        let activeSession = session
        let activeBuilder = builder
        isPaused = false

        let finalDuration = activeBuilder?.elapsedTime ?? elapsedSeconds
        let finalDistanceMiles = distanceMeters / 1609.344
        let finalCalories = Int(activeCalories.rounded())
        let finalAvgW = wattsCount > 0 ? Int((wattsSum / Double(wattsCount)).rounded()) : nil
        let finalMaxW = wattsCount > 0 ? Int(maxWattsSeen.rounded()) : nil
        let finalAvgHr = hrCount > 0 ? Int((Double(hrSum) / Double(hrCount)).rounded()) : nil
        let finalMaxHr = maxHrSeen > 0 ? maxHrSeen : nil

        let endDate = Date()
        if let activeSession {
            await stopSessionAndWaitForStopped(activeSession, at: endDate)
        }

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
                        effortScore: initialEffort,
                        endReason: reason
                    )
                } catch {
                    errorMessage = "Save failed: \(error.localizedDescription)"
                }
            } else {
                activeBuilder.discardWorkout()
            }
        }
        activeSession?.end()
        session = nil
        builder = nil
        WKInterfaceDevice.current().play(reason.isAutomatic ? .success : .stop)
        isRunning = false
    }

    func deleteLastSavedWorkout() async {
        if let effort = lastEffortSample, let workout = lastSavedWorkout {
            if #available(watchOS 11.0, *) {
                try? await healthStore.unrelateWorkoutEffortSample(effort, from: workout, activity: nil)
            }
            try? await healthStore.delete(effort)
        }
        if let workout = lastSavedWorkout {
            try? await healthStore.delete(workout)
        }
        dismissSummary()
        WKInterfaceDevice.current().play(.click)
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

    // MARK: - Session Stop Synchronization

    private func stopSessionAndWaitForStopped(_ activeSession: HKWorkoutSession, at endDate: Date) async {
        if activeSession.state == .stopped || activeSession.state == .ended {
            return
        }
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            stopContinuation?.resume()
            stopContinuation = continuation
            activeSession.stopActivity(with: endDate)

            // Safety timeout in case watchOS doesn't deliver .stopped promptly.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if let pending = self?.stopContinuation {
                    self?.stopContinuation = nil
                    pending.resume()
                }
            }
        }
    }

    // MARK: - Auto-Pause / Auto-End Wiring

    private func handleIncomingTelemetry(_ telemetry: BikeTelemetry) {
        guard isRunning, !isEnding else { return }
        let now = telemetry.receivedAt ?? Date()
        let actions = autoEngine.handleTelemetry(telemetry, now: now)
        applyAutoActions(actions)
        recordBikeTelemetry(telemetry)
    }

    private func handleMachineStatus(_ status: FTMSMachineStatusEvent) {
        guard isRunning, !isEnding else { return }
        let actions = autoEngine.handleFTMSMachineStatus(status, now: Date())
        applyAutoActions(actions)
    }

    private func handleRideLifecycle(_ event: BikeRideLifecycleEvent, isInitialRead: Bool) {
        guard isRunning, !isEnding else { return }
        let actions = autoEngine.handleBikeLifecycle(event, isInitialRead: isInitialRead, now: Date())
        applyAutoActions(actions)
    }

    private func applyAutoActions(_ actions: [RideAutoAction]) {
        for action in actions {
            switch action {
            case .pauseSession(let dropPendingZero):
                if dropPendingZero {
                    pendingZeroSamples.removeAll()
                } else {
                    flushPendingZeroSamples()
                }
                if let session, !isPaused {
                    session.pause()
                    isPaused = true
                    lastSampleWriteAt = nil
                    WKInterfaceDevice.current().play(.stop)
                }

            case .resumeSession:
                lastSampleWriteAt = nil
                if let session, isPaused {
                    session.resume()
                    isPaused = false
                    WKInterfaceDevice.current().play(.start)
                }

            case .flushPendingZeroSamples:
                flushPendingZeroSamples()

            case .clearPendingZeroSamples:
                pendingZeroSamples.removeAll()

            case .playNudgeHaptic:
                WKInterfaceDevice.current().play(.notification)

            case .finishAndSave(let reason):
                Task { @MainActor in
                    await self.endRide(save: true, reason: reason)
                }
            }
        }
        syncAutoUiState()
    }

    private func syncAutoUiState() {
        isAutoPaused = autoEngine.state.isAutoPaused
        switch autoEngine.state {
        case .bikeFinishCountdown(let deadline, let source, let isDiscarded):
            autoEndBanner = AutoEndBannerState(
                kind: .bikeFinished(source: source, isDiscardedOnBike: isDiscarded),
                deadline: deadline
            )
        case .autoPaused(_, let endDeadline, _):
            if autoEngine.isNudgeActive, let endDeadline {
                autoEndBanner = AutoEndBannerState(
                    kind: .inactivityNudge,
                    deadline: endDeadline
                )
            } else {
                autoEndBanner = nil
            }
        default:
            autoEndBanner = nil
        }
    }

    private func flushPendingZeroSamples() {
        guard !pendingZeroSamples.isEmpty else { return }
        let batches = pendingZeroSamples
        pendingZeroSamples.removeAll()
        var allSamples: [HKSample] = []
        for batch in batches {
            if let watts = batch.watts {
                wattsSum += watts
                wattsCount += 1
                if watts > maxWattsSeen { maxWattsSeen = watts }
            }
            distanceMeters += batch.deltaMeters
            allSamples.append(contentsOf: batch.samples)
        }
        if !allSamples.isEmpty, let builder {
            builder.add(allSamples) { _, _ in }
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
                guard let self, let builder = self.builder, self.isRunning, !self.isEnding else { return }
                self.elapsedSeconds = builder.elapsedTime
                let actions = self.autoEngine.tick(
                    now: Date(),
                    isConnected: self.bleBridge.isConnected,
                    lastPacketAt: self.bleBridge.lastTelemetryPacketAt
                )
                if !actions.isEmpty {
                    self.applyAutoActions(actions)
                } else {
                    self.syncAutoUiState()
                }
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
        var sampleWatts: Double? = nil
        if t.hasWatts && t.watts >= 0 {
            sampleWatts = t.watts
            samples.append(HKQuantitySample(
                type: HKQuantityType(.cyclingPower),
                quantity: HKQuantity(unit: .watt(), doubleValue: t.watts),
                start: intervalStart,
                end: now
            ))
        }
        if t.hasCadence && t.cadenceRpm >= 0 {
            let rpmUnit = HKUnit.count().unitDivided(by: .minute())
            samples.append(HKQuantitySample(
                type: HKQuantityType(.cyclingCadence),
                quantity: HKQuantity(unit: rpmUnit, doubleValue: t.cadenceRpm),
                start: intervalStart,
                end: now
            ))
        }
        let speedMps = t.hasSpeed ? max(0, t.speedKmh / 3.6) : 0
        var deltaMeters: Double = 0
        if speedMps > 0 {
            let mpsUnit = HKUnit.meter().unitDivided(by: .second())
            samples.append(HKQuantitySample(
                type: HKQuantityType(.cyclingSpeed),
                quantity: HKQuantity(unit: mpsUnit, doubleValue: speedMps),
                start: intervalStart,
                end: now
            ))
            deltaMeters = speedMps * dt
            samples.append(HKQuantitySample(
                type: HKQuantityType(.distanceCycling),
                quantity: HKQuantity(unit: .meter(), doubleValue: deltaMeters),
                start: intervalStart,
                end: now
            ))
        }

        // Lazy-buffer zero-activity samples while approaching auto-pause so confirmed pauses drop the idle tail.
        if autoEngine.isBufferingZeroSamples {
            if !samples.isEmpty {
                pendingZeroSamples.append(
                    PendingTelemetryBatch(samples: samples, watts: sampleWatts, deltaMeters: deltaMeters)
                )
            }
            return
        }

        if let watts = sampleWatts {
            wattsSum += watts
            wattsCount += 1
            if watts > maxWattsSeen { maxWattsSeen = watts }
        }
        distanceMeters += deltaMeters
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
            if toState == .stopped || toState == .ended {
                if let pending = self.stopContinuation {
                    self.stopContinuation = nil
                    pending.resume()
                }
            }
            if self.session === workoutSession {
                self.isPaused = (toState == .paused)
            }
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
            if let pending = self.stopContinuation {
                self.stopContinuation = nil
                pending.resume()
            }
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
                        // Exclude paused HR from ride summary averages, while still forwarding live BPM to the bike.
                        if bpm > 0 && self.isRunning && !self.isPaused {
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
