import Cocoa
import CoreImage
import QuartzCore

// ─────────────────────────────────────────────────────────────
//  Controller — modello: scansione, pagine, chiavi e cartelle
// ─────────────────────────────────────────────────────────────
extension LaunchpadWindowController {

    // — Costruzione modello: scansione + stato salvato uniti —
    //  Due gruppi ordinati e simmetrici: `userEntries` ("Le tue app") e
    //  `systemEntries` ("App di sistema"). Entrambi possono contenere
    //  cartelle. Il gruppo di un'entry è quello della lista in cui vive,
    //  non una proprietà dell'app: trascinare un'app nell'altro gruppo la
    //  sposta insieme alla cartella che la contiene.
    func rebuildModel() {
        let scan = AppScanner.scan()
        itemByPath = [:]
        for app in scan.userApps + scan.systemApps { itemByPath[app.path] = app }

        var used = Set<String>()
        func claim(_ path: String) -> AppItem? {
            guard let app = itemByPath[path], !used.contains(path) else { return nil }
            used.insert(path)
            return app
        }
        // Ordine salvato di un gruppo: app sparite via, cartelle con <2 app
        // sciolte sul posto (dentro lo stesso gruppo).
        func merge(_ saved: [LaunchpadStore.SavedEntry]) -> [LaunchpadEntry] {
            var result: [LaunchpadEntry] = []
            for entry in saved {
                if let path = entry.app, let app = claim(path) {
                    result.append(.app(app))
                } else if let savedFolder = entry.folder {
                    let apps = savedFolder.apps.compactMap { claim($0) }
                    if apps.count >= 2 {
                        result.append(.folder(FolderItem(id: savedFolder.id,
                                                         name: savedFolder.name,
                                                         apps: apps)))
                    } else if let only = apps.first {
                        result.append(.app(only))
                    }
                }
            }
            return result
        }

        if let saved = LaunchpadStore.shared.load() {
            userEntries = merge(saved.user)
            let savedSystem = saved.systemEntries
                ?? saved.system.map { LaunchpadStore.SavedEntry(app: $0, folder: nil) }
            systemEntries = merge(savedSystem)
        } else {
            // Primo avvio: layout dalla scansione, app per data di aggiunta.
            userEntries = []
            systemEntries = []
        }

        // App nuove (installate dopo l'ultimo avvio): in fondo al loro gruppo.
        for app in scan.userApps where !used.contains(app.path) {
            userEntries.append(.app(app))
            used.insert(app.path)
        }
        for app in scan.systemApps where !used.contains(app.path) {
            systemEntries.append(.app(app))
            used.insert(app.path)
        }

        for group in [EntryGroup.user, .system] {
            for entry in entries(in: group) {
                if case .folder(let folder) = entry {
                    IconStore.shared.request(folder.apps.map { $0.path })
                }
            }
        }
        buildPages()
        LaunchpadStore.shared.save(user: userEntries, system: systemEntries)
        currentPage = min(currentPage, allPages.count - 1)
    }

    /// Impagina i due gruppi (42 per pagina): prima "Le tue app", poi le app
    /// di sistema, che iniziano sempre su una pagina nuova. `systemStartIndex`
    /// è il confine fra i due gruppi e viene ricalcolato a ogni modifica.
    private func buildPages() {
        let size = GridMetrics.pageSize
        func chunks(_ list: [LaunchpadEntry]) -> [[LaunchpadEntry]] {
            stride(from: 0, to: list.count, by: size).map {
                Array(list[$0..<min($0 + size, list.count)])
            }
        }
        var pages = chunks(userEntries)
        systemStartIndex = pages.count
        pages.append(contentsOf: chunks(systemEntries))
        // Mai una pagina vuota in più: se non c'è niente, una pagina sola.
        if pages.isEmpty { pages = [[]] }
        originalPages = pages
        if !isSearching { allPages = originalPages }
        pageCacheDirty = true
        updateHoverTitleWidth()
    }

    /// Misura il titolo più lungo fra le voci visibili: il riquadro del hover
    /// si allarga fino a contenerlo, senza andare a capo.
    func updateHoverTitleWidth() {
        let font = NSFont.systemFont(ofSize: 13, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        var widest: CGFloat = 0
        for page in allPages {
            for entry in page {
                let name: String
                switch entry {
                case .app(let app): name = app.name
                case .folder(let folder): name = folder.name
                }
                widest = max(widest, (name as NSString).size(withAttributes: attrs).width)
            }
        }
        hoverTitleWidth = ceil(widest)
    }

    /// Salva e ridisegna dopo una modifica a ordine/cartelle.
    func commitModel() {
        LaunchpadStore.shared.save(user: userEntries, system: systemEntries)
        buildPages()
        rebuildPagesUI()
        refreshFolderPanel()
    }

    // — Chiavi e indici delle entries —

    func entryKey(_ entry: LaunchpadEntry) -> String {
        switch entry {
        case .app(let app): return app.path
        case .folder(let folder): return "folder:" + folder.id.uuidString
        }
    }

    func entries(in group: EntryGroup) -> [LaunchpadEntry] {
        group == .user ? userEntries : systemEntries
    }

    func setEntries(_ list: [LaunchpadEntry], in group: EntryGroup) {
        if group == .user { userEntries = list } else { systemEntries = list }
    }

    /// Gruppo di una pagina: il confine è `systemStartIndex`.
    func group(forPage page: Int) -> EntryGroup? {
        guard page >= 0, page < allPages.count else { return nil }
        return page >= systemStartIndex ? .system : .user
    }

    func locationOfEntry(key: String) -> (group: EntryGroup, index: Int)? {
        for group in [EntryGroup.user, .system] {
            if let index = entries(in: group).firstIndex(where: { entryKey($0) == key }) {
                return (group, index)
            }
        }
        return nil
    }

    func folder(withID id: UUID) -> FolderItem? {
        for group in [EntryGroup.user, .system] {
            for entry in entries(in: group) {
                if case .folder(let folder) = entry, folder.id == id { return folder }
            }
        }
        return nil
    }

    private func folderLocation(withID id: UUID) -> (group: EntryGroup, index: Int)? {
        for group in [EntryGroup.user, .system] {
            if let index = entries(in: group).firstIndex(where: {
                if case .folder(let folder) = $0 { return folder.id == id }
                return false
            }) {
                return (group, index)
            }
        }
        return nil
    }

    private func locationOfTopLevel(path: String) -> (group: EntryGroup, index: Int)? {
        for group in [EntryGroup.user, .system] {
            if let index = entries(in: group).firstIndex(where: {
                if case .app(let app) = $0 { return app.path == path }
                return false
            }) {
                return (group, index)
            }
        }
        return nil
    }

    /// Pagina/cella → gruppo e indice assoluto dentro quel gruppo.
    func absoluteIndex(page: Int, item: Int) -> (group: EntryGroup, index: Int)? {
        guard let group = group(forPage: page) else { return nil }
        let startPage = group == .user ? 0 : systemStartIndex
        return (group, min(entries(in: group).count,
                           (page - startPage) * GridMetrics.pageSize + item))
    }

    // — Operazioni sulle cartelle —

    /// Crea una cartella nel gruppo del bersaglio; l'app trascinata lascia
    /// il suo gruppo (anche se è l'altro) e la cartella resta dove sta il
    /// bersaglio del drop.
    func createFolder(target: AppItem, dragged: AppItem) {
        guard target.path != dragged.path,
              let targetLoc = locationOfTopLevel(path: target.path),
              let draggedLoc = locationOfTopLevel(path: dragged.path) else { return }
        var list = entries(in: targetLoc.group)
        var targetIndex = targetLoc.index
        if draggedLoc.group == targetLoc.group {
            list.remove(at: draggedLoc.index)
            if draggedLoc.index < targetIndex { targetIndex -= 1 }
        } else {
            var source = entries(in: draggedLoc.group)
            source.remove(at: draggedLoc.index)
            setEntries(source, in: draggedLoc.group)
        }
        list.remove(at: targetIndex)
        let folder = FolderItem(id: UUID(), name: "Cartella", apps: [target, dragged])
        list.insert(.folder(folder), at: min(targetIndex, list.count))
        setEntries(list, in: targetLoc.group)
        selectedPath = nil
        commitModel()
    }

    func addToFolder(_ folderID: UUID, app: AppItem) {
        // Valida prima di toccare qualcosa: se la cartella non c'è o l'app è
        // già dentro, il layout resta invariato.
        guard let current = folderLocation(withID: folderID),
              case .folder(let existing) = entries(in: current.group)[current.index],
              !existing.apps.contains(where: { $0.path == app.path }) else { return }

        if let source = locationOfTopLevel(path: app.path) {
            var list = entries(in: source.group)
            list.remove(at: source.index)
            setEntries(list, in: source.group)
        }
        guard let location = folderLocation(withID: folderID) else { return }
        var list = entries(in: location.group)
        guard case .folder(var folder) = list[location.index] else { return }
        folder.apps.append(app)
        list[location.index] = .folder(folder)
        setEntries(list, in: location.group)
        commitModel()
    }

    /// Toglie un'app dalla cartella e la rimette nella griglia, nello stesso
    /// gruppo della cartella. Se la cartella resta con una sola app, si scioglie.
    func removeAppFromFolder(_ folderID: UUID, app: AppItem) {
        guard let location = folderLocation(withID: folderID) else { return }
        var list = entries(in: location.group)
        guard case .folder(var folder) = list[location.index] else { return }
        folder.apps.removeAll { $0.path == app.path }
        list.remove(at: location.index)
        if folder.apps.count >= 2 {
            list.insert(.folder(folder), at: min(location.index, list.count))
        } else {
            list.insert(contentsOf: folder.apps.map { LaunchpadEntry.app($0) },
                        at: min(location.index, list.count))
        }
        list.append(.app(app))
        setEntries(list, in: location.group)
        commitModel()
    }

    func dissolveFolder(_ id: UUID) {
        guard let location = folderLocation(withID: id) else { return }
        var list = entries(in: location.group)
        guard case .folder(let folder) = list[location.index] else { return }
        list.remove(at: location.index)
        list.insert(contentsOf: folder.apps.map { LaunchpadEntry.app($0) },
                    at: min(location.index, list.count))
        setEntries(list, in: location.group)
        commitModel()
    }

    func renameFolder(_ id: UUID, to newName: String) {
        guard let location = folderLocation(withID: id) else { return }
        var list = entries(in: location.group)
        guard case .folder(var folder) = list[location.index] else { return }
        let clean = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        folder.name = clean.isEmpty ? "Cartella" : clean
        list[location.index] = .folder(folder)
        setEntries(list, in: location.group)
        LaunchpadStore.shared.save(user: userEntries, system: systemEntries)
        buildPages()
        refreshBuiltPages()
        refreshFolderPanel()
    }

    func removeAppEverywhere(_ path: String) {
        for group in [EntryGroup.user, .system] {
            var result: [LaunchpadEntry] = []
            for entry in entries(in: group) {
                switch entry {
                case .app(let app):
                    if app.path != path { result.append(entry) }
                case .folder(var folder):
                    folder.apps.removeAll { $0.path == path }
                    if folder.apps.count >= 2 {
                        result.append(.folder(folder))
                    } else if let only = folder.apps.first {
                        result.append(.app(only))
                    }
                }
            }
            setEntries(result, in: group)
        }
        itemByPath.removeValue(forKey: path)
        commitModel()
    }
}
