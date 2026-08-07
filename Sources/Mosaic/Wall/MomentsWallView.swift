import AppKit
import MosaicCore
import QuartzCore
import SwiftUI

@MainActor
struct MomentsWallView: NSViewRepresentable {
    let index: MediaIndex
    let indexRevision: Int
    let service: ThumbnailService

    func makeNSView(context: Context) -> MomentsWallHostView {
        MomentsWallHostView(index: index, indexRevision: indexRevision, service: service)
    }

    func updateNSView(_ view: MomentsWallHostView, context: Context) {
        view.updateLibrary(index: index, revision: indexRevision)
    }

    static func dismantleNSView(_ view: MomentsWallHostView, coordinator: ()) {
        view.stop()
    }
}

@MainActor
final class MomentsWallHostView: NSView {
    private var renderer: WallRenderer!
    private var displayLink: CADisplayLink?
    private var tracking: NSTrackingArea?
    private var notificationTokens: [NSObjectProtocol] = []
    private var accessibilityCellElements: [NSAccessibilityElement] = []
    private var isObserving = false

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    init(index: MediaIndex, indexRevision: Int, service: ThumbnailService) {
        super.init(frame: .zero)
        wantsLayer = true
        let wallLayer = CALayer()
        wallLayer.backgroundColor = NSColor.black.cgColor
        layer = wallLayer
        renderer = WallRenderer(
            rootLayer: wallLayer,
            index: index,
            revision: indexRevision,
            service: service
        )
        renderer.setReduceMotion(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        focusRingType = .exterior
        observeLifecycle()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func updateLibrary(index: MediaIndex, revision: Int) {
        renderer.updateLibrary(index: index, revision: revision)
        refreshAccessibilityElements()
    }

    override func layout() {
        super.layout()
        renderer.resize(to: bounds.size)
        refreshAccessibilityElements()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        rebuildDisplayLink()
        renderer.resize(to: bounds.size, force: true)
        refreshAccessibilityElements()
        updateDisplayLinkPauseState()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        rebuildDisplayLink()
        renderer.resize(to: bounds.size, force: true)
        refreshAccessibilityElements()
    }

    override func updateTrackingAreas() {
        if let tracking { removeTrackingArea(tracking) }
        let options: NSTrackingArea.Options = [
            .mouseMoved,
            .mouseEnteredAndExited,
            .activeInKeyWindow,
            .inVisibleRect,
        ]
        let tracking = NSTrackingArea(rect: bounds, options: options, owner: self, userInfo: nil)
        addTrackingArea(tracking)
        self.tracking = tracking
        super.updateTrackingAreas()
    }

    override func mouseEntered(with event: NSEvent) {
        updateCursor(with: event)
    }

    override func mouseMoved(with event: NSEvent) {
        updateCursor(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        renderer.setCursor(nil)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        renderer.focusCell(at: convert(event.locationInWindow, from: nil))
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123: renderer.moveFocal(.left)
        case 124: renderer.moveFocal(.right)
        case 125: renderer.moveFocal(.down)
        case 126: renderer.moveFocal(.up)
        case 36, 76: renderer.openFocusedDetail()
        case 53:
            if renderer.isDetailOpen {
                renderer.closeDetail()
            } else {
                renderer.clearFocal()
            }
        case 48: window?.makeFirstResponder(self)
        default: super.keyDown(with: event)
        }
    }

    override func accessibilityChildren() -> [Any]? {
        accessibilityCellElements
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
        for token in notificationTokens {
            NotificationCenter.default.removeObserver(token)
            NSWorkspace.shared.notificationCenter.removeObserver(token)
        }
        notificationTokens.removeAll()
        renderer.invalidate()
    }

    @objc private func displayLinkDidFire(_ displayLink: CADisplayLink) {
        renderer.render(displayLink)
    }

    private func updateCursor(with event: NSEvent) {
        renderer.setCursor(convert(event.locationInWindow, from: nil))
    }

    private func rebuildDisplayLink() {
        displayLink?.invalidate()
        displayLink = nil
        guard window != nil else { return }
        let link = displayLink(target: self, selector: #selector(displayLinkDidFire(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
        renderer.resetFrameClock()
    }

    private func observeLifecycle() {
        guard !isObserving else { return }
        isObserving = true

        let centre = NotificationCenter.default
        for name in [
            NSApplication.didBecomeActiveNotification,
            NSApplication.didResignActiveNotification,
            NSWindow.didChangeOcclusionStateNotification,
            NSWindow.didMiniaturizeNotification,
            NSWindow.didDeminiaturizeNotification,
        ] {
            notificationTokens.append(centre.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.updateDisplayLinkPauseState() }
            })
        }
        notificationTokens.append(centre.addObserver(
            forName: NSWindow.didChangeScreenNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.rebuildDisplayLink()
                self.renderer.resize(to: self.bounds.size, force: true)
                self.refreshAccessibilityElements()
                self.updateDisplayLinkPauseState()
            }
        })

        let workspaceCentre = NSWorkspace.shared.notificationCenter
        notificationTokens.append(workspaceCentre.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.renderer.setReduceMotion(
                    NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
                )
            }
        })
    }

    private func updateDisplayLinkPauseState() {
        guard let displayLink else { return }
        let shouldRun = NSApp.isActive
            && window?.isMiniaturized == false
            && window?.occlusionState.contains(.visible) == true
        displayLink.isPaused = !shouldRun
        if !shouldRun { renderer.resetFrameClock() }
    }

    /// Accessibility geometry intentionally snapshots only at layout boundaries.
    /// Updating dozens of elements at display-link cadence would make VoiceOver
    /// compete with the renderer for the same frame budget.
    private func refreshAccessibilityElements() {
        let items = renderer.accessibilityItems()
        accessibilityCellElements = items.map { item in
            let element = NSAccessibilityElement()
            element.setAccessibilityRole(.image)
            element.setAccessibilityLabel(accessibilityLabel(for: item.asset))
            element.setAccessibilityParent(self)
            element.setAccessibilityFrameInParentSpace(item.frame)
            return element
        }
        WallMetrics.shared.setVisibleCellCount(accessibilityCellElements.count)
    }

    private func accessibilityLabel(for asset: MediaAsset) -> String {
        var parts = [asset.kind == .video ? "Video" : "Photo"]
        if let date = asset.creationDate {
            parts.append(Self.dateFormatter.string(from: date))
        }
        if asset.hasLocation { parts.append("location available") }
        return parts.joined(separator: ", ")
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .long
        formatter.timeStyle = .none
        return formatter
    }()
}
