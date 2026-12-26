import CoreGraphics
import Foundation
import Observation

enum LibraryZoom { case fit, actual, custom }

enum LibraryKey { case left, right, up, down, home, end, open, escape, fit, actual, scan, copy, save, refresh }

@MainActor @Observable
final class LibraryModel {
    typealias ListLoader = @MainActor (_ shared: Bool, _ cursor: String?) async throws -> LibraryPage
    typealias ImageLoader = @MainActor (_ shared: Bool, _ id: String, _ thumbnail: Bool) async throws -> CGImage

    private(set) var hasShared = false
    private(set) var shared = false
    private(set) var items: [LibraryItem] = []
    private(set) var nextCursor: String?
    private(set) var listing = false
    private(set) var listError: String?
    private(set) var thumbnails: [String: CGImage] = [:]
    private(set) var failed: Set<String> = []
    var selection: String?

    private(set) var opened: LibraryItem?
    private(set) var image: CGImage?
    private(set) var imageError: String?
    var zoom = LibraryZoom.fit
    private(set) var toast: String?

    /// Set by the grid so that the up and down keys move by a full row.
    @ObservationIgnored var columns = 1
    @ObservationIgnored var rightToLeft = false
    @ObservationIgnored var onCopy: (CGImage) -> Void = { _ in }
    @ObservationIgnored var onSave: (CGImage) -> Bool = { _ in false }
    @ObservationIgnored var onScan: (CGImage) -> Void = { _ in }
    @ObservationIgnored var onCancelScan: () -> Void = {}
    @ObservationIgnored var onClose: () -> Void = {}

    @ObservationIgnored private let loadPage: ListLoader
    @ObservationIgnored private let loadImage: ImageLoader
    @ObservationIgnored private(set) var needsRefresh = true
    @ObservationIgnored private var sourceGeneration = 0
    @ObservationIgnored private var listTask: Task<Void, Never>?
    @ObservationIgnored private var imageTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var visible: Set<String> = []
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var loading: Set<String> = []
    private static let thumbnailLimit = 120
    private static let parallelThumbnails = 4

    init(list: @escaping ListLoader, image: @escaping ImageLoader) {
        loadPage = list
        loadImage = image
    }

    var openedIndex: Int? { index(of: opened?.id) }
    var canGoBack: Bool { (openedIndex ?? 0) > 0 }
    var canGoForward: Bool { openedIndex.map { $0 + 1 < items.count } ?? false }

    // MARK: List

    func setHasShared(_ value: Bool) {
        hasShared = value
        if !value { setShared(false) }
    }

    func setShared(_ value: Bool) {
        guard value != shared else { return }
        shared = value
        reset()
        refresh()
    }

    /// Drops what came from the previous shared library. Local captures stay as they are.
    func resetShared() {
        if shared { reset() }
    }

    private func reset() {
        sourceGeneration += 1
        listTask?.cancel()
        closeViewer(refreshing: false)
        listing = false
        listError = nil
        items = []
        nextCursor = nil
        selection = nil
        thumbnails = [:]
        failed = []
        queue = []
        loading = []
        needsRefresh = true
    }

    func invalidate() { needsRefresh = true }

    func refreshIfNeeded() {
        if needsRefresh, !listing, opened == nil { refresh() }
    }

    func refresh() {
        // The viewer keeps the order it is navigating until it closes.
        guard !listing, opened == nil else {
            needsRefresh = true
            return
        }
        needsRefresh = false
        failed = []
        request(cursor: nil)
    }

    private func request(cursor: String?) {
        listing = true
        listError = nil
        let generation = sourceGeneration
        listTask = Task {
            let result: Result<LibraryPage, any Error>
            do { result = .success(try await loadPage(shared, cursor)) } catch { result = .failure(error) }
            guard generation == sourceGeneration else { return }
            listing = false
            finish(result, first: cursor == nil)
        }
    }

    private func finish(_ result: Result<LibraryPage, any Error>, first: Bool) {
        if first, opened != nil {
            needsRefresh = true
            return
        }
        switch result {
        case .failure(let error):
            listError = error.localizedDescription
        case .success(let page):
            var known = first ? [] : Set(items.map(\.id))
            let fresh = page.items.filter { known.insert($0.id).inserted }
            items = first ? fresh : items + fresh
            nextCursor = page.nextCursor
            if index(of: selection) == nil { selection = items.first?.id }
            for id in visible { enqueue(id) }
            if !needsRefresh { loadMoreIfNeeded() }
        }
        refreshIfNeeded()
    }

    /// Loads the next page once the last rows are on screen. Failed pages wait for more scrolling.
    private func loadMoreIfNeeded() {
        guard !listing, let nextCursor else { return }
        let nearEnd = items.suffix(max(columns, 1) * 2).contains { visible.contains($0.id) }
        let viewerNearEnd = openedIndex.map { $0 + 2 >= items.count } ?? false
        if nearEnd || viewerNearEnd { request(cursor: nextCursor) }
    }

    private func index(of id: String?) -> Int? {
        id.flatMap { id in items.firstIndex { $0.id == id } }
    }

    // MARK: Thumbnails

    func appeared(_ id: String) {
        visible.insert(id)
        enqueue(id)
        loadMoreIfNeeded()
    }

    func disappeared(_ id: String) {
        visible.remove(id)
        queue.removeAll { $0 == id }
    }

    private func enqueue(_ id: String) {
        guard thumbnails[id] == nil, !failed.contains(id), !loading.contains(id), !queue.contains(id),
              let index = index(of: id), items[index].hasThumbnail else { return }
        queue.append(id)
        loadThumbnails()
    }

    private func loadThumbnails() {
        while loading.count < Self.parallelThumbnails, !queue.isEmpty {
            let id = queue.removeFirst()
            loading.insert(id)
            let generation = sourceGeneration
            Task {
                let thumbnail = try? await loadImage(shared, id, true)
                guard generation == sourceGeneration else { return }
                loading.remove(id)
                if let thumbnail {
                    thumbnails[id] = thumbnail
                    trimThumbnails()
                } else {
                    failed.insert(id)
                }
                loadThumbnails()
            }
        }
    }

    private func trimThumbnails() {
        let excess = thumbnails.count - Self.thumbnailLimit
        guard excess > 0 else { return }
        for id in thumbnails.keys.filter({ !visible.contains($0) }).prefix(excess) { thumbnails[id] = nil }
    }

    // MARK: Viewer

    func open(_ id: String) {
        guard let index = index(of: id) else { return }
        selection = id
        opened = items[index]
        requestImage()
        loadMoreIfNeeded()
    }

    func step(_ offset: Int) {
        guard let openedIndex, items.indices.contains(openedIndex + offset) else { return }
        open(items[openedIndex + offset].id)
    }

    func closeViewer() { closeViewer(refreshing: true) }

    private func closeViewer(refreshing: Bool) {
        onCancelScan()
        imageTask?.cancel()
        opened = nil
        image = nil
        imageError = nil
        dismissToast()
        if refreshing { refreshIfNeeded() }
    }

    func requestImage() {
        guard let id = opened?.id else { return }
        onCancelScan()
        imageTask?.cancel()
        dismissToast()
        image = nil
        imageError = nil
        zoom = .fit
        imageTask = Task {
            let result: Result<CGImage, any Error>
            do { result = .success(try await loadImage(shared, id, false)) } catch { result = .failure(error) }
            guard !Task.isCancelled else { return }
            switch result {
            case .success(let loaded): image = loaded
            case .failure(let error): imageError = error.localizedDescription
            }
        }
    }

    func copyImage() {
        guard let image else { return }
        onCopy(image)
        flash(L("Copied to clipboard"))
    }

    func saveImage() {
        if let image, onSave(image) { flash(L("Screenshot saved")) }
    }

    func scanImage() {
        guard let image else { return }
        dismissToast()
        onScan(image)
    }

    private func flash(_ message: String) {
        dismissToast()
        toast = message
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { toast = nil }
        }
    }

    private func dismissToast() {
        toastTask?.cancel()
        toast = nil
    }

    // MARK: Keyboard

    /// Returns whether the key did something, so that the window can pass on the rest.
    func handle(_ key: LibraryKey) -> Bool {
        if opened != nil {
            switch key {
            case .left: step(rightToLeft ? 1 : -1)
            case .right: step(rightToLeft ? -1 : 1)
            case .escape: closeViewer()
            case .fit where image != nil: zoom = .fit
            case .actual where image != nil: zoom = .actual
            case .scan where image != nil: scanImage()
            case .copy where image != nil: copyImage()
            case .save where image != nil: saveImage()
            default: return false
            }
            return true
        }
        switch key {
        case .refresh: refresh()
        case .escape: onClose()
        case .open:
            guard let selection else { return false }
            open(selection)
        case .left: return select(offset: rightToLeft ? 1 : -1)
        case .right: return select(offset: rightToLeft ? -1 : 1)
        case .up: return select(offset: -columns)
        case .down: return select(offset: columns)
        case .home: return select(offset: -items.count)
        case .end: return select(offset: items.count)
        default: return false
        }
        return true
    }

    private func select(offset: Int) -> Bool {
        guard let last = items.indices.last else { return false }
        let current = index(of: selection) ?? 0
        var target = current + offset
        if !items.indices.contains(target) {
            // Up on the first row stays put. Down moves to the last item when its row is shorter.
            if offset == -columns, columns > 1 { return true }
            if offset == columns, columns > 1, current / columns == last / columns { return true }
            target = min(max(target, 0), last)
        }
        selection = items[target].id
        return true
    }
}

extension LibraryItem {
    var title: String {
        switch kind {
        case "full": L("Full screen")
        case "region": L("Region")
        default: L("Screenshot")
        }
    }

    var dimensions: String { "\(width) × \(height)" }

    var details: String {
        [time(), device, dimensions + " px"].filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }

    func time(now: Date = .now, calendar: Calendar = .current,
              locale: Locale = Locale(identifier: Languages.current)) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let clock = capturedAt.formatted(style.hour().minute())
        if calendar.isDate(capturedAt, inSameDayAs: now) { return L("Today, %1", clock) }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(capturedAt, inSameDayAs: yesterday) { return L("Yesterday, %1", clock) }
        style = style.day().month(.abbreviated)
        let sameYear = calendar.isDate(capturedAt, equalTo: now, toGranularity: .year)
        return capturedAt.formatted(sameYear ? style.hour().minute() : style.year())
    }
}
