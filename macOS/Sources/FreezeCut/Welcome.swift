import SwiftUI

@MainActor
final class WelcomeController: NSWindowController, NSWindowDelegate {
    private let finish: (Bool) -> Void
    private var completed = false

    init(regionKey: String, finish: @escaping (Bool) -> Void) {
        self.finish = finish
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 540, height: 442),
                              styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        super.init(window: window)
        window.title = L("Welcome to FreezeCut")
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isReleasedWhenClosed = false
        window.delegate = self
        let view = WelcomeGuide(regionKey: regionKey) { [weak self] capture in
            self?.completed = true
            self?.close()
            self?.finish(capture)
        }.environment(\.layoutDirection, Locale.Language(identifier: Languages.current)
            .characterDirection == .rightToLeft ? .rightToLeft : .leftToRight)
        window.contentView = NSHostingView(rootView: view)
        window.center()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    func windowWillClose(_ notification: Notification) {
        if !completed { finish(false) }
    }
}

private struct WelcomeGuide: View {
    let regionKey: String
    let finish: (Bool) -> Void
    @State private var markup = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                RoundedRectangle(cornerRadius: 19).fill(.teal.opacity(0.10))
                VStack(spacing: 0) {
                    HStack(spacing: 5) {
                        ForEach([Color.red, .yellow, .green], id: \.self) { color in
                            Circle().fill(color.opacity(0.8)).frame(width: 8)
                        }
                        Spacer()
                    }.padding(12)
                    Divider()
                    HStack(spacing: 20) {
                        Image(systemName: "mountain.2.fill").font(.system(size: 48, weight: .medium))
                            .foregroundStyle(.teal.gradient)
                        VStack(alignment: .leading, spacing: 9) {
                            Text(L("Trail map")).font(.headline)
                            Capsule().fill(.secondary.opacity(0.45)).frame(width: 100, height: 6)
                            Capsule().fill(.secondary.opacity(0.25)).frame(width: 66, height: 6)
                        }
                    }.frame(maxHeight: .infinity)
                }
                .frame(width: 265, height: 147)
                .background(.background, in: RoundedRectangle(cornerRadius: 12))
                .shadow(color: .black.opacity(0.14), radius: 11, y: 5)
                if markup {
                    Image(systemName: "arrow.up.right").font(.system(size: 64, weight: .bold))
                        .foregroundStyle(.orange).offset(x: -116, y: 60)
                    Image(systemName: "pencil.tip.crop.circle.fill").font(.system(size: 44))
                        .symbolRenderingMode(.palette).foregroundStyle(.white, .orange).offset(x: 128, y: 54)
                } else {
                    RoundedRectangle(cornerRadius: 10).stroke(.teal, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                        .frame(width: 293, height: 175)
                    Image(systemName: "cursorarrow").font(.system(size: 38, weight: .medium))
                        .foregroundStyle(.primary).shadow(radius: 1).offset(x: 151, y: 91)
                }
            }.frame(height: 226).accessibilityHidden(true)
            Text(markup ? L("Make it clear") : L("Capture just what you need"))
                .font(.title.bold()).padding(.top, 21)
            Text(markup ? L("Mark it up, copy the result, or reopen the original in Library.")
                        : L("Click a window or the desktop, or drag for a region."))
                .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.top, 7)
            Spacer()
            HStack {
                if markup {
                    Button(L("Back")) { changePage() }
                } else {
                    Text(regionKey).font(.system(.body, design: .rounded).weight(.medium))
                        .padding(.horizontal, 10).padding(.vertical, 5)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                }
                Spacer()
                Button(L("Open FreezeCut")) { finish(false) }
                Button(markup ? L("Try a capture") : L("Continue")) {
                    if markup { finish(true) } else { changePage() }
                }.keyboardShortcut(.defaultAction)
            }.controlSize(.large)
        }.padding(25).padding(.top, 8).frame(width: 540, height: 442)
    }

    private func changePage() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.18)) { markup.toggle() }
    }
}
