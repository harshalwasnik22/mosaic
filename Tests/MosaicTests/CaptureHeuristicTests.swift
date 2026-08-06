import Testing
@testable import MosaicCore

// Note: swift-testing, not XCTest. XCTest.framework ships with Xcode, which is
// not installed here; Testing.framework ships with the Command Line Tools.

private func signals(
    userLibrary: Bool = true,
    screenshot: Bool = false,
    location: Bool = false,
    date: Bool = true
) -> AssetSignals {
    AssetSignals(
        isUserLibrary: userLibrary,
        isScreenshot: screenshot,
        hasLocation: location,
        hasCreationDate: date
    )
}

@Suite("Capture heuristic")
struct CaptureHeuristicTests {

    @Test("A user-library photo with GPS is a capture")
    func userLibraryWithLocation() {
        let v = CaptureHeuristic.classify(signals(location: true))
        #expect(v == .captured(reason: .userLibraryWithLocation))
    }

    @Test("A user-library photo with only a date is still a capture")
    func userLibraryWithDateOnly() {
        let v = CaptureHeuristic.classify(signals(location: false, date: true))
        #expect(v == .captured(reason: .userLibraryWithDate))
    }

    /// The case that motivates checking `isScreenshot` first: a screenshot is in
    /// the user library and has a creation date, so every other signal votes yes.
    @Test("A screenshot is never a capture, even with a date and location")
    func screenshotIsNeverCaptured() {
        let v = CaptureHeuristic.classify(signals(screenshot: true, location: true, date: true))
        #expect(v == .notCaptured(reason: .screenshot))
    }

    @Test("Synced or shared assets are not captures")
    func notUserLibrary() {
        let v = CaptureHeuristic.classify(signals(userLibrary: false, location: true))
        #expect(v == .notCaptured(reason: .notUserLibrary))
    }

    @Test("No location and no date means we cannot claim it was captured")
    func noMetadata() {
        let v = CaptureHeuristic.classify(signals(location: false, date: false))
        #expect(v == .notCaptured(reason: .noCaptureMetadata))
    }

    @Test("Every verdict produces a user-facing explanation")
    func verdictsAreExplainable() {
        for s in [
            signals(location: true),
            signals(screenshot: true),
            signals(userLibrary: false),
            signals(location: false, date: false),
        ] {
            #expect(!CaptureHeuristic.classify(s).explanation.isEmpty)
        }
    }
}
