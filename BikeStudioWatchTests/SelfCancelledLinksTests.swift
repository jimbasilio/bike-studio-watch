import Foundation

func assertEqual<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
    precondition(actual == expected, "FAIL [\(label)]: expected \(expected), got \(actual)")
}

func runSelfCancelledLinksTests() {
    let bike = UUID()
    let other = UUID()

    // 1. Stall: we cancel, rescan starts a new connect to the same bike, then the old link reports.
    do {
        var links = SelfCancelledLinks()
        links.markCancelled(bike)
        assertEqual(links.consumeDisconnect(bike), true, "late disconnect of our cancelled link is ignored")
        assertEqual(links.consumeDisconnect(bike), false, "mark is consumed: a later genuine disconnect is handled")
    }

    // 2. A genuine disconnect of a link we never cancelled is handled as before.
    do {
        var links = SelfCancelledLinks()
        assertEqual(links.consumeDisconnect(bike), false, "genuine disconnect not ignored")
        links.markCancelled(other)
        assertEqual(links.consumeDisconnect(bike), false, "other peripheral's mark does not hide this one")
        assertEqual(links.consumeDisconnect(other), true, "other peripheral's late report ignored")
    }

    // 3. A cancelled pending connect may never report; the next successful connect clears the mark.
    do {
        var links = SelfCancelledLinks()
        links.markCancelled(bike)
        links.didConnect(bike)
        assertEqual(links.ids.isEmpty, true, "connect clears a stale mark")
        assertEqual(links.consumeDisconnect(bike), false, "new link's genuine disconnect is handled")
    }

    print("SelfCancelledLinksTests: all assertions passed")
}

runSelfCancelledLinksTests()
