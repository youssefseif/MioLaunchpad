import Cocoa
import CoreImage
import QuartzCore

/// Unica definizione della griglia: 7 colonne × 6 righe = 42 app per pagina.
enum GridMetrics {
    static let columns = 7
    static let rows = 6
    static let pageSize = columns * rows
}

extension Notification.Name {
    static let closeLaunchpad = Notification.Name("CloseLaunchpad")
    static let showContextMenu = Notification.Name("ShowContextMenu")
}

// ─────────────────────────────────────────────────────────────
//  Cache delle icone: caricamento in BACKGROUND
//
//  Prima ogni avvio chiamava NSWorkspace.icon(forFile:) per 120+ app
//  sul main thread: era questa la lentezza all'apertura. Ora la cella
//  chiede l'icona e riceve subito un segnaposto; quando il caricamento
//  in background finisce, le celle visibili si aggiornano sul posto
//  (nessun rebuild della griglia).
// ─────────────────────────────────────────────────────────────

struct AppItem {
    var name: String
    var path: String
    var date: Date
    var isSystem: Bool

    /// Segnaposto finché IconStore non ha finito (in background).
    var icon: NSImage { IconStore.shared.icon(for: path) }
}

struct FolderItem {
    var id: UUID
    var name: String
    var apps: [AppItem]
}

enum LaunchpadEntry {
    case app(AppItem)
    case folder(FolderItem)
}

// ─────────────────────────────────────────────────────────────
//  Persistenza: ~/.classic_launchpad_state.json
//  Solo percorsi e nomi: le icone restano nella IconStore.
// ─────────────────────────────────────────────────────────────
