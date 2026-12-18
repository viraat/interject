import Combine
import InterjectCore
import Foundation

enum ModelMode: String, CaseIterable, Codable {
    case fast, full
    var title: String { self == .fast ? "Fast" : "Full" }
    var detail: String { self == .fast ? "Quickest, and light on battery" : "Slightly more accurate, about three times the GPU use" }
    var folder: String { self == .fast ? "nano" : "full" }
}

@MainActor final class Preferences: ObservableObject {
    static let shared = Preferences()
    static let models = URL.applicationSupportDirectory.appending(path: "Interject/Models")
    private let store = UserDefaults.standard

    @Published var hotKey: KeyCombo { didSet { save(hotKey, "hotKey") } }
    @Published var mode: ModelMode { didSet { save(mode, "mode") } }
    @Published var language: String { didSet { save(language, "language") } }
    @Published var removeFillers: Bool { didSet { save(removeFillers, "removeFillers") } }
    @Published var informalMode: Bool { didSet { save(informalMode, "informalMode") } }
    @Published var autoPeriods: Bool { didSet { save(autoPeriods, "autoPeriods") } }
    @Published var allowEllipses: Bool { didSet { save(allowEllipses, "allowEllipses") } }
    @Published var playSounds: Bool { didSet { save(playSounds, "playSounds") } }
    @Published var quickWords: Bool { didSet { save(quickWords, "quickWords") } }
    @Published var showIndicator: Bool { didSet { save(showIndicator, "showIndicator") } }
    @Published var corrections: Corrections { didSet { save(corrections, "corrections") } }
    @Published var voiceCommandsEnabled: Bool { didSet { save(voiceCommandsEnabled, "voiceCommandsEnabled") } }
    @Published var voiceCommands: [VoiceCommand] { didSet { save(voiceCommands, "voiceCommands") } }

    private init() {
        func load<T: Decodable>(_ key: String, _ fallback: T) -> T {
            UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? fallback
        }
        hotKey = load("hotKey", .standard)
        mode = load("mode", .fast)
        language = load("language", "en")
        removeFillers = load("removeFillers", true)
        informalMode = load("informalMode", false)
        autoPeriods = load("autoPeriods", true)
        allowEllipses = load("allowEllipses", false)
        playSounds = load("playSounds", true)
        quickWords = load("quickWords", true)
        showIndicator = load("showIndicator", true)
        corrections = load("corrections", Corrections())
        voiceCommandsEnabled = load("voiceCommandsEnabled", true)
        voiceCommands = load("voiceCommands", VoiceCommand.defaults)
        if !isInstalled(mode), let other = ModelMode.allCases.first(where: isInstalled) { mode = other }
    }

    var textStyle: TextStyle {
        TextStyle(
            allowPeriods: autoPeriods,
            allowEllipses: allowEllipses,
            informal: informalMode,
            stripFillers: removeFillers
        )
    }

    private func save(_ v: some Encodable, _ key: String) { store.set(try? JSONEncoder().encode(v), forKey: key) }

    func isInstalled(_ mode: ModelMode) -> Bool {
        FileManager.default.fileExists(atPath: Self.models.appending(path: "\(mode.folder)/weights.bin").path)
    }
}
