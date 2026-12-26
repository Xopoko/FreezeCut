import AppKit

/// Shows the latest capture in the corner of the screen without taking focus from the current app.
@MainActor
final class CaptureNotification {
    private let drops: DropFiles
    private var panel: NotificationPanel?
    private var timeout: Task<Void, Never>?

    init(drops: DropFiles = DropFiles()) {
        self.drops = drops
        Task.detached(priority: .utility) { drops.removeExpired() }
    }

    /// Stays true while the save panel temporarily replaces the notification.
    var isVisible: Bool { panel != nil }

    func show(_ image: CGImage, png: Data, copied: Bool, onEdit: @escaping () -> Void) {
        dismiss()
        let card = NotificationCard(image: image, png: png, copied: copied, drops: drops)
        let panel = NotificationPanel(card: card)
        self.panel = panel

        card.onEdit = { [weak self] in
            self?.dismiss()
            onEdit()
        }
        card.onCopy = { [weak self, weak panel] in
            ImageActions.copy(png)
            panel?.card.showCopied()
            panel?.place()
            self?.announce(L("Copied to clipboard"))
            self?.startTimeout()
        }
        card.onSave = { [weak self, weak panel] in
            self?.timeout?.cancel()
            panel?.orderOut(nil)
            let saved = ImageActions.save(image, in: nil)
            // Another capture may have replaced this one while the save panel was open.
            guard let self, let panel, panel === self.panel else { return }
            if saved {
                dismiss()
            } else {
                panel.orderFrontRegardless()
                startTimeout()
            }
        }
        card.onDismiss = { [weak self] in self?.dismiss() }
        card.onRelease = { [weak self, weak panel] in
            if let self, let panel, panel === self.panel { startTimeout() }
        }

        panel.place()
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        announce(copied ? L("Screenshot copied") : L("Screenshot captured"))
        startTimeout()
    }

    /// Hides the panel immediately, so that it never appears in the next capture.
    func dismiss() {
        timeout?.cancel()
        timeout = nil
        panel?.close()
        panel = nil
    }

    private func startTimeout() {
        timeout?.cancel()
        guard let panel else { return }
        timeout = Task { [weak self] in
            await panel.fade(to: 1)
            while (try? await Task.sleep(for: .seconds(6))) != nil {
                if panel.isHeld { continue }
                await panel.fade(to: 0)
                if Task.isCancelled { return }
                if !panel.isHeld {
                    self?.dismiss()
                    return
                }
                await panel.fade(to: 1)
            }
        }
    }

    private func announce(_ message: String) {
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: message,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue,
        ])
    }
}

@MainActor
final class NotificationPanel: NSPanel {
    let card: NotificationCard

    init(card: NotificationCard) {
        self.card = card
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        title = L("FreezeCut — Screenshot")
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        animationBehavior = .none
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true

        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.maskImage = Self.roundedMask(radius: 14)
        card.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(card)
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            card.topAnchor.constraint(equalTo: background.topAnchor),
            card.bottomAnchor.constraint(equalTo: background.bottomAnchor),
        ])
        contentView = background
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// Stay while the user points at the card, drags from it, or needs time to reach it with VoiceOver.
    var isHeld: Bool {
        card.isDragging || frame.contains(NSEvent.mouseLocation) || NSWorkspace.shared.isVoiceOverEnabled
    }

    /// Fits the content in the bottom corner of the current screen, or the one under the pointer when first shown.
    func place() {
        let pointer = NSEvent.mouseLocation
        let target = isVisible ? screen : NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
        guard let area = (target ?? .main)?.visibleFrame, let size = contentView?.fittingSize else { return }
        setFrame(NSRect(x: area.maxX - size.width - 16, y: area.minY + 16, width: size.width, height: size.height),
                 display: true)
        invalidateShadow()
    }

    func fade(to alpha: CGFloat) async {
        guard alphaValue != alpha else { return }
        await NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            animator().alphaValue = alpha
        }
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let side = radius * 2 + 1
        let mask = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        mask.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        mask.resizingMode = .stretch
        return mask
    }
}
