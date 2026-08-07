import AppKit
import MosaicCore
import QuartzCore

@MainActor
final class WallRenderer {
    struct AccessibilityItem {
        let asset: MediaAsset
        let frame: CGRect
    }

    enum KeyboardDirection {
        case left
        case right
        case up
        case down
    }

    private struct LibrarySignature: Equatable {
        let revision: Int
        let count: Int
        let firstID: String?
        let lastID: String?
    }

    private final class HeldDeck {
        let signature: LibrarySignature
        var deck: RotationDeck

        init(signature: LibrarySignature, deck: RotationDeck) {
            self.signature = signature
            self.deck = deck
        }
    }

    private struct LogicalCellID: Hashable {
        let row: Int
        let cell: Int
    }

    /// A translated torus copy needs its own exit history. Collapsing this to the
    /// logical cell makes the wrap event disappear when two copies straddle a seam.
    private struct CellCopyID: Hashable {
        let logical: LogicalCellID
        let copy: Int
    }

    private struct CellSpecification {
        let id: LogicalCellID
        let bucket: AspectBucket
        let prominence: Prominence
        let frame: CGRect
    }

    private struct ScreenCandidate {
        let id: CellCopyID
        let frame: CGRect
    }

    private struct Slot {
        let layer: CALayer
        let logicalID: LogicalCellID
        var copyID: CellCopyID?
        var assetID: String?
        var baseFrame = CGRect.zero
        var position = CGPoint.zero
        var velocity = CGPoint.zero
        var scale: CGFloat = 0.001
        var scaleVelocity: CGFloat = 0
        var revealAt: CFTimeInterval = 0
    }

    // ponytail: 256 layers is the deliberate memory ceiling for Phase 3. If a
    // future wall needs to cover an 8K viewport, page the dropped outer ring in a
    // second pool after profiling instead of raising this without a memory budget.
    private static let hardLayerCeiling = 256
    private static let coreRadius: CGFloat = 24
    /// How much the void grows when the cursor is over the wall.
    ///
    /// A *ratio* off the measured floor, not the plan's literal 180pt → 320pt.
    /// Those numbers predate Phase 2 measuring what a tile actually is: the
    /// monotonicity precondition `R >= 2*(coreRadius + r_eff)` puts the floor near
    /// 300pt, so both literals sat under it, both clamped to it, and the hover
    /// stage silently did nothing.
    ///
    /// Above the plan's original 320/180 ≈ 1.78 because the void reaching further
    /// is what puts more tiles in motion at once — the honeycomb reads as a crowd
    /// parting, and a crowd needs numbers.
    private static let hoverRadiusMultiple: CGFloat = 2.4
    /// How much the tile under the cursor grows. Set by eye.
    ///
    /// It reads as bigger than it sounds: the focal tile is exempt from the
    /// displacement pushing everything else away, so it holds still at the centre
    /// of a void that is itself opening. Requests the 1024px `focal` bucket, which
    /// is why it can grow this far without going soft.
    private static let focalScale: CGFloat = 2.3
    private static let positionFrequency: CGFloat = 11
    private static let scaleFrequency: CGFloat = 13
    private static let crystalliseOffset: CGFloat = 14
    private static let crystalliseStagger: CFTimeInterval = 0.32
    /// Below this the camera is treated as fully closed. The spring approaches zero
    /// asymptotically and would otherwise hold the wall a fraction of a point off
    /// its resting position forever — and, worse, keep deck rotation suppressed.
    private static let cameraSettleEpsilon: CGFloat = 0.001

    /// WallLayout's tallest possible wide tile, plus the protected core. This
    /// provides rows outside both vertical edges before the exact layout exists.
    private static let layoutMargin: CGFloat = {
        let height = WallPlan.baseRowHeight * 1.25
        return coreRadius + hypot(height * AspectBucket.wide.aspect / 2, height / 2)
    }()

    private let rootLayer: CALayer
    private let service: ThumbnailService
    private let metrics = WallMetrics.shared
    private var index: MediaIndex
    private var deckState: HeldDeck
    private var layout = WallLayout(
        width: 1,
        minimumHeight: 1,
        gap: 0,
        baseRowHeight: 1,
        bucketWeights: [:],
        seed: WallPlan.seed
    )
    private var viewportSize = CGSize.zero
    private var rowPhases: [CGFloat] = []
    private var rowVelocities: [CGFloat] = []
    private var maximumCellSize = CGSize.zero
    private var maximumDisplacement: CGFloat = 0
    private var minimumGravityRadius: CGFloat = 1
    /// Replaced by the measured floor as soon as a layout exists; only the very
    /// first frame, before any row is packed, ever reads this.
    private var radiusPosition: CGFloat = 1
    private var radiusVelocity: CGFloat = 0
    private var slots: [Slot] = []
    private var slotTable = SlotTable(capacity: WallRenderer.hardLayerCeiling)
    private var thumbnailTasks: [Int: Task<Void, Never>] = [:]
    private var specifications: [LogicalCellID: CellSpecification] = [:]
    private var selectedLogicalIDs: Set<LogicalCellID> = []
    private var latestAssets: [LogicalCellID: String] = [:]
    private var previousFrames: [CellCopyID: CGRect] = [:]
    private var appearedCells: Set<LogicalCellID> = []
    private var currentCandidates: [ScreenCandidate] = []
    private var cursor: CGPoint?
    private var currentFocalID: CellCopyID?
    private var suppressesCursorFocal = false
    private var reduceMotion = false
    private var previousDisplayTimestamp: CFTimeInterval?
    /// The cell detail is open on. A *copy* rather than a logical cell: the camera
    /// centres one particular copy, and pinning it is what stops the wall's other
    /// copies of the same photograph from being a candidate to swap in underneath.
    private var detailFocalID: CellCopyID?
    /// Retained through the closing animation so the retreating camera still has a
    /// cell to resolve its pan against. Cleared once the pan reaches zero.
    private var lastDetailFocalID: CellCopyID?
    private var detailProgress: CGFloat = 0
    private var detailProgressVelocity: CGFloat = 0
    private var pan = CGPoint.zero

    init(
        rootLayer: CALayer,
        index: MediaIndex,
        revision: Int,
        service: ThumbnailService
    ) {
        self.rootLayer = rootLayer
        self.index = index
        self.service = service
        deckState = Self.makeDeck(for: index, revision: revision, metrics: metrics)
        rootLayer.masksToBounds = true
        rootLayer.backgroundColor = NSColor.black.cgColor
    }

    func updateLibrary(index: MediaIndex, revision: Int) {
        let signature = Self.signature(for: index, revision: revision)
        guard signature != deckState.signature else { return }

        cancelThumbnailTasks()
        self.index = index
        deckState = Self.makeDeck(for: index, revision: revision, metrics: metrics)
        latestAssets.removeAll(keepingCapacity: true)
        appearedCells.removeAll(keepingCapacity: true)
        rebuildLayout()
    }

    func resize(to size: CGSize, force: Bool = false) {
        guard size.width > 0, size.height > 0 else { return }
        guard force || size != viewportSize else { return }
        viewportSize = size
        rebuildLayout()
    }

    func setCursor(_ point: CGPoint?) {
        // While detail is open the focal cell *is* the opened photograph, and it
        // has to stay that way: focal is what exempts it from gravity, scales it up
        // and lifts its zPosition. Letting a mouse move hand focal to a neighbour
        // would shrink the opened photo and drop it behind the wall while the
        // camera went on holding it at centre.
        if point != cursor, !isDetailOpen { suppressesCursorFocal = false }
        cursor = point
    }

    func setReduceMotion(_ enabled: Bool) {
        guard enabled != reduceMotion else { return }
        reduceMotion = enabled
        previousDisplayTimestamp = nil
        if enabled {
            appearedCells.formUnion(specifications.keys)
            for position in slots.indices {
                slots[position].velocity = .zero
                slots[position].scaleVelocity = 0
            }
        }
        drawFrame(timestamp: CACurrentMediaTime(), deltaTime: 0, advancePhases: false)
    }

    func render(_ displayLink: CADisplayLink) {
        let renderStart = CACurrentMediaTime()
        let deltaTime: CGFloat
        if let previousDisplayTimestamp {
            deltaTime = CGFloat(min(max(displayLink.timestamp - previousDisplayTimestamp, 0), 1.0 / 15.0))
        } else {
            deltaTime = CGFloat(displayLink.duration)
        }
        previousDisplayTimestamp = displayLink.timestamp

        drawFrame(
            timestamp: displayLink.timestamp,
            deltaTime: deltaTime,
            advancePhases: !reduceMotion
        )
        metrics.recordFrame(
            timestamp: displayLink.timestamp,
            renderMilliseconds: (CACurrentMediaTime() - renderStart) * 1_000,
            expectedDuration: displayLink.duration
        )
    }

    func resetFrameClock() {
        previousDisplayTimestamp = nil
        metrics.resetFrameClock()
    }

    func accessibilityItems() -> [AccessibilityItem] {
        slots.compactMap { slot in
            guard slot.copyID != nil,
                  let assetID = slot.assetID,
                  let asset = index[assetID],
                  slot.baseFrame.intersects(viewport) else { return nil }
            return AccessibilityItem(asset: asset, frame: slot.baseFrame)
        }
    }

    func moveFocal(_ direction: KeyboardDirection) {
        let active = slots.enumerated().compactMap { position, slot -> (Int, Slot)? in
            guard slot.copyID != nil, slot.baseFrame.intersects(viewport) else { return nil }
            return (position, slot)
        }
        guard !active.isEmpty else { return }

        let origin = active.first(where: { $0.1.copyID == currentFocalID })?.1.position
            ?? CGPoint(x: viewport.midX, y: viewport.midY)
        let directional = active.filter { entry in
            let delta = CGPoint(x: entry.1.position.x - origin.x, y: entry.1.position.y - origin.y)
            switch direction {
            case .left:  return delta.x < -1
            case .right: return delta.x > 1
            case .up:    return delta.y < -1
            case .down:  return delta.y > 1
            }
        }
        let candidates = directional.isEmpty ? active : directional
        let selected = candidates.min { first, second in
            navigationScore(from: origin, to: first.1.position, direction: direction)
                < navigationScore(from: origin, to: second.1.position, direction: direction)
        }
        guard let focalID = selected?.1.copyID else { return }
        let retargetsDetail = isDetailOpen
        cursor = nil
        suppressesCursorFocal = retargetsDetail
        changeFocal(to: focalID)
        if retargetsDetail {
            detailFocalID = focalID
            lastDetailFocalID = focalID
        }
    }

    func clearFocal() {
        cursor = nil
        suppressesCursorFocal = true
        changeFocal(to: nil)
    }

    var isDetailOpen: Bool { detailFocalID != nil }

    /// Opens detail on whatever is currently focal. The camera does the rest — see
    /// `cameraPan(for:)`.
    func openFocusedDetail() {
        guard let currentFocalID, detailFocalID != currentFocalID else { return }
        detailFocalID = currentFocalID
        lastDetailFocalID = currentFocalID
        // The cursor must stop steering the focal cell, or moving the mouse would
        // re-target detail to whatever it passes over.
        cursor = nil
        suppressesCursorFocal = true
    }

    func closeDetail() {
        guard detailFocalID != nil else { return }
        detailFocalID = nil
        suppressesCursorFocal = false
    }

    /// A click both focuses and opens: this phase's premise is that clicking a
    /// photograph is what opens it.
    func focusCell(at point: CGPoint) {
        guard let hit = hitTestCell(at: point) else {
            closeDetail()
            return
        }
        cursor = nil
        suppressesCursorFocal = false
        changeFocal(to: hit)
        openFocusedDetail()
    }

    func invalidate() {
        cancelThumbnailTasks()
        for position in slots.indices where slots[position].assetID != nil {
            slotTable.release(slot: position)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        slots.forEach { $0.layer.removeFromSuperlayer() }
        CATransaction.commit()
        slots.removeAll()
        metrics.setLayerCounts(live: 0, bound: 0)
    }

    private var viewport: CGRect { CGRect(origin: .zero, size: viewportSize) }

    private var gravityField: GravityField {
        GravityField(
            coreRadius: Self.coreRadius,
            radius: max(radiusPosition, minimumGravityRadius),
            maximumCellSize: maximumCellSize
        )
    }

    private func rebuildLayout() {
        guard viewportSize.width > 0, viewportSize.height > 0 else { return }

        let oldAssets = latestAssets
        layout = WallLayout(
            width: viewportSize.width,
            minimumHeight: viewportSize.height + 2 * Self.layoutMargin,
            gap: WallPlan.gap,
            baseRowHeight: WallPlan.baseRowHeight,
            bucketWeights: deckState.deck.bucketWeights,
            seed: WallPlan.seed
        )

        let previousPhases = rowPhases
        rowPhases = layout.rows.indices.map { $0 < previousPhases.count ? previousPhases[$0] : 0 }
        rowVelocities = layout.rows.indices.map { row in
            let speed = CGFloat(3 + (row * 5) % 13)
            return row.isMultiple(of: 2) ? speed : -speed
        }

        maximumCellSize = layout.rows.flatMap(\.cells).reduce(.zero) { size, cell in
            CGSize(width: max(size.width, cell.frame.width), height: max(size.height, cell.frame.height))
        }
        maximumDisplacement = Self.coreRadius
            + hypot(maximumCellSize.width / 2, maximumCellSize.height / 2)
        minimumGravityRadius = max(1, 2 * maximumDisplacement)

        specifications = Dictionary(uniqueKeysWithValues: layout.rows.enumerated().flatMap { rowIndex, row in
            row.cells.enumerated().map { cellIndex, cell in
                let id = LogicalCellID(row: rowIndex, cell: cellIndex)
                return (id, CellSpecification(
                    id: id,
                    bucket: cell.bucket,
                    prominence: row.prominence,
                    frame: cell.frame.offsetBy(dx: 0, dy: -Self.layoutMargin)
                ))
            }
        })

        let layerBound = effectiveLayerBound()
        let centre = CGPoint(x: viewport.midX, y: viewport.midY)
        let innerSpecifications = specifications.values.sorted { first, second in
            let firstDistance = squaredDistance(first.frame.center, centre)
            let secondDistance = squaredDistance(second.frame.center, centre)
            if firstDistance != secondDistance { return firstDistance < secondDistance }
            if first.id.row != second.id.row { return first.id.row < second.id.row }
            return first.id.cell < second.id.cell
        }.prefix(min(layerBound, specifications.count))
        selectedLogicalIDs = Set(innerSpecifications.map(\.id))

        latestAssets = [:]
        for specification in innerSpecifications {
            if let existing = oldAssets[specification.id] {
                latestAssets[specification.id] = existing
            } else if let assetID = deckState.deck.next(
                bucket: specification.bucket,
                preferring: specification.prominence
            ) {
                latestAssets[specification.id] = assetID
            }
        }

        configurePool(specifications: Array(innerSpecifications), capacity: layerBound)
        previousFrames.removeAll(keepingCapacity: true)
        currentCandidates.removeAll(keepingCapacity: true)
        currentFocalID = nil
        detailFocalID = nil
        lastDetailFocalID = nil
        detailProgress = 0
        detailProgressVelocity = 0
        pan = .zero
        previousDisplayTimestamp = nil
        drawFrame(timestamp: CACurrentMediaTime(), deltaTime: 0, advancePhases: false)
        metrics.setVisibleCellCount(accessibilityItems().count)
    }

    private func effectiveLayerBound() -> Int {
        guard !layout.rows.isEmpty else { return 0 }
        let cells = layout.rows.flatMap(\.cells)
        guard let minimumWidth = cells.map(\.frame.width).min(), minimumWidth > 0,
              let minimumHeight = cells.map(\.frame.height).min(), minimumHeight > 0 else { return 0 }
        let columns = Int(ceil((viewportSize.width + 2 * maximumDisplacement) / minimumWidth)) + 2
        let rows = Int(ceil((viewportSize.height + 2 * maximumDisplacement) / minimumHeight)) + 2
        return min(columns * rows, Self.hardLayerCeiling)
    }

    private func configurePool(specifications requested: [CellSpecification], capacity: Int) {
        cancelThumbnailTasks()
        for position in slots.indices where slots[position].assetID != nil {
            slotTable.release(slot: position)
        }
        slots.forEach { $0.layer.removeFromSuperlayer() }
        slots.removeAll(keepingCapacity: true)
        guard !requested.isEmpty, capacity > 0 else {
            metrics.setLayerCounts(live: 0, bound: capacity)
            return
        }

        var assignedSpecifications: [CellSpecification] = []
        assignedSpecifications.reserveCapacity(capacity)
        while assignedSpecifications.count < capacity {
            assignedSpecifications.append(requested[assignedSpecifications.count % requested.count])
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for specification in assignedSpecifications {
            let layer = CALayer()
            layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            layer.bounds = CGRect(origin: .zero, size: specification.frame.size)
            layer.contentsGravity = .resizeAspectFill
            layer.masksToBounds = true
            layer.cornerRadius = 3
            layer.backgroundColor = NSColor.darkGray.cgColor
            layer.position = CGPoint(x: -maximumDisplacement, y: -maximumDisplacement)
            layer.transform = CATransform3DMakeScale(0.001, 0.001, 1)
            rootLayer.addSublayer(layer)
            slots.append(Slot(layer: layer, logicalID: specification.id))
        }
        CATransaction.commit()
        metrics.setLayerCounts(live: slots.count, bound: capacity)
    }

    private func drawFrame(timestamp: CFTimeInterval, deltaTime: CGFloat, advancePhases: Bool) {
        guard !layout.rows.isEmpty, !slots.isEmpty else { return }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        if advancePhases {
            for row in rowPhases.indices {
                // The unbounded phase is what lets copy-aware exit history observe
                // a cell crossing an edge. Reducing it modulo the period silently
                // stops every future deck advance.
                rowPhases[row] += rowVelocities[row] * deltaTime
            }
        }

        let radiusTarget = cursor == nil
            ? minimumGravityRadius
            : minimumGravityRadius * Self.hoverRadiusMultiple
        if reduceMotion {
            radiusPosition = radiusTarget
            radiusVelocity = 0
        } else {
            let radiusStep = GravityField.spring(
                position: radiusPosition,
                velocity: radiusVelocity,
                target: radiusTarget,
                deltaTime: deltaTime,
                angularFrequency: Self.positionFrequency
            )
            radiusPosition = radiusStep.position
            radiusVelocity = radiusStep.velocity
        }

        advanceCamera(deltaTime: deltaTime)

        let candidates = visibleCandidates()
        rotateDeckForExitedCopies(candidates)
        selectCursorFocal(from: candidates)
        reconcileSlots(with: candidates, timestamp: timestamp)

        var assignedCandidates: [ScreenCandidate] = []
        assignedCandidates.reserveCapacity(slots.count)
        for position in slots.indices {
            guard let copyID = slots[position].copyID,
                  let candidate = candidates.first(where: { $0.id == copyID }) else { continue }
            assignedCandidates.append(candidate)
            update(slot: position, candidate: candidate, timestamp: timestamp, deltaTime: deltaTime)
        }
        currentCandidates = assignedCandidates
    }

    /// Where a copy sits on screen before the camera is applied.
    ///
    /// Derived from the layout rather than looked up in `currentCandidates`,
    /// because the pan has to be known *before* candidates are gathered — the
    /// camera decides which part of the wall is on screen at all.
    private func unpannedCentre(of copyID: CellCopyID) -> CGPoint? {
        guard let specification = specifications[copyID.logical],
              copyID.logical.row < rowPhases.count,
              layout.period.width > 0 else { return nil }
        let offset = rowPhases[copyID.logical.row] + CGFloat(copyID.copy) * layout.period.width
        return specification.frame.offsetBy(dx: offset, dy: 0).center
    }

    /// Springs the open/close transition and recomputes the pan from scratch every
    /// frame. Recomputing rather than integrating is the point: the focal cell's
    /// row is still drifting, so a pan carried over from last frame would be stale
    /// by exactly the distance the row moved.
    private func advanceCamera(deltaTime: CGFloat) {
        let target: CGFloat = detailFocalID == nil ? 0 : 1
        if reduceMotion {
            // Reduce Motion forbids the animation, not the layout: detail still
            // centres its photograph, it just cuts there instead of panning.
            detailProgress = target
            detailProgressVelocity = 0
        } else {
            let step = GravityField.spring(
                position: detailProgress,
                velocity: detailProgressVelocity,
                target: target,
                deltaTime: deltaTime,
                angularFrequency: Self.positionFrequency
            )
            detailProgress = step.position
            detailProgressVelocity = step.velocity
        }

        if detailFocalID == nil, detailProgress <= Self.cameraSettleEpsilon {
            detailProgress = 0
            detailProgressVelocity = 0
            lastDetailFocalID = nil
            pan = .zero
            return
        }
        // While closing there is no focal cell to aim at any more, so the pan keeps
        // resolving against the cell it *was* opened on until it reaches zero —
        // otherwise the wall would snap back in a single frame.
        guard let anchor = detailFocalID ?? lastDetailFocalID,
              let focalCentre = unpannedCentre(of: anchor) else {
            pan = .zero
            return
        }
        pan = WallCamera.pan(
            focalCentre: focalCentre,
            viewportCentre: CGPoint(x: viewport.midX, y: viewport.midY),
            progress: detailProgress
        )
    }

    private func visibleCandidates() -> [ScreenCandidate] {
        // Query the layout through the camera: shift the window by -pan, then shift
        // the frames it returns back by +pan. Skipping this and panning the root
        // layer instead would leave the wall's leading edge unpopulated, because
        // the candidate window would still be centred on the un-panned viewport.
        let expanded = viewport
            .insetBy(dx: -maximumDisplacement, dy: -maximumDisplacement)
            .offsetBy(dx: -pan.x, dy: -pan.y)
        let layoutViewport = expanded.offsetBy(dx: 0, dy: Self.layoutMargin)
        let visible = layout.visibleCells(in: layoutViewport, rowPhases: rowPhases)
        let candidates = visible.compactMap { visibleCell -> ScreenCandidate? in
            let logicalID = LogicalCellID(row: visibleCell.rowIndex, cell: visibleCell.cellIndex)
            guard selectedLogicalIDs.contains(logicalID),
                  let specification = specifications[logicalID],
                  layout.period.width > 0 else { return nil }
            let phase = rowPhases[visibleCell.rowIndex]
            let copyOffset = (visibleCell.frame.minX - specification.frame.minX - phase)
                / layout.period.width
            let copy = Int(copyOffset.rounded())
            return ScreenCandidate(
                id: CellCopyID(logical: logicalID, copy: copy),
                frame: visibleCell.frame.offsetBy(dx: pan.x, dy: pan.y - Self.layoutMargin)
            )
        }
        guard candidates.count > slots.count else { return candidates }
        let centre = CGPoint(x: viewport.midX, y: viewport.midY)
        return Array(candidates.sorted {
            squaredDistance($0.frame.center, centre) < squaredDistance($1.frame.center, centre)
        }.prefix(slots.count))
    }

    private func rotateDeckForExitedCopies(_ candidates: [ScreenCandidate]) {
        let movingRightByRow = rowVelocities.map { $0 > 0 }
        var currentFrames: [CellCopyID: CGRect] = [:]
        currentFrames.reserveCapacity(candidates.count)
        for candidate in candidates {
            currentFrames[candidate.id] = candidate.frame
            guard let previous = previousFrames[candidate.id],
                  WallLayout.hasFullyExitedViewport(
                    previousFrame: previous,
                    currentFrame: candidate.frame,
                    viewport: viewport,
                    movingRight: movingRightByRow[candidate.id.logical.row]
                  ),
                  let specification = specifications[candidate.id.logical] else { continue }
            guard detailProgress <= Self.cameraSettleEpsilon,
                  let nextAsset = deckState.deck.next(
                    bucket: specification.bucket,
                    preferring: specification.prominence
                  ) else { continue }
            // Existing copies keep their pixels. The next copy to be assigned gets
            // the new asset, so no on-screen layer changes contents at the seam.
            latestAssets[candidate.id.logical] = nextAsset
        }
        previousFrames = currentFrames
    }

    private func selectCursorFocal(from candidates: [ScreenCandidate]) {
        guard let cursor, !suppressesCursorFocal else { return }
        let visible = candidates.filter { $0.frame.intersects(viewport) }
        let incumbent = currentFocalID.flatMap { focal in visible.firstIndex(where: { $0.id == focal }) }
        let gravityCandidates = visible.enumerated().map {
            GravityField.Candidate(index: $0.offset, frame: $0.element.frame)
        }
        guard let selected = gravityField.focalCell(
            candidates: gravityCandidates,
            incumbent: incumbent,
            cursor: cursor
        ) else {
            changeFocal(to: nil)
            return
        }
        changeFocal(to: visible[selected].id)
    }

    private func reconcileSlots(with candidates: [ScreenCandidate], timestamp: CFTimeInterval) {
        let identities = Set(candidates.map(\.id))
        for position in slots.indices {
            guard let copyID = slots[position].copyID, !identities.contains(copyID) else { continue }
            release(slot: position)
        }

        for candidate in candidates {
            if let current = slots.firstIndex(where: { $0.copyID == candidate.id }) {
                slots[current].baseFrame = candidate.frame
                continue
            }
            guard let available = slots.firstIndex(where: {
                $0.logicalID == candidate.id.logical && $0.copyID == nil
            }) else { continue }

            slots[available].copyID = candidate.id
            slots[available].baseFrame = candidate.frame
            let firstAppearance = appearedCells.insert(candidate.id.logical).inserted && !reduceMotion
            if firstAppearance {
                let offset = crystalliseOffset(for: candidate.id.logical)
                slots[available].position = CGPoint(
                    x: candidate.frame.midX + offset.x,
                    y: candidate.frame.midY + offset.y
                )
                slots[available].scale = 0.001
                let distance = hypot(candidate.frame.midX - viewport.midX, candidate.frame.midY - viewport.midY)
                slots[available].revealAt = timestamp + min(Self.crystalliseStagger, distance / 2_000)
            } else {
                slots[available].position = candidate.frame.center
                slots[available].velocity = .zero
                slots[available].scale = candidate.id == currentFocalID ? Self.focalScale : 1
                slots[available].scaleVelocity = 0
                slots[available].revealAt = timestamp
            }

            guard let assetID = latestAssets[candidate.id.logical] else { continue }
            requestThumbnail(
                for: available,
                assetID: assetID,
                bucket: candidate.id == currentFocalID ? .focal : .wall
            )
        }
    }

    private func update(
        slot position: Int,
        candidate: ScreenCandidate,
        timestamp: CFTimeInterval,
        deltaTime: CGFloat
    ) {
        let isFocal = candidate.id == currentFocalID
        let targetPosition: CGPoint
        if reduceMotion || isFocal || cursor == nil {
            targetPosition = candidate.frame.center
        } else {
            targetPosition = gravityField.displacedCenter(
                cursor: cursor!,
                cellFrame: candidate.frame,
                cellIndex: position
            )
        }
        let targetScale: CGFloat = timestamp < slots[position].revealAt ? 0.001 : (isFocal ? Self.focalScale : 1)

        if reduceMotion {
            slots[position].position = targetPosition
            slots[position].velocity = .zero
            slots[position].scale = isFocal ? Self.focalScale : 1
            slots[position].scaleVelocity = 0
        } else {
            let horizontal = GravityField.spring(
                position: slots[position].position.x,
                velocity: slots[position].velocity.x,
                target: targetPosition.x,
                deltaTime: deltaTime,
                angularFrequency: Self.positionFrequency
            )
            let vertical = GravityField.spring(
                position: slots[position].position.y,
                velocity: slots[position].velocity.y,
                target: targetPosition.y,
                deltaTime: deltaTime,
                angularFrequency: Self.positionFrequency
            )
            let scale = GravityField.spring(
                position: slots[position].scale,
                velocity: slots[position].scaleVelocity,
                target: targetScale,
                deltaTime: deltaTime,
                angularFrequency: Self.scaleFrequency
            )
            slots[position].position = CGPoint(x: horizontal.position, y: vertical.position)
            slots[position].velocity = CGPoint(x: horizontal.velocity, y: vertical.velocity)
            slots[position].scale = scale.position
            slots[position].scaleVelocity = scale.velocity
        }

        slots[position].layer.position = slots[position].position
        slots[position].layer.transform = CATransform3DMakeScale(
            slots[position].scale,
            slots[position].scale,
            1
        )
        slots[position].layer.zPosition = isFocal ? 1 : 0
    }

    private func changeFocal(to focalID: CellCopyID?) {
        guard focalID != currentFocalID else { return }
        let previous = currentFocalID
        currentFocalID = focalID
        for position in slots.indices {
            guard let copyID = slots[position].copyID,
                  copyID == previous || copyID == focalID,
                  let assetID = slots[position].assetID else { continue }
            requestThumbnail(
                for: position,
                assetID: assetID,
                bucket: copyID == focalID ? .focal : .wall
            )
        }
    }

    private func requestThumbnail(
        for slot: Int,
        assetID: String,
        bucket: ThumbnailService.Bucket
    ) {
        thumbnailTasks[slot]?.cancel()
        let token = slotTable.assign(slot: slot, assetID: assetID)
        slots[slot].assetID = assetID

        thumbnailTasks[slot] = Task { @MainActor [weak self, service] in
            for await delivery in await service.deliveries(for: assetID, bucket: bucket) {
                guard let self else { break }
                let disposition: ThumbnailDisposition
                let image: ThumbnailImage?
                switch delivery {
                case .image(let thumbnail):
                    image = thumbnail
                    disposition = ThumbnailArrival.disposition(
                        token: token,
                        in: self.slotTable,
                        isDegraded: thumbnail.isDegraded,
                        hasImage: true,
                        wasCancelled: false
                    )
                case .unavailable:
                    image = nil
                    disposition = ThumbnailArrival.disposition(
                        token: token,
                        in: self.slotTable,
                        isDegraded: false,
                        hasImage: false,
                        wasCancelled: false
                    )
                }

                switch disposition {
                case .applyDegraded, .applyFinal:
                    guard let image else { continue }
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.slots[slot].layer.contents = image.cgImage
                    CATransaction.commit()
                case .discardStale:
                    self.metrics.recordStaleThumbnail()
                case .discardFailed:
                    break
                }

                if disposition == .applyFinal || disposition == .discardStale || disposition == .discardFailed {
                    break
                }
            }
        }
    }

    private func release(slot position: Int) {
        thumbnailTasks[position]?.cancel()
        thumbnailTasks[position] = nil
        if slots[position].assetID != nil { slotTable.release(slot: position) }
        slots[position].copyID = nil
        slots[position].assetID = nil
        slots[position].baseFrame = .zero
        slots[position].velocity = .zero
        slots[position].scaleVelocity = 0
        slots[position].layer.position = CGPoint(x: -maximumDisplacement, y: -maximumDisplacement)
        slots[position].layer.transform = CATransform3DMakeScale(0.001, 0.001, 1)
        slots[position].layer.zPosition = 0
    }

    private func cancelThumbnailTasks() {
        thumbnailTasks.values.forEach { $0.cancel() }
        thumbnailTasks.removeAll(keepingCapacity: true)
    }

    /// Hit testing reads each slot's *current* spring position and scale — the
    /// exact values written to the layer on the last frame — never the spring's
    /// target.
    ///
    /// Recomputing the target here looks equivalent and is not. The springs lag
    /// their target by design, and that lag *is* the honeycomb reaction. Testing
    /// against the target would therefore disagree with what is on screen for
    /// precisely as long as the wall is still reacting, which is when the user is
    /// most likely to click. Reading the slot also means there is only one
    /// displacement formula in the renderer rather than two that must agree.
    private func hitTestCell(at point: CGPoint) -> CellCopyID? {
        currentCandidates.reversed().first { candidate in
            guard let slot = slots.firstIndex(where: { $0.copyID == candidate.id }) else { return false }
            let centre = slots[slot].position
            let scale = slots[slot].scale
            let size = CGSize(width: candidate.frame.width * scale, height: candidate.frame.height * scale)
            return CGRect(
                x: centre.x - size.width / 2,
                y: centre.y - size.height / 2,
                width: size.width,
                height: size.height
            ).contains(point)
        }?.id
    }

    private func crystalliseOffset(for id: LogicalCellID) -> CGPoint {
        var value = UInt64(truncatingIfNeeded: id.row &* 31 &+ id.cell) &+ 0x9E37_79B9_7F4A_7C15
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        value ^= value >> 31
        let angle = CGFloat(value) / CGFloat(UInt64.max) * 2 * .pi
        return CGPoint(x: cos(angle) * Self.crystalliseOffset, y: sin(angle) * Self.crystalliseOffset)
    }

    private func navigationScore(
        from origin: CGPoint,
        to candidate: CGPoint,
        direction: KeyboardDirection
    ) -> CGFloat {
        let horizontal = abs(candidate.x - origin.x)
        let vertical = abs(candidate.y - origin.y)
        switch direction {
        case .left, .right: return horizontal + vertical * 2
        case .up, .down:    return vertical + horizontal * 2
        }
    }

    private static func signature(for index: MediaIndex, revision: Int) -> LibrarySignature {
        LibrarySignature(
            revision: revision,
            count: index.count,
            firstID: index.assets.first?.id,
            lastID: index.assets.last?.id
        )
    }

    /// Builds this renderer's deck. Held for the renderer's lifetime and rebuilt
    /// only when the library signature changes, which is what keeps the
    /// `O(library)` shuffle off the resize path.
    ///
    /// Deliberately per-renderer rather than shared. `RotationDeck` is mutable —
    /// `next` advances a cursor — so one instance behind a `WindowGroup` would let
    /// two windows deal from the same piles: each wall would skip the assets the
    /// other drew, and its sequence would depend on whether another window
    /// happened to be drifting. Two walls should rotate independently, and the
    /// seed already makes each one reproducible on its own.
    private static func makeDeck(
        for index: MediaIndex,
        revision: Int,
        metrics: WallMetrics
    ) -> HeldDeck {
        let state = HeldDeck(
            signature: Self.signature(for: index, revision: revision),
            deck: RotationDeck(assets: index.assets, seed: WallPlan.seed)
        )
        metrics.recordDeckBuild(revision: revision)
        return state
    }
}

private extension CGRect {
    var center: CGPoint { CGPoint(x: midX, y: midY) }
}

private func squaredDistance(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
    let horizontal = first.x - second.x
    let vertical = first.y - second.y
    return horizontal * horizontal + vertical * vertical
}
