import Foundation

/// Locale-aware units shared by Metrics, the End confirmation, and the Summary.
enum RideFormatting {
    // MARK: Energy

    /// Short food-energy unit for `locale`: `Cal` where nutrition labels use Calories (US, Canada),
    /// otherwise the localized kilocalorie symbol (`kcal`).
    ///
    /// Note: `EnergyFormatter.unitString(fromValue:unit:)` with `isForFoodEnergyUse = true` always
    /// returns `Cal` regardless of locale (it does not honor `numberFormatter.locale`, nor
    /// `-AppleLocale` for en_GB/de_DE/ja_JP), so the unit is derived from Foundation's `.food`
    /// measurement usage instead, which does follow the region. Kilojoule regions (e.g. en_AU) fall
    /// back to `kcal`, because the values shown are HealthKit kilocalories.
    static func calorieUnit(locale: Locale = .current) -> String {
        let one = Measurement(value: 1, unit: UnitEnergy.kilocalories)
        let food = unitSymbol(one.formatted(.measurement(width: .abbreviated, usage: .food).locale(locale)))
        let kilojoule = unitSymbol(
            Measurement(value: 1, unit: UnitEnergy.kilojoules)
                .formatted(.measurement(width: .abbreviated, usage: .asProvided).locale(locale))
        )
        if !food.isEmpty, food != kilojoule {
            return food
        }
        let kcal = unitSymbol(one.formatted(.measurement(width: .abbreviated, usage: .asProvided).locale(locale)))
        return kcal.isEmpty ? "kcal" : kcal
    }

    /// Label form for metric captions: Calories uppercase as `CAL`; SI symbols keep their case (`kcal`).
    static func calorieLabel(locale: Locale = .current) -> String {
        let unit = calorieUnit(locale: locale)
        return unit == "Cal" ? "CAL" : unit
    }

    /// e.g. `342 Cal` / `342 kcal`.
    static func calories(_ value: Double, locale: Locale = .current) -> String {
        let number = Int(value.rounded()).formatted(.number.locale(locale))
        return "\(number) \(calorieUnit(locale: locale))"
    }

    // MARK: Distance

    /// Road-distance unit the rider prefers: miles for US/UK measurement systems, kilometres otherwise.
    static func distanceUnit(locale: Locale = .current) -> UnitLength {
        switch locale.measurementSystem {
        case .us, .uk: return .miles
        default: return .kilometers
        }
    }

    /// Distance split into value and unit (e.g. `("10.42", "mi")`, `("16,77", "km")`).
    static func distanceParts(meters: Double, locale: Locale = .current) -> (value: String, unit: String) {
        let unit = distanceUnit(locale: locale)
        let converted = Measurement(value: max(0, meters), unit: UnitLength.meters).converted(to: unit)
        let value = converted.value.formatted(.number.precision(.fractionLength(2)).locale(locale))
        let symbol = unitSymbol(
            Measurement(value: 1, unit: unit).formatted(.measurement(width: .abbreviated, usage: .asProvided).locale(locale))
        )
        return (value, symbol.isEmpty ? unit.symbol : symbol)
    }

    /// e.g. `10.42 mi`.
    static func distance(meters: Double, locale: Locale = .current) -> String {
        let parts = distanceParts(meters: meters, locale: locale)
        return "\(parts.value) \(parts.unit)"
    }

    // MARK: Duration

    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%02d:%02d", m, s)
    }

    /// Spoken form for VoiceOver, e.g. "28 minutes, 14 seconds".
    static func spokenDuration(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
        return formatter.string(from: max(0, seconds)) ?? duration(seconds)
    }

    // MARK: Helpers

    /// Strips the number (digits, separators, spaces) from a formatted measurement, leaving the unit.
    private static func unitSymbol(_ formatted: String) -> String {
        let drop = CharacterSet.decimalDigits
            .union(.whitespacesAndNewlines)
            .union(CharacterSet(charactersIn: ".,'’\u{00A0}\u{202F}\u{066B}\u{066C}"))
        return String(formatted.unicodeScalars.filter { !drop.contains($0) }.map(Character.init))
    }
}

func formatRideDuration(_ seconds: TimeInterval) -> String {
    RideFormatting.duration(seconds)
}
