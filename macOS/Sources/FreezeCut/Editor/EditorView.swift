import SwiftUI

struct EditorView: View {
    let model: EditorModel
    let onCapture: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Group {
            if let size = model.pixelSize {
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        ToolRail(model: model)
                        Divider()
                        CanvasHost(view: model.view)
                    }
                    Divider()
                    EditorFooter(model: model, size: size)
                }
            } else {
                EditorLauncher(model: model, onCapture: onCapture)
            }
        }
        .overlay(alignment: .top) {
            if let message = model.message {
                Label(message, systemImage: "checkmark.circle.fill")
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: .capsule)
                    .overlay(Capsule().strokeBorder(.separator))
                    .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
                    .padding(14)
                    .allowsHitTesting(false)
                    .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .animation(.easeOut(duration: 0.18), value: model.message)
        .frame(minWidth: 720, maxWidth: .infinity, minHeight: 440, maxHeight: .infinity)
    }
}

private struct CanvasHost: NSViewRepresentable {
    let view: MarkupScrollView

    func makeNSView(context: Context) -> MarkupScrollView { view }
    func updateNSView(_ view: MarkupScrollView, context: Context) {}
}

/// The empty editor uses the same viewfinder corners as region selection.
private struct EditorLauncher: View {
    let model: EditorModel
    let onCapture: (Bool) -> Void

    var body: some View {
        VStack(spacing: 24) {
            Text(L("Take a screenshot"))
                .font(.largeTitle.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 12) {
                Button { onCapture(true) } label: {
                    LauncherLabel(title: L("Select region"), symbol: "viewfinder", keys: model.regionKeys)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityLabel(L("Select screen region"))
                Button { onCapture(false) } label: {
                    LauncherLabel(title: L("Capture screen"), symbol: "display", keys: model.screenKeys)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel(L("Capture full screen"))
            }
            .controlSize(.large)
            if !model.regionKeys.isEmpty || !model.screenKeys.isEmpty {
                Text(L("The shortcuts work in any app while FreezeCut is in the menu bar."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 52)
        .padding(.vertical, 46)
        .overlay(FrameCorners().stroke(.tint, style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
            .accessibilityHidden(true))
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .windowBackgroundColor))
    }
}

private struct LauncherLabel: View {
    let title: String
    let symbol: String
    let keys: String

    var body: some View {
        HStack(spacing: 8) {
            Label(title, systemImage: symbol)
            if !keys.isEmpty { Text(keys).opacity(0.7).environment(\.layoutDirection, .leftToRight) }
        }
        .padding(.horizontal, 6)
    }
}

private struct FrameCorners: Shape {
    func path(in rect: CGRect) -> Path {
        let rect = rect.insetBy(dx: 1.25, dy: 1.25)
        let length: CGFloat = 30
        var path = Path()
        for (x, dx) in [(rect.minX, length), (rect.maxX, -length)] {
            for (y, dy) in [(rect.minY, length), (rect.maxY, -length)] {
                path.move(to: CGPoint(x: x + dx, y: y))
                path.addLine(to: CGPoint(x: x, y: y))
                path.addLine(to: CGPoint(x: x, y: y + dy))
            }
        }
        return path
    }
}

private struct ToolRail: View {
    let model: EditorModel

    var body: some View {
        VStack(spacing: 4) {
            ForEach(MarkupTool.allCases, id: \.self) { tool in
                let selected = model.style.tool == tool
                Button { model.style.tool = tool } label: {
                    Image(systemName: tool.symbol)
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 40, height: 38)
                }
                .buttonStyle(ChoiceStyle(selected: selected))
                .help("\(L(tool.name))  ·  \(tool.key.uppercased())")
                .accessibilityLabel(L(tool.name))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Spacer()
        }
        .padding(8)
        .background(.bar)
    }
}

private struct EditorFooter: View {
    let model: EditorModel
    let size: CGSize

    var body: some View {
        HStack(spacing: 2) {
            markOptions
            Spacer(minLength: 12)
            Text(verbatim: "\(Int(size.width)) × \(Int(size.height)) px")
                .foregroundStyle(.secondary)
                .environment(\.layoutDirection, .leftToRight)
                .help(L("Screenshot size in pixels"))
            Divider().frame(height: 18).padding(.horizontal, 6)
            zoomButton("minus", L("Zoom out"), key: "−") { model.stepZoom(-1) }
            Button { model.toggleFit() } label: {
                Text(verbatim: "\(Int((model.zoom * 100).rounded()))%").frame(width: 52, height: 26)
            }
            .buttonStyle(ChoiceStyle())
            .help(model.isFit ? L("Fitted to the window. Click for actual size  ·  1")
                              : L("Click to fit the window  ·  0"))
            zoomButton("plus", L("Zoom in"), key: "+") { model.stepZoom(1) }
        }
        .monospacedDigit()
        .lineLimit(1)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private var markOptions: some View {
        let tool = model.style.tool
        let unavailable: String? = switch tool {
        case .blur: L("Blur has no color or stroke")
        case .redact: L("Redact always uses a solid block")
        default: nil
        }
        return HStack(spacing: 2) {
            ForEach(EditorModel.colors, id: \.rgb) { choice in
                let selected = model.style.color == choice.rgb
                Button { model.style.color = choice.rgb } label: {
                    Circle()
                        .fill(Color(cgColor: Markup.cgColor(choice.rgb)))
                        .strokeBorder(.primary.opacity(0.35))
                        .frame(width: 15, height: 15)
                        .padding(3)
                        .overlay(Circle().strokeBorder(.primary, lineWidth: selected ? 1.5 : 0))
                        .frame(width: 26, height: 26)
                }
                .buttonStyle(ChoiceStyle())
                .help(unavailable ?? L(choice.name))
                .accessibilityLabel(L(choice.name))
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Divider().frame(height: 18).padding(.horizontal, 6)
            ForEach(EditorModel.widths, id: \.self) { width in
                let selected = model.style.width == width
                let label = L("%1 px stroke", "\(Int(width))")
                Button { model.style.width = width } label: {
                    Capsule().frame(width: 16, height: 1 + width * 0.4).frame(width: 28, height: 26)
                }
                .buttonStyle(ChoiceStyle(selected: selected))
                .help(unavailable ?? label)
                .accessibilityLabel(label)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .disabled(unavailable != nil)
    }

    private func zoomButton(_ symbol: String, _ label: String, key: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).frame(width: 28, height: 26)
        }
        .buttonStyle(ChoiceStyle())
        .help("\(label)  ·  \(key)")
        .accessibilityLabel(label)
    }
}

/// A borderless button with hover, press and selection backgrounds.
private struct ChoiceStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        ChoiceBody(configuration: configuration, selected: selected)
    }

    private struct ChoiceBody: View {
        let configuration: Configuration
        let selected: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .background(fill, in: .rect(cornerRadius: 7))
                .contentShape(.rect(cornerRadius: 7))
                .opacity(isEnabled ? 1 : 0.3)
                .onHover { hovering = $0 }
        }

        private var fill: AnyShapeStyle {
            if selected { return AnyShapeStyle(.tint.opacity(configuration.isPressed ? 0.28 : 0.18)) }
            guard isEnabled, hovering || configuration.isPressed else { return AnyShapeStyle(.clear) }
            return AnyShapeStyle(.primary.opacity(configuration.isPressed ? 0.14 : 0.07))
        }
    }
}

extension MarkupTool {
    var name: String {
        switch self {
        case .arrow: "Arrow"
        case .pen: "Pen"
        case .rectangle: "Rectangle"
        case .blur: "Blur"
        case .redact: "Redact"
        }
    }

    var symbol: String {
        switch self {
        case .arrow: "arrow.up.right"
        case .pen: "pencil"
        case .rectangle: "rectangle"
        case .blur: "aqi.medium"
        case .redact: "rectangle.inset.filled"
        }
    }

    var key: Character {
        switch self {
        case .arrow: "a"
        case .pen: "p"
        case .rectangle: "r"
        case .blur: "b"
        case .redact: "x"
        }
    }
}
