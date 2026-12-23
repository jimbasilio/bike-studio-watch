import Foundation

/// Estimates a 1–10 Apple Fitness Effort score from heart rate (preferred) or power (fallback).
enum EffortEstimator {
    static let defaultMaxHeartRate: Double = 185.0

    /// Tanaka max-HR estimate (208 − 0.7 × age), clamped to a plausible range.
    /// Falls back to `defaultMaxHeartRate` when age is unknown or implausible.
    static func maxHeartRate(ageYears: Int?) -> Double {
        guard let age = ageYears, (15...95).contains(age) else { return defaultMaxHeartRate }
        return min(max(208.0 - 0.7 * Double(age), 150.0), 205.0)
    }

    static func ageYears(birthDate: Date?, now: Date = Date(), calendar: Calendar = .current) -> Int? {
        guard let birthDate else { return nil }
        return calendar.dateComponents([.year], from: birthDate, to: now).year
    }

    /// Returns `nil` when neither heart rate nor power was recorded, so the UI asks the rider to
    /// rate the effort instead of fabricating a middle score.
    static func estimate(
        durationSeconds: TimeInterval,
        avgHeartRate: Int?,
        maxHeartRate: Int?,
        avgWatts: Int?,
        userMaxHeartRate: Double = defaultMaxHeartRate
    ) -> Int? {
        var score: Int
        if let avgHr = avgHeartRate, avgHr > 0 {
            let maxHr = max(userMaxHeartRate, 1)
            let avgPct = Double(avgHr) / maxHr
            let peakPct = Double(max(avgHr, maxHeartRate ?? avgHr)) / maxHr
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
            return nil
        }

        if durationSeconds >= 45 * 60, (4...8).contains(score) {
            score += 1
        } else if durationSeconds < 5 * 60, score > 3 {
            score -= 1
        }
        return clamp(score)
    }

    static func clamp(_ score: Int) -> Int {
        min(max(score, 1), 10)
    }

    static func label(for score: Int) -> String {
        switch score {
        case ...3: return "Easy"
        case 4...6: return "Moderate"
        case 7...8: return "Hard"
        default: return "All Out"
        }
    }
}
