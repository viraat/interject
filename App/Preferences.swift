import Combine
import InterjectCore
import Foundation

enum ModelMode: String, CaseIterable, Codable {
    case fast, balanced, full
    var title: String { switch self { case .fast: "Fast"; case .balanced: "Balanced"; case .full: "Full" } }
    var detail: String {
        switch self {
        case .fast: "Nano only. Quickest, and lightest on battery."
        case .balanced: "Nano while you speak, then the full model rewrites each sentence."
        case .full: "The full model throughout. Most accurate, with about three times the GPU use."
        }
    }
    var live: String { self == .full ? "full" : "nano" }
    var final: String { self == .fast ? "nano" : "full" }
}

@MainActor final class Preferences: ObservableObject {
    static let shared = Preferences()
    static let models = URL.applicationSupportDirectory.appending(path: "Interject/Models")
    private let store = UserDefaults.standard

    @Published var hotKey: KeyCombo { didSet { save(hotKey, "hotKey") } }
    @Published var mode: ModelMode { didSet { save(mode, "mode") } }
    @Published var language: String { didSet { save(language, "language") } }
    @Published var removeFillers: Bool { didSet { save(removeFillers, "removeFillers") } }
    @Published var corrections: Corrections { didSet { save(corrections, "corrections") } }

    private init() {
        func load<T: Decodable>(_ key: String, _ fallback: T) -> T {
            UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) } ?? fallback
        }
        hotKey = load("hotKey", .standard)
        mode = load("mode", .balanced)
        language = load("language", "en")
        removeFillers = load("removeFillers", true)
        corrections = load("corrections", Corrections())
        if !isInstalled(mode), isInstalled(.fast) { mode = .fast }
    }

    private func save(_ v: some Encodable, _ key: String) { store.set(try? JSONEncoder().encode(v), forKey: key) }

    func isInstalled(_ mode: ModelMode) -> Bool {
        Set([mode.live, mode.final]).allSatisfy { FileManager.default.fileExists(atPath: Self.models.appending(path: "\($0)/weights.bin").path) }
    }
}
