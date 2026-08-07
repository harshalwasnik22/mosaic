import CoreGraphics

/// The detail camera: a screen-space translation that carries the focal cell to
/// the centre of the viewport and holds it there.
///
/// This is a *separate* term from the row phase, deliberately. Folding the pan
/// into `rowPhases` would move the cells in layout space, and
/// `WallLayout.hasFullyExitedViewport` would stop observing the wrap crossings
/// that advance the rotation deck. The phase describes where the wall is; the
/// camera describes where it is being looked at from.
public enum WallCamera {
    /// The translation to add to every screen frame so the focal cell sits
    /// `progress` of the way to the viewport centre.
    ///
    /// At `progress == 1` the centring is solved rather than approached: the focal
    /// centre lands on the viewport centre every frame it is recomputed — to within
    /// float rounding of about 1e-13pt — which is what keeps the opened image
    /// pixel-still while its row drifts underneath. A spring chasing a moving
    /// target could not promise that; it would trail the drift by its own lag,
    /// which is whole points, not rounding.
    public static func pan(
        focalCentre: CGPoint,
        viewportCentre: CGPoint,
        progress: CGFloat
    ) -> CGPoint {
        let clamped = min(max(progress, 0), 1)
        return CGPoint(
            x: (viewportCentre.x - focalCentre.x) * clamped,
            y: (viewportCentre.y - focalCentre.y) * clamped
        )
    }
}
