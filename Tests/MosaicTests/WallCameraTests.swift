import CoreGraphics
import Foundation
import Testing
@testable import MosaicCore

private let viewportCentre = CGPoint(x: 720, y: 466)

@Suite("Wall camera")
struct WallCameraTests {
    @Test("no pan before the detail transition starts")
    func identityAtZeroProgress() {
        let pan = WallCamera.pan(
            focalCentre: CGPoint(x: 100, y: 800),
            viewportCentre: viewportCentre,
            progress: 0
        )
        #expect(pan == .zero)
    }

    /// The criterion the whole phase rests on: once open, the focal cell is *at*
    /// the centre, not merely near it. Checked at several drifted positions because
    /// the row keeps moving while detail is open — every one of these is a frame
    /// the camera has to recompute.
    ///
    /// The tolerance is not slack for a lagging camera. The pan is applied as an
    /// offset, so the focal lands on `f + (c - f)`, which is `c` in exact
    /// arithmetic but rounds when `f` is not exactly representable. Observed error
    /// is ~1e-13pt; the bound below is still ten thousand times finer than the
    /// smallest sub-pixel any display can resolve. A *lagging* camera would miss
    /// by whole points and fail this comfortably.
    @Test("a fully open camera lands the focal cell on centre")
    func focalIsCentredWhenOpen() {
        for offset in stride(from: -2_000.0, through: 2_000.0, by: 137.0) {
            let focalCentre = CGPoint(x: offset, y: offset / 3)
            let pan = WallCamera.pan(
                focalCentre: focalCentre,
                viewportCentre: viewportCentre,
                progress: 1
            )
            let landed = CGPoint(x: focalCentre.x + pan.x, y: focalCentre.y + pan.y)
            #expect(abs(landed.x - viewportCentre.x) < 1e-9)
            #expect(abs(landed.y - viewportCentre.y) < 1e-9)
        }
    }

    @Test("the transition is a straight line from where the cell was to centre")
    func partialProgressInterpolates() {
        let focalCentre = CGPoint(x: 220, y: 66)
        let pan = WallCamera.pan(
            focalCentre: focalCentre,
            viewportCentre: viewportCentre,
            progress: 0.5
        )
        #expect(abs(focalCentre.x + pan.x - (focalCentre.x + viewportCentre.x) / 2) < 1e-9)
        #expect(abs(focalCentre.y + pan.y - (focalCentre.y + viewportCentre.y) / 2) < 1e-9)
    }

    /// The spring that drives progress overshoots past 1 before it settles.
    /// Unclamped, that would sail the focal cell past the centre and back.
    @Test("spring overshoot cannot push the focal cell past centre")
    func progressIsClamped() {
        let focalCentre = CGPoint(x: 0, y: 0)
        let overshoot = WallCamera.pan(
            focalCentre: focalCentre,
            viewportCentre: viewportCentre,
            progress: 1.35
        )
        #expect(overshoot == WallCamera.pan(
            focalCentre: focalCentre,
            viewportCentre: viewportCentre,
            progress: 1
        ))

        let undershoot = WallCamera.pan(
            focalCentre: focalCentre,
            viewportCentre: viewportCentre,
            progress: -0.2
        )
        #expect(undershoot == .zero)
    }
}
