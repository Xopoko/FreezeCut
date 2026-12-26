import SwiftUI

struct PreferencesView: View {
    @Bindable var model: PreferencesModel

    var body: some View {
        VStack(spacing: 0) {
            Form {
                general
                capture
            }
            .formStyle(.grouped)
            Divider()
            footer
        }
        .frame(minWidth: 460, minHeight: 360)
        .onChange(of: model.error) { _, error in
            if let error { AccessibilityNotification.Announcement(error).post() }
        }
    }

    private var general: some View {
        Section {
            Picker(L("Language"), selection: $model.settings.language) {
                ForEach(Languages.all, id: \.code) { Text(verbatim: $0.name).tag($0.code) }
            }
            Toggle(L("Start FreezeCut when I sign in"), isOn: $model.startsAtLogin)
                .disabled(model.loginProblem != nil)
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if model.languageChanged { caption(L("Changes apply after FreezeCut restarts.")) }
                caption(model.loginProblem ?? loginNote)
            }
        }
    }

    private var loginNote: String {
#if APP_STORE
        L("macOS opens FreezeCut when you sign in. Manage approval in System Settings → General → Login Items.")
#else
        L("FreezeCut starts in the system tray, ready to capture.")
#endif
    }

    private var capture: some View {
        Section {
            Toggle(L("Show notification after capture"), isOn: $model.settings.showCaptureNotification)
            Toggle(L("Copy screenshots to clipboard"), isOn: $model.settings.autoCopyScreenshot)
            LabeledContent(L("Capture the screen")) { Keycap(keys: "⌘⌥⇧1") }
            LabeledContent(L("Capture a region or window")) {
                Keycap(keys: model.settings.useSystemRegionShortcut ? "⌘⇧5" : "⌘⌥⇧2")
            }
            Toggle(L("Use %1 for region capture", "⌘⇧5"), isOn: $model.settings.useSystemRegionShortcut)
        } header: {
            Text(L("Capture"))
        } footer: {
            caption(L("First turn off Screenshot and recording options in System Settings → Keyboard → "
                      + "Keyboard Shortcuts → Screenshots."))
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            Button(L("Cancel"), role: .cancel) { model.onClose() }
                .keyboardShortcut(.cancelAction)
            Button(L("Save"), action: model.save)
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct Keycap: View {
    let keys: String

    var body: some View {
        Text(verbatim: keys)
            .font(.system(.callout, design: .rounded).weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            .environment(\.layoutDirection, .leftToRight)
    }
}
