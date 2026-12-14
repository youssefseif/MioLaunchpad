import Cocoa
import CoreImage
import QuartzCore

// ─────────────────────────────────────────────────────────────
//  Persistenza: ~/.classic_launchpad_state.json
//  Solo percorsi e nomi: le icone restano nella IconStore.
// ─────────────────────────────────────────────────────────────

final class LaunchpadStore {
    static let shared = LaunchpadStore()

    struct SavedFolder: Codable {
        var id: UUID
        var name: String
        var apps: [String]
    }

    /// Un elemento dell'ordine utente: un'app oppure una cartella.
    struct SavedEntry: Codable {
        var app: String?
        var folder: SavedFolder?
    }

    struct SavedState: Codable {
        var version: Int = 1
        var user: [SavedEntry] = []
        /// Formato v1: solo percorsi delle app di sistema, senza cartelle.
        var system: [String] = []
        /// Formato v2: gruppo di sistema completo, con cartelle.
        var systemEntries: [SavedEntry]? = nil
    }

    private let fileURL = URL(fileURLWithPath: NSHomeDirectory() + "/.classic_launchpad_state.json")
    private let legacyURL: URL? = FileManager.default.urls(for: .applicationSupportDirectory,
                                                           in: .userDomainMask).first?
        .appendingPathComponent("MioLaunchpad/state.json")

    private(set) var state: SavedState?
    private var loaded = false

    func load() -> SavedState? {
        guard !loaded else { return state }
        loaded = true
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode(SavedState.self, from: data) {
            state = saved
        } else {
            // Primo avvio col formato nuovo: importa l'ordine del vecchio stato
            // (Application Support) per non riordinare il layout dell'utente.
            state = legacyState()
        }
        return state
    }

    private static func saved(_ entry: LaunchpadEntry) -> SavedEntry {
        switch entry {
        case .app(let a):
            return SavedEntry(app: a.path, folder: nil)
        case .folder(let f):
            return SavedEntry(app: nil,
                              folder: SavedFolder(id: f.id, name: f.name,
                                                  apps: f.apps.map { $0.path }))
        }
    }

    func save(user: [LaunchpadEntry], system: [LaunchpadEntry]) {
        let saved = SavedState(
            version: 1,
            user: user.map(Self.saved),
            // Campo storico: le sole app di sistema, per i lettori vecchi.
            system: system.compactMap {
                if case .app(let a) = $0 { return a.path }
                return nil
            },
            systemEntries: system.map(Self.saved)
        )
        state = saved
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Ripristino layout: dimentica anche il vecchio stato, che altrimenti
    /// verrebbe reimportato come "primo avvio".
    func reset() {
        try? FileManager.default.removeItem(at: fileURL)
        state = SavedState()
        loaded = true
    }

    private func legacyState() -> SavedState? {
        struct LegacyFolder: Codable {
            var id: String
            var name: String
            var members: [String]
        }
        struct LegacyState: Codable {
            var order: [String] = []
            var folders: [LegacyFolder] = []
        }
        guard let legacyURL,
              let data = try? Data(contentsOf: legacyURL),
              let old = try? JSONDecoder().decode(LegacyState.self, from: data) else { return nil }
        let foldered = Set(old.folders.flatMap { $0.members })
        var entries: [SavedEntry] = old.order
            .filter { !foldered.contains($0) }
            .map { SavedEntry(app: $0, folder: nil) }
        for f in old.folders where f.members.count >= 2 {
            entries.append(SavedEntry(app: nil,
                                      folder: SavedFolder(id: UUID(uuidString: f.id) ?? UUID(),
                                                          name: f.name, apps: f.members)))
        }
        return SavedState(version: 1, user: entries, system: [])
    }
}
