import Foundation

/// Peripherals whose link this app cancelled itself (stall, timeout, pause, switch).
///
/// CoreBluetooth reports that disconnect late. By then a rescan may already have started a new
/// connect to the same peripheral, so the late callback must be ignored instead of tearing the
/// newer attempt down. Each site that cancels a link already resets the connection itself.
struct SelfCancelledLinks: Equatable {
    private(set) var ids: Set<UUID> = []

    mutating func markCancelled(_ id: UUID) {
        ids.insert(id)
    }

    /// A new link to `id` is up, so any older cancelled link to it has already reported.
    mutating func didConnect(_ id: UUID) {
        ids.remove(id)
    }

    /// True when this disconnect is the late report of a link we cancelled. Consumes the mark so a
    /// later genuine disconnect of a newer link is handled normally.
    mutating func consumeDisconnect(_ id: UUID) -> Bool {
        ids.remove(id) != nil
    }
}
