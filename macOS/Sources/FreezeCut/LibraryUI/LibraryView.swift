import SwiftUI

struct LibraryView: View {
    @Bindable var model: LibraryModel
    let onSettings: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            // The grid stays alive behind the viewer to keep its scroll position.
            LibraryGrid(model: model)
                .opacity(model.opened == nil ? 1 : 0)
                .allowsHitTesting(model.opened == nil)
                .disabled(model.opened != nil)
                .accessibilityHidden(model.opened != nil)
            if let item = model.opened {
                LibraryViewer(model: model, item: item)
            }
        }
        .frame(minWidth: 560, maxWidth: .infinity, minHeight: 368, maxHeight: .infinity)
        .background(Color(nsColor: .underPageBackgroundColor))
        .overlay(alignment: .top) {
            if let toast = model.toast {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: .capsule)
                    .overlay(Capsule().strokeBorder(.separator))
                    .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
                    .padding(.top, 14)
                    .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
                    .onAppear { AccessibilityNotification.Announcement(toast).post() }
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.toast)
        .navigationTitle(model.opened?.title ?? L("Library"))
        .navigationSubtitle(model.opened?.details ?? count)
        .toolbar {
            if model.opened == nil { listTools } else { viewerTools }
        }
    }

    private var count: String {
        model.items.isEmpty ? "" : L("Screenshots: %1", "\(model.items.count)" + (model.nextCursor == nil ? "" : "+"))
    }

    @ToolbarContentBuilder private var listTools: some ToolbarContent {
        if model.hasShared {
            ToolbarItem(placement: .primaryAction) {
                Picker(L("Screenshot source"), selection: Binding(get: { model.shared }, set: { model.setShared($0) })) {
                    Text(L("This device")).tag(false)
                    Text(L("Shared")).tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel(L("Screenshot source"))
            }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button(L("Refresh"), systemImage: "arrow.clockwise") { model.refresh() }
                .help(L("Refresh") + "  ·  ⌘R")
                .disabled(model.listing)
            Button(L("Settings"), systemImage: "slider.horizontal.3", action: onSettings)
                .help(L("Library settings"))
        }
    }

    @ToolbarContentBuilder private var viewerTools: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button(L("Library"), systemImage: "chevron.backward") { model.closeViewer() }
                .help(L("Back to all screenshots  ·  Esc"))
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button(L("Previous screenshot"), systemImage: "chevron.backward") { model.step(-1) }
                .help(L("Previous screenshot  ·  ←"))
                .disabled(!model.canGoBack)
            Button(L("Next screenshot"), systemImage: "chevron.forward") { model.step(1) }
                .help(L("Next screenshot  ·  →"))
                .disabled(!model.canGoForward)
        }
        ToolbarItem(placement: .primaryAction) {
            // Toggles, unlike a segmented picker, can both be off after a pinch.
            HStack(spacing: 2) {
                Toggle(L("Fit"), isOn: zoomBinding(.fit))
                Toggle("100%", isOn: zoomBinding(.actual))
            }
            .toggleStyle(.button)
            .help(L("Fit  ·  0     Actual size  ·  1"))
            .disabled(model.image == nil)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L("Zoom"))
        }
        ToolbarItemGroup(placement: .primaryAction) {
            Button(L("Scan text"), systemImage: "text.viewfinder") { model.scanImage() }
                .help(L("Scan text  ·  T"))
                .disabled(model.image == nil)
            Button(L("Copy"), systemImage: "doc.on.doc") { model.copyImage() }
                .help(L("Copy to clipboard") + "  ·  ⌘C")
                .disabled(model.image == nil)
            Button(L("Save"), systemImage: "square.and.arrow.down") { model.saveImage() }
                .help(L("Save as PNG") + "  ·  ⌘S")
                .disabled(model.image == nil)
        }
    }

    private func zoomBinding(_ zoom: LibraryZoom) -> Binding<Bool> {
        Binding(get: { model.zoom == zoom }, set: { _ in model.zoom = zoom })
    }
}

private struct LibraryGrid: View {
    let model: LibraryModel
    private static let tileWidth: CGFloat = 200
    private static let spacing: CGFloat = 16
    private static let margin: CGFloat = 20

    var body: some View {
        VStack(spacing: 0) {
            if let error = model.listError, !model.items.isEmpty {
                HStack {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .symbolRenderingMode(.multicolor)
                        .lineLimit(3)
                        .textSelection(.enabled)
                    Spacer()
                    Button(L("Try again")) { model.refresh() }
                }
                .padding(.horizontal, Self.margin)
                .padding(.vertical, 8)
                .background(.yellow.opacity(0.12))
                Divider()
            }
            if model.items.isEmpty { emptyState } else { grid }
        }
    }

    @ViewBuilder private var emptyState: some View {
        Group {
            if let error = model.listError {
                ContentUnavailableView {
                    Label(L("Couldn’t load screenshots"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error).textSelection(.enabled)
                } actions: {
                    Button(L("Try again")) { model.refresh() }
                }
            } else if model.listing || model.needsRefresh {
                ProgressView(L("Loading screenshots…"))
            } else {
                ContentUnavailableView(
                    L("No screenshots yet"), systemImage: "photo.on.rectangle.angled",
                    description: Text(model.shared ? L("Screenshots uploaded from connected devices appear here.")
                                                   : L("Take a screenshot to see it here.")))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var grid: some View {
        GeometryReader { geometry in
            let columns = Self.columns(width: geometry.size.width)
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Self.spacing), count: columns),
                              spacing: 18) {
                        ForEach(model.items) { item in
                            LibraryTile(model: model, item: item)
                                .onAppear { model.appeared(item.id) }
                                .onDisappear { model.disappeared(item.id) }
                        }
                    }
                    .padding(Self.margin)
                }
                .onChange(of: model.selection) { _, selection in
                    if let selection { proxy.scrollTo(selection) }
                }
            }
            .onChange(of: columns, initial: true) { _, columns in model.columns = columns }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("Screenshots"))
    }

    static func columns(width: CGFloat) -> Int {
        max(1, Int((width - 2 * margin + spacing) / (tileWidth + spacing)))
    }
}

private struct LibraryTile: View {
    let model: LibraryModel
    let item: LibraryItem
    @State private var hovered = false

    var body: some View {
        let selected = model.selection == item.id
        let shape = RoundedRectangle(cornerRadius: 10)
        VStack(alignment: .leading, spacing: 3) {
            shape.fill(Color(nsColor: .controlBackgroundColor))
                .aspectRatio(1.6, contentMode: .fit)
                .overlay { preview.padding(10) }
                .overlay { if hovered { shape.fill(.primary.opacity(0.04)) } }
                .overlay { shape.strokeBorder(.separator) }
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 13).strokeBorder(Color.accentColor, lineWidth: 2.5).padding(-3)
                    }
                }
                .padding(.bottom, 5)
            HStack(spacing: 8) {
                Text(item.title).fontWeight(.semibold)
                Text(item.dimensions).foregroundStyle(.secondary).environment(\.layoutDirection, .leftToRight)
            }
            Text([item.time(), item.device].filter { !$0.isEmpty }.joined(separator: "  ·  "))
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .contentShape(.rect)
        .onHover { hovered = $0 }
        .help(item.details)
        // Selecting on the first click must not wait to see whether a second one follows.
        .gesture(TapGesture(count: 2).onEnded { model.open(item.id) })
        .simultaneousGesture(TapGesture().onEnded { model.selection = item.id })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityValue(item.details)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction { model.open(item.id) }
    }

    @ViewBuilder private var preview: some View {
        if let thumbnail = model.thumbnails[item.id] {
            Image(decorative: thumbnail, scale: 1)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
        } else {
            Image(systemName: item.hasThumbnail && !model.failed.contains(item.id) ? "viewfinder" : "photo")
                .font(.title)
                .foregroundStyle(.tertiary)
        }
    }
}

private struct LibraryViewer: View {
    @Bindable var model: LibraryModel
    let item: LibraryItem

    var body: some View {
        Group {
            if let image = model.image {
                LibraryImageView(image: image, zoom: $model.zoom)
            } else if let error = model.imageError {
                ContentUnavailableView {
                    Label(L("Couldn’t open this screenshot"), systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error).textSelection(.enabled)
                } actions: {
                    Button(L("Try again")) { model.requestImage() }
                }
            } else {
                ProgressView(L("Loading full-size screenshot…"))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
