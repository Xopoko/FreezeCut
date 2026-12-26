import SwiftUI

struct PreferencesView: View {
    @Bindable var model: PreferencesModel
    @FocusState private var focus: PreferencesModel.Field?

    var body: some View {
        VStack(spacing: 0) {
            Form {
                languageSection
                syncSection
                startupSection
                captureSection
            }
            .formStyle(.grouped)
            .disabled(model.busy)
            Divider()
            footer
        }
        .frame(minWidth: 560, idealWidth: 600, minHeight: 420, idealHeight: 720)
        .onChange(of: model.focus) { _, field in
            guard let field else { return }
            focus = field
            model.focus = nil
        }
        .onChange(of: model.status) { _, status in announce(status) }
        .onChange(of: model.hostStatus) { _, status in
            if model.draft.mode == .host { announce(status) }
        }
    }

    // MARK: Sections

    private var languageSection: some View {
        Section {
            Picker(L("Language"), selection: $model.draft.language) {
                ForEach(Languages.all, id: \.code) { Text(verbatim: $0.name).tag($0.code) }
            }
        } footer: {
            if model.languageChanged { caption(L("Changes apply after FreezeCut restarts.")) }
        }
    }

    @ViewBuilder private var syncSection: some View {
        Section {
            Picker(L("Sync mode"), selection: $model.draft.mode) {
                Text(L("Local only")).tag(PreferencesModel.Mode.local)
                Text(L("Host here")).tag(PreferencesModel.Mode.host)
                Text(L("Connect")).tag(PreferencesModel.Mode.connect)
                Text(L("Advanced")).tag(PreferencesModel.Mode.advanced)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if model.stopsHosting {
                Label(L("Saving this choice will stop hosting the shared library. Its screenshots stay on disk."),
                      systemImage: "exclamationmark.triangle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            switch model.draft.mode {
            case .local: EmptyView()
            case .host: hostRows
            case .connect: connectRows
            case .advanced: advancedRows
            }
        } header: {
            VStack(alignment: .leading, spacing: 3) {
                Text(L("Sync across devices"))
                caption(L("FreezeCut saves screenshots on this device automatically."))
            }
        }
        if model.usesTailscale { tailscaleSection }
        if model.draft.mode != .local { deviceSection }
    }

    @ViewBuilder private var hostRows: some View {
        caption(L("Keep FreezeCut running here so connected devices can browse the shared library."))
        if let status = model.hostStatus { StatusLabel(status: status) }
        Toggle(L("Access from other devices"), isOn: $model.draft.share)
    }

    private var connectRows: some View {
        SecureField(L("Connection code"), text: $model.draft.code,
                    prompt: Text(L("Paste the code from the other computer")))
            .focused($focus, equals: .code)
    }

    @ViewBuilder private var advancedRows: some View {
        caption(L("Connect to a library server you’ve already set up."))
#if !APP_STORE
        Picker(L("Manual connection type"), selection: $model.draft.ssh) {
            Text(L("This computer")).tag(false)
            Text(L("Over SSH")).tag(true)
        }
        if model.draft.ssh {
            VStack(alignment: .leading, spacing: 6) {
                TextField(L("SSH host"), text: $model.draft.sshHost, prompt: Text(verbatim: "screenshots-server"))
                    .focused($focus, equals: .sshHost)
                    .autocorrectionDisabled()
                caption(L("Use an SSH host or alias that already connects without prompting and has a verified host key."))
            }
        }
#endif
        TextField(L("Port"), text: $model.draft.port, prompt: Text(verbatim: String(LibrarySettings().port)))
            .focused($focus, equals: .port)
        SecureField(L("Access token"), text: $model.draft.token, prompt: Text(L("From the library server")))
            .focused($focus, equals: .token)
        Button(L("Test connection"), systemImage: "network", action: model.testConnection)
    }

    private var tailscaleSection: some View {
        Section {
            caption(L("Install Tailscale on both devices and sign in with the same account. "
                      + "It connects them even when they’re on different networks."))
            StatusLabel(status: model.tailscaleStatus)
            // Translated titles can be too long for one line.
            ViewThatFits(in: .horizontal) {
                HStack { tailscaleButtons }
                VStack(alignment: .leading) { tailscaleButtons }
            }
        }
    }

    @ViewBuilder private var tailscaleButtons: some View {
        if model.hostedConnectionCode != nil {
            Button(L("Copy connection code"), systemImage: "doc.on.doc", action: model.copyConnectionCode)
        }
        if model.tailscale == .missing {
            Button(L("Get Tailscale"), systemImage: "arrow.up.forward.square", action: model.openTailscaleDownload)
        }
        Button(L("Check Tailscale"), systemImage: "arrow.clockwise", action: model.refreshTailscale)
    }

    private var deviceSection: some View {
        Section {
            TextField(L("Device name"), text: $model.draft.device, prompt: Text(L("Work laptop")))
                .focused($focus, equals: .device)
            Toggle(L("Upload screenshots from this device"), isOn: $model.draft.upload)
        } footer: {
            caption(L("Uploads the final screenshot when you close it or take another."))
        }
    }

    private var startupSection: some View {
        Section {
            Toggle(L("Start FreezeCut when I sign in"), isOn: $model.draft.login)
                .disabled(model.loginProblem != nil)
        } header: {
            Text(L("Startup"))
        } footer: {
            caption(model.loginProblem ?? startupNote)
        }
    }

    private var startupNote: String {
#if APP_STORE
        L("macOS opens FreezeCut when you sign in. Manage approval in System Settings → General → Login Items.")
#else
        L("FreezeCut starts in the system tray, ready to capture and run your library.")
#endif
    }

    private var captureSection: some View {
        Section {
            Toggle(L("Show notification after capture"), isOn: $model.draft.showNotification)
            Toggle(L("Copy screenshots to clipboard"), isOn: $model.draft.autoCopy)
            LabeledContent(L("Capture a region or window")) {
                Keycap(keys: model.draft.systemRegionShortcut ? "⌘⇧5" : "⌘⌥⇧2")
            }
            LabeledContent(L("Capture the screen")) { Keycap(keys: "⌘⌥⇧1") }
            Toggle(L("Use %1 for region capture", "⌘⇧5"), isOn: $model.draft.systemRegionShortcut)
        } header: {
            Text(L("Capture"))
        } footer: {
            caption(L("First turn off Screenshot and recording options in System Settings → Keyboard → "
                      + "Keyboard Shortcuts → Screenshots."))
        }
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if let status = model.status { StatusLabel(status: status).lineLimit(4) }
            Spacer(minLength: 12)
            Button(model.savedOnce ? L("Close") : L("Cancel"), role: .cancel, action: model.onClose)
                .keyboardShortcut(.cancelAction)
            Button(model.saveTitle, action: model.submit)
                .keyboardShortcut(.defaultAction)
                .disabled(model.busy)
        }
        .controlSize(.large)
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

    private func announce(_ status: PreferencesModel.Status?) {
        if let status { AccessibilityNotification.Announcement(status.text).post() }
    }
}

private struct StatusLabel: View {
    let status: PreferencesModel.Status

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            switch status.kind {
            case .progress: ProgressView().controlSize(.mini).accessibilityHidden(true)
            case .success: symbol("checkmark.circle.fill", .green)
            case .failure: symbol("exclamationmark.triangle.fill", .orange)
            }
            Text(status.text)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func symbol(_ name: String, _ color: Color) -> some View {
        Image(systemName: name).foregroundStyle(color).accessibilityHidden(true)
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
