import Foundation
import Observation

@MainActor @Observable
final class PreferencesModel {
    /// Reads and changes the login item. Changing it returns an action that restores the previous state.
    struct Login {
        var state: @MainActor () throws -> Bool = LoginItem.state
        var change: @MainActor (Bool) throws -> (() -> Void) = LoginItem.change
    }

    var settings: Settings
    var startsAtLogin: Bool
    private(set) var error: String?
    let loginProblem: String?

    @ObservationIgnored var onClose: () -> Void = {}
    @ObservationIgnored private let savedLanguage: String
    @ObservationIgnored private let wasStartingAtLogin: Bool
    @ObservationIgnored private let login: Login
    @ObservationIgnored private let onSave: (Settings) throws -> Void

    init(settings: Settings, login: Login = Login(), onSave: @escaping (Settings) throws -> Void) {
        var enabled = false
        var problem: String?
        do { enabled = try login.state() } catch { problem = error.localizedDescription }
        self.settings = settings
        self.login = login
        self.onSave = onSave
        savedLanguage = settings.language
        startsAtLogin = enabled
        wasStartingAtLogin = enabled
        loginProblem = problem
    }

    var languageChanged: Bool { settings.language != savedLanguage }

    func save() {
        error = nil
        var undoLogin: (() -> Void)?
        do {
            try settings.validate()
            // Saving an enabled setting again repoints the entry when the app has moved.
            if loginProblem == nil, startsAtLogin || wasStartingAtLogin {
                undoLogin = try login.change(startsAtLogin)
            }
            try onSave(settings)
        } catch {
            undoLogin?()
            self.error = error.localizedDescription
            return
        }
        onClose()
    }
}
