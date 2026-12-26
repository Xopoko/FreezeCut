import AppKit
import ScreenCaptureKit

enum CaptureError: LocalizedError {
    case permissionDenied
    case screenUnavailable
    case windowUnavailable

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            L("Allow FreezeCut in System Settings → Privacy & Security → Screen & System Audio Recording, then restart the app.")
        case .screenUnavailable:
            L("Could not capture the screen on macOS.")
        case .windowUnavailable:
            L("Could not capture that window. Try again or drag to select a region.")
        }
    }
}

/// Captures the display under the pointer, or a region, window or display chosen on a frozen screen.
@MainActor
final class ScreenCapture {
    /// Whether the last successful capture was a whole display rather than a region or window.
    private(set) var capturedDisplay = false
    private var operation: CaptureOperation?

    init() {}

    /// Throws `CancellationError` when cancelled or when another capture is already running.
    func capture(region: Bool) async throws -> CGImage {
        guard operation == nil else { throw CancellationError() }
        try Task.checkCancellation()

        let operation = CaptureOperation()
        self.operation = operation
        defer {
            if self.operation === operation { self.operation = nil }
        }
        let capture = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { operation.start(region: region, continuation: $0) }
        } onCancel: {
            Task { @MainActor in operation.cancel() }
        }
        capturedDisplay = capture.isDisplay
        return capture.image
    }

    func cancel() {
        operation?.cancel()
        operation = nil
    }
}

private struct Capture: Sendable {
    let image: CGImage
    let isDisplay: Bool
}

/// Resolves exactly once, so cancelling returns immediately even if ScreenCaptureKit stalls.
@MainActor
private final class CaptureOperation {
    private var continuation: CheckedContinuation<Capture, any Error>?
    private var task: Task<Void, Never>?
    private var selector: RegionSelector?

    func start(region: Bool, continuation: CheckedContinuation<Capture, any Error>) {
        self.continuation = continuation
        task = Task {
            do {
                finish(.success(try await run(region: region)))
            } catch let error as SCStreamError where error.code == .userDeclined {
                finish(.failure(CaptureError.permissionDenied))
            } catch let error as CaptureError {
                finish(.failure(error))
            } catch is CancellationError {
                finish(.failure(CancellationError()))
            } catch {
                finish(.failure(CaptureError.screenUnavailable))
            }
        }
    }

    func cancel() {
        finish(.failure(CancellationError()))
        task?.cancel()
        selector?.cancel()
    }

    private func finish(_ result: Result<Capture, any Error>) {
        continuation?.resume(with: result)
        continuation = nil
    }

    private func run(region: Bool) async throws -> Capture {
        guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
            throw CaptureError.permissionDenied
        }

        let targets = region ? NSScreen.screens.compactMap(\.displayID) : [Self.displayUnderPointer()].compactMap(\.self)
        guard !targets.isEmpty else { throw CaptureError.screenUnavailable }
        // Hidden windows are listed too, so this app is always found and excluded below.
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: false)
        try Task.checkCancellation()

        let windows = region ? Self.selectableWindows(in: content) : []
        let displays = try await ScreenshotRenderer.freeze(targets, in: content)
        try Task.checkCancellation()
        guard let first = displays.first else { throw CaptureError.screenUnavailable }
        guard region else { return Capture(image: first.image, isDisplay: true) }

        let desktop = FrozenDesktop(displays: displays)
        let selector = RegionSelector(desktop: desktop, windows: windows.map(\.frame))
        self.selector = selector
        let choice = try await selector.choose()
        self.selector = nil

        switch choice {
        case .display(let index):
            return Capture(image: displays[index].image, isDisplay: true)
        case .region(let area):
            guard let image = desktop.crop(area) else { throw CaptureError.screenUnavailable }
            return Capture(image: image, isDisplay: false)
        case .window(let index):
            return Capture(image: try await capture(windows[index]), isDisplay: false)
        }
    }

    /// Never substitutes the desktop for a window that is unavailable or protected.
    private func capture(_ selected: SCWindow) async throws -> CGImage {
        let timeout = Task {
            try await Task.sleep(for: .seconds(5))
            finish(.failure(CaptureError.windowUnavailable))
        }
        defer { timeout.cancel() }

        // The window may have closed or been minimized since the screen froze.
        guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true),
              let window = content.windows.first(where: {
                  $0.windowID == selected.windowID && $0.isOnScreen
                      && $0.owningApplication?.processID == selected.owningApplication?.processID
              }) else {
            throw CaptureError.windowUnavailable
        }
        try Task.checkCancellation()
        return try await ScreenshotRenderer.image(of: window)
    }
}

@MainActor
enum ScreenshotRenderer {
    static func image(of window: SCWindow) async throws -> CGImage {
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let configuration = Self.configuration(for: filter)
        configuration.ignoreShadowsSingleWindow = true
        configuration.ignoreGlobalClipSingleWindow = true
        configuration.includeChildWindows = false
        configuration.shouldBeOpaque = false
        guard configuration.width > 0, configuration.height > 0,
              let source = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration),
              let image = await Self.normalized(source, opaque: false) else {
            throw CaptureError.windowUnavailable
        }
        return image
    }

    static func freeze(_ targets: [CGDirectDisplayID], in content: SCShareableContent) async throws -> [FrozenDisplay] {
        let ownApplications = content.applications.filter { $0.processID == getpid() }
        let captures = targets.compactMap { id -> Task<FrozenDisplay?, any Error>? in
            guard let display = content.displays.first(where: { $0.displayID == id }) else { return nil }
            let filter = SCContentFilter(display: display, excludingApplications: ownApplications, exceptingWindows: [])
            let configuration = configuration(for: filter)
            let bounds = CGDisplayBounds(id)
            guard !bounds.isEmpty, configuration.width > 0, configuration.height > 0 else { return nil }
            return Task {
                let source = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
                // A display that was disconnected or rearranged meanwhile no longer matches these pixels.
                guard let image = await normalized(source, opaque: true), CGDisplayBounds(id) == bounds else { return nil }
                return FrozenDisplay(id: id, bounds: bounds, image: image)
            }
        }

        var displays: [FrozenDisplay] = []
        var failure: (any Error)?
        for capture in captures {
            do {
                if let display = try await capture.value { displays.append(display) }
            } catch {
                failure = error
            }
        }
        if displays.isEmpty, let failure { throw failure }
        return displays
    }

    private static func configuration(for filter: SCContentFilter) -> SCStreamConfiguration {
        let configuration = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = Int((filter.contentRect.width * scale).rounded())
        configuration.height = Int((filter.contentRect.height * scale).rounded())
        configuration.showsCursor = false
        return configuration
    }

    @concurrent
    private static func normalized(_ image: CGImage, opaque: Bool) async -> CGImage? {
        if !opaque, FrozenDesktop.isBlank(image) { return nil }
        return FrozenDesktop.normalized(image, opaque: opaque)
    }
}

private extension CaptureOperation {
    /// Core Graphics specifies stacking order, ScreenCaptureKit does not.
    private static func selectableWindows(in content: SCShareableContent) -> [SCWindow] {
        let levels = [CGWindowLevelForKey(.normalWindow), CGWindowLevelForKey(.floatingWindow)].map(Int.init)
        let shareable = Dictionary(content.windows.filter { window in
            levels.contains(window.windowLayer) && !window.frame.isEmpty
                && window.owningApplication.map { $0.processID != getpid() } == true
        }.map { ($0.windowID, $0) }, uniquingKeysWith: { first, _ in first })

        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let ordered = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] ?? []
        return ordered.compactMap { entry in
            guard let id = entry[kCGWindowNumber as String] as? CGWindowID,
                  let alpha = entry[kCGWindowAlpha as String] as? Double, alpha > 0 else { return nil }
            return shareable[id]
        }
    }

    /// Never falls back to another display.
    private static func displayUnderPointer() -> CGDirectDisplayID? {
        var display = kCGNullDirectDisplay
        var count: UInt32 = 0
        let point = RegionSelector.pointerLocation
        guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count > 0 else { return nil }
        return display
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
    }
}
