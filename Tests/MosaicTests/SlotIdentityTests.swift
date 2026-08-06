import Testing
@testable import MosaicCore

@Suite("Slot identity / stale thumbnail rejection")
struct SlotIdentityTests {

    @Test("A token is current until its slot is reassigned")
    func tokenValidUntilReassigned() {
        var table = SlotTable(capacity: 4)
        let token = table.assign(slot: 0, assetID: "A")
        #expect(table.isCurrent(token))

        table.assign(slot: 0, assetID: "B")
        #expect(!table.isCurrent(token))
    }

    @Test("Reassigning a different slot does not invalidate this one")
    func slotsAreIndependent() {
        var table = SlotTable(capacity: 4)
        let token = table.assign(slot: 0, assetID: "A")
        table.assign(slot: 1, assetID: "B")
        #expect(table.isCurrent(token))
    }

    /// The case an asset-ID-only check would get wrong: a slot cycles away from
    /// asset A and back to it while A's first request is still in flight. The IDs
    /// match, but that first result belongs to a superseded assignment.
    @Test("A->B->A invalidates the original token despite matching asset IDs")
    func generationClosesTheReassignmentWindow() {
        var table = SlotTable(capacity: 2)
        let first = table.assign(slot: 0, assetID: "A")
        table.assign(slot: 0, assetID: "B")
        let third = table.assign(slot: 0, assetID: "A")

        #expect(first.assetID == third.assetID)
        #expect(!table.isCurrent(first), "stale token must not pass an ID-only match")
        #expect(table.isCurrent(third))
    }

    @Test("Releasing a slot invalidates outstanding tokens")
    func releaseInvalidates() {
        var table = SlotTable(capacity: 2)
        let token = table.assign(slot: 0, assetID: "A")
        table.release(slot: 0)
        #expect(!table.isCurrent(token))
        #expect(table.assetID(inSlot: 0) == nil)
    }

    @Test("Generations never repeat across assign and release")
    func generationsAreMonotonic() {
        var table = SlotTable(capacity: 2)
        var seen = Set<UInt64>()
        for i in 0..<50 {
            let t = table.assign(slot: i % 2, assetID: "asset-\(i)")
            #expect(seen.insert(t.generation).inserted, "generation \(t.generation) reused")
            if i % 5 == 0 { table.release(slot: i % 2) }
        }
    }
}

@Suite("Thumbnail arrival disposition")
struct ThumbnailArrivalTests {

    @Test("A stale token is discarded even when the image decoded fine")
    func staleBeatsSuccess() {
        var table = SlotTable(capacity: 1)
        let token = table.assign(slot: 0, assetID: "A")
        table.assign(slot: 0, assetID: "B")

        let d = ThumbnailArrival.disposition(
            token: token, in: table,
            isDegraded: false, hasImage: true, wasCancelled: false
        )
        #expect(d == .discardStale)
    }

    /// Opportunistic delivery fires twice; the degraded one must be applied but
    /// must not close out the request, or the wall keeps the blurry version.
    @Test("Degraded then final are both applied, and distinguishable")
    func opportunisticDeliversTwice() {
        var table = SlotTable(capacity: 1)
        let token = table.assign(slot: 0, assetID: "A")

        let degraded = ThumbnailArrival.disposition(
            token: token, in: table,
            isDegraded: true, hasImage: true, wasCancelled: false
        )
        let final = ThumbnailArrival.disposition(
            token: token, in: table,
            isDegraded: false, hasImage: true, wasCancelled: false
        )
        #expect(degraded == .applyDegraded)
        #expect(final == .applyFinal)
    }

    @Test("Cancelled or imageless deliveries are discarded as failures")
    func failuresDiscarded() {
        var table = SlotTable(capacity: 1)
        let token = table.assign(slot: 0, assetID: "A")

        #expect(ThumbnailArrival.disposition(
            token: token, in: table,
            isDegraded: false, hasImage: false, wasCancelled: false
        ) == .discardFailed)

        #expect(ThumbnailArrival.disposition(
            token: token, in: table,
            isDegraded: false, hasImage: true, wasCancelled: true
        ) == .discardFailed)
    }
}
