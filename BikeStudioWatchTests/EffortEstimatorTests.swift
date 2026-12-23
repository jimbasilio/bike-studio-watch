import Foundation

func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    precondition(actual == expected, "FAIL [\(label)]: expected \(expected), got \(actual)")
}

func runEffortEstimatorTests() {
    let thirtyMin: TimeInterval = 30 * 60

    // Tanaka max HR (208 − 0.7 × age) from date of birth, with safe fallbacks.
    assertEqual(EffortEstimator.maxHeartRate(ageYears: 40), 180.0, "Tanaka age 40")
    assertEqual(EffortEstimator.maxHeartRate(ageYears: nil), 185.0, "unknown age fallback")
    assertEqual(EffortEstimator.maxHeartRate(ageYears: 10), 185.0, "implausible age fallback")
    assertEqual(EffortEstimator.maxHeartRate(ageYears: 90), 150.0, "clamped low")
    let calendar = Calendar(identifier: .gregorian)
    let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 22))!
    let dob = calendar.date(from: DateComponents(year: 1986, month: 6, day: 1))!
    assertEqual(EffortEstimator.ageYears(birthDate: dob, now: now, calendar: calendar), 40, "age from DOB")
    assertEqual(EffortEstimator.ageYears(birthDate: nil, now: now, calendar: calendar), nil, "no DOB")

    // 1. Heart rate (preferred).
    assertEqual(EffortEstimator.estimate(durationSeconds: thirtyMin, avgHeartRate: 148, maxHeartRate: 170,
                                         avgWatts: 176, userMaxHeartRate: 185), 7, "HR-based effort")
    assertEqual(EffortEstimator.estimate(durationSeconds: thirtyMin, avgHeartRate: 95, maxHeartRate: 110,
                                         avgWatts: 250, userMaxHeartRate: 185), 2, "HR wins over watts")
    assertEqual(EffortEstimator.estimate(durationSeconds: thirtyMin, avgHeartRate: 180, maxHeartRate: 190,
                                         avgWatts: nil, userMaxHeartRate: 185), 10, "all out")
    // Lower max HR (older rider) raises the same HR's effort.
    assertEqual(EffortEstimator.estimate(durationSeconds: thirtyMin, avgHeartRate: 140, maxHeartRate: 150,
                                         avgWatts: nil, userMaxHeartRate: 160), 8, "age-adjusted max HR (6 at 185)")

    // 2. Watts fallback when no HR was recorded.
    assertEqual(EffortEstimator.estimate(durationSeconds: thirtyMin, avgHeartRate: nil, maxHeartRate: nil,
                                         avgWatts: 176), 6, "watts fallback")
    assertEqual(EffortEstimator.estimate(durationSeconds: thirtyMin, avgHeartRate: 0, maxHeartRate: nil,
                                         avgWatts: 90), 4, "zero HR falls back to watts")
    assertEqual(EffortEstimator.estimate(durationSeconds: 50 * 60, avgHeartRate: nil, maxHeartRate: nil,
                                         avgWatts: 176), 7, "long ride bumps effort")
    assertEqual(EffortEstimator.estimate(durationSeconds: 4 * 60, avgHeartRate: nil, maxHeartRate: nil,
                                         avgWatts: 176), 5, "short ride lowers effort")

    // 3. Neither HR nor watts recorded -> nil ("Rate Effort"), never a fabricated 5/10.
    assertEqual(EffortEstimator.estimate(durationSeconds: thirtyMin, avgHeartRate: nil, maxHeartRate: nil,
                                         avgWatts: nil), nil, "no data -> nil")
    assertEqual(EffortEstimator.estimate(durationSeconds: thirtyMin, avgHeartRate: 0, maxHeartRate: nil,
                                         avgWatts: 0), nil, "zeros -> nil")

    assertEqual(EffortEstimator.clamp(0), 1, "clamp low")
    assertEqual(EffortEstimator.clamp(11), 10, "clamp high")
    assertEqual(EffortEstimator.label(for: 7), "Hard", "label")

    print("EffortEstimatorTests: all assertions passed")
}

runEffortEstimatorTests()
