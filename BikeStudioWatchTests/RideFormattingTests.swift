import Foundation

func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    precondition(actual == expected, "FAIL [\(label)]: expected \(expected), got \(actual)")
}

func runCalorieUnitTests() {
    let us = Locale(identifier: "en_US")
    let canada = Locale(identifier: "en_CA")
    let uk = Locale(identifier: "en_GB")
    let germany = Locale(identifier: "de_DE")
    let france = Locale(identifier: "fr_FR")
    let japan = Locale(identifier: "ja_JP")
    let australia = Locale(identifier: "en_AU")

    // Calorie-labelling regions use Cal (uppercased CAL for metric captions).
    assertEqual(RideFormatting.calorieUnit(locale: us), "Cal", "en_US unit")
    assertEqual(RideFormatting.calorieLabel(locale: us), "CAL", "en_US label")
    assertEqual(RideFormatting.calorieUnit(locale: canada), "Cal", "en_CA unit")

    // International regions use kcal (case preserved, never KCAL).
    assertEqual(RideFormatting.calorieUnit(locale: uk), "kcal", "en_GB unit")
    assertEqual(RideFormatting.calorieLabel(locale: uk), "kcal", "en_GB label")
    assertEqual(RideFormatting.calorieUnit(locale: germany), "kcal", "de_DE unit")
    assertEqual(RideFormatting.calorieUnit(locale: france), "kcal", "fr_FR unit")
    assertEqual(RideFormatting.calorieUnit(locale: japan), "kcal", "ja_JP unit")
    // Kilojoule regions still show kcal because the values are HealthKit kilocalories.
    assertEqual(RideFormatting.calorieUnit(locale: australia), "kcal", "en_AU falls back to kcal")

    assertEqual(RideFormatting.calories(342.4, locale: us), "342 Cal", "en_US calories")
    assertEqual(RideFormatting.calories(342.4, locale: germany), "342 kcal", "de_DE calories")
    assertEqual(RideFormatting.calories(1_204, locale: us), "1,204 Cal", "grouping en_US")
    assertEqual(RideFormatting.calories(1_204, locale: germany), "1.204 kcal", "grouping de_DE")

    // Documents why the helper doesn't rely on EnergyFormatter.unitString: it is locale-blind
    // (always "Cal" for food energy), so it can't produce kcal for en_GB/de_DE on its own.
    let energy = EnergyFormatter()
    energy.isForFoodEnergyUse = true
    energy.numberFormatter.locale = germany
    print("  note: EnergyFormatter.unitString(food, numberFormatter.locale=de_DE) = \"\(energy.unitString(fromValue: 342, unit: .kilocalorie))\"")

    print("CalorieUnitTests: all assertions passed")
}

func runDistanceFormattingTests() {
    let meters = 16_770.0 // 10.42 mi / 16.77 km

    let us = RideFormatting.distanceParts(meters: meters, locale: Locale(identifier: "en_US"))
    assertEqual(us.value, "10.42", "en_US value")
    assertEqual(us.unit, "mi", "en_US unit")

    let uk = RideFormatting.distanceParts(meters: meters, locale: Locale(identifier: "en_GB"))
    assertEqual(uk.unit, "mi", "en_GB road distance in miles")

    let de = RideFormatting.distanceParts(meters: meters, locale: Locale(identifier: "de_DE"))
    assertEqual(de.value, "16,77", "de_DE value uses decimal comma")
    assertEqual(de.unit, "km", "de_DE unit")

    let fr = RideFormatting.distanceParts(meters: meters, locale: Locale(identifier: "fr_FR"))
    assertEqual(fr.unit, "km", "fr_FR unit")

    // Short rides stay in the road unit (never switch to ft/yd like `.road` usage would).
    let short = RideFormatting.distanceParts(meters: 40, locale: Locale(identifier: "en_US"))
    assertEqual(short.value, "0.02", "short ride value")
    assertEqual(short.unit, "mi", "short ride stays in miles")

    assertEqual(RideFormatting.distance(meters: meters, locale: Locale(identifier: "en_US")), "10.42 mi", "joined en_US")
    assertEqual(RideFormatting.distance(meters: meters, locale: Locale(identifier: "de_DE")), "16,77 km", "joined de_DE")

    assertEqual(RideFormatting.duration(28 * 60 + 14), "28:14", "duration mm:ss")
    assertEqual(RideFormatting.duration(3_725), "1:02:05", "duration h:mm:ss")

    print("DistanceFormattingTests: all assertions passed")
}

runCalorieUnitTests()
runDistanceFormattingTests()
