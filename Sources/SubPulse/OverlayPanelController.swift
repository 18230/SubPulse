import AppKit
import SwiftUI
import Combine

private final class DraggableOverlayPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private final class DraggableHostingView<Content: View>: NSHostingView<Content> {
    var isDragEnabled: Bool = true

    // Only the inner clipped WindowDragArea handles dragging so invisible outer
    // frame areas can NEVER be dragged.
    override var mouseDownCanMoveWindow: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        return isDragEnabled
    }
}

@MainActor
final class OverlayPanelController {
    private var panel: NSPanel?
    private var hostingView: DraggableHostingView<OverlayView>?
    private let coordinator: SubtitleCoordinator
    private let settings: SettingsStore
    private var cancellables: Set<AnyCancellable> = []

    var onOpenHistory: (() -> Void)?
    var onOpenSettings: (() -> Void)?
    var onToggleLock: (() -> Void)?

    init(coordinator: SubtitleCoordinator, settings: SettingsStore) {
        self.coordinator = coordinator
        self.settings = settings
        setupPanel()
        observeSettings()
    }

    private func setupPanel() {
        let width = CGFloat(max(420, min(1400, settings.overlayWidth)))
        let height: CGFloat = 58

        let initialOrigin: NSPoint
        if let sx = settings.overlayOriginX, let sy = settings.overlayOriginY {
            initialOrigin = NSPoint(x: sx, y: sy)
        } else if let screen = NSScreen.main {
            let visible = screen.visibleFrame
            initialOrigin = NSPoint(
                x: visible.midX - width / 2,
                y: visible.minY + 6
            )
        } else {
            initialOrigin = NSPoint(x: 320, y: 80)
        }

        let panel = DraggableOverlayPanel(
            contentRect: NSRect(origin: initialOrigin, size: NSSize(width: width, height: height)),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )

        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = false
        panel.isMovable = true
        panel.isMovableByWindowBackground = false
        panel.acceptsMouseMovedEvents = true
        panel.hidesOnDeactivate = false
        panel.ignoresMouseEvents = settings.clickThrough

        let rootView = OverlayView(
            coordinator: coordinator,
            settings: settings,
            onOpenHistory: { [weak self] in self?.onOpenHistory?() },
            onOpenSettings: { [weak self] in self?.onOpenSettings?() },
            onToggleLock: { [weak self] in self?.onToggleLock?() },
            onClose: { [weak self] in
                guard let self else { return }
                if self.coordinator.isListening && !self.coordinator.mobileMode {
                    self.coordinator.stopListening()
                }
                self.coordinator.setOverlayVisible(false)
            },
            onHeightChange: { [weak self] newHeight in
                self?.resizePanelHeight(to: newHeight)
            }
        )

        let hosting = DraggableHostingView(rootView: rootView)
        hosting.isDragEnabled = !settings.clickThrough
        hosting.wantsLayer = true
        hosting.layer?.backgroundColor = NSColor.clear.cgColor
        hosting.frame = NSRect(origin: .zero, size: NSSize(width: width, height: height))
        hosting.autoresizingMask = [.width, .height]
        panel.contentView = hosting
        self.hostingView = hosting

        NotificationCenter.default.addObserver(
            forName: NSWindow.didMoveNotification,
            object: panel,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let frame = self.panel?.frame else { return }
                self.settings.overlayOriginX = Double(frame.origin.x)
                self.settings.overlayOriginY = Double(frame.origin.y)
            }
        }

        self.panel = panel
        if settings.isOverlayVisible {
            panel.orderFrontRegardless()
        }
    }

    private func observeSettings() {
        settings.$clickThrough
            .receive(on: DispatchQueue.main)
            .sink { [weak self] locked in
                self?.panel?.ignoresMouseEvents = locked
                self?.panel?.isMovable = !locked
                self?.hostingView?.isDragEnabled = !locked
            }
            .store(in: &cancellables)

        settings.$isOverlayVisible
            .receive(on: DispatchQueue.main)
            .sink { [weak self] visible in
                if visible {
                    self?.panel?.orderFrontRegardless()
                } else {
                    self?.panel?.orderOut(nil)
                }
            }
            .store(in: &cancellables)

        settings.$overlayWidth
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newWidth in
                guard let self, let panel = self.panel else { return }
                let clamped = CGFloat(max(420, min(1400, newWidth)))
                var frame = panel.frame
                let delta = clamped - frame.width
                frame.origin.x -= delta / 2
                frame.size.width = clamped
                panel.setFrame(frame, display: true)
            }
            .store(in: &cancellables)
    }

    func show() {
        settings.isOverlayVisible = true
        panel?.orderFrontRegardless()
    }

    private func resizePanelHeight(to rawHeight: CGFloat) {
        guard let panel else { return }
        let targetHeight = max(58, min(180, ceil(rawHeight)))
        var frame = panel.frame
        guard abs(frame.height - targetHeight) >= 1 else { return }
        // Keep the bottom edge pinned so the bar stays flush above the Dock
        frame.size.height = targetHeight
        panel.setFrame(frame, display: true)
    }
}
