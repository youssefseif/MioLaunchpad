import Cocoa
import CoreImage
import QuartzCore

// ─────────────────────────────────────────────────────────────
//  Controller — ricerca incrementale e jiggle
// ─────────────────────────────────────────────────────────────
extension LaunchpadWindowController {

    func focusSearch() {
        window?.makeFirstResponder(searchField)
        styleFieldEditor()
        // Il field editor nasce dopo il primo responder: si riapplica subito dopo.
        DispatchQueue.main.async { [weak self] in self?.styleFieldEditor() }
    }

    /// Cursore e selezione bianchi: nessuna barra blu nel campo di ricerca.
    private func styleFieldEditor() {
        guard let editor = searchField.currentEditor() as? NSTextView else { return }
        editor.drawsBackground = false
        editor.textColor = .white
        editor.insertionPointColor = .white
        editor.selectedTextAttributes = [
            .backgroundColor: NSColor.white.withAlphaComponent(0.3),
            .foregroundColor: NSColor.white
        ]
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        styleFieldEditor()
        // AppKit riconfigura il field editor subito dopo l'inizio della
        // modifica: si riapplica appena il setup è finito.
        DispatchQueue.main.async { [weak self] in self?.styleFieldEditor() }
    }

    func controlTextDidChange(_ obj: Notification) {
        let text = searchField.stringValue.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            isSearching = false
            allPages = originalPages
            updateHoverTitleWidth()
            currentPage = 0
        } else {
            isSearching = true
            // Ranking: prima chi inizia col testo, poi chi lo contiene, poi alfabetico
            // Risultati piatti: anche le app dentro le cartelle.
            let flat = originalPages.flatMap { $0 }.flatMap { entry -> [AppItem] in
                switch entry {
                case .app(let app): return [app]
                case .folder(let folder): return folder.apps
                }
            }
            var seen = Set<String>()
            let matches = flat.filter {
                if seen.contains($0.path) { return false }
                seen.insert($0.path)
                return $0.name.lowercased().contains(text)
            }.sorted {
                let a0 = $0.name.lowercased().hasPrefix(text), b0 = $1.name.lowercased().hasPrefix(text)
                if a0 != b0 { return a0 }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            let pageSize = GridMetrics.pageSize
            var searchPages: [[LaunchpadEntry]] = stride(from: 0, to: matches.count, by: pageSize).map { i in
                Array(matches[i..<min(i + pageSize, matches.count)]).map { LaunchpadEntry.app($0) }
            }
            if searchPages.isEmpty { searchPages = [[]] }
            allPages = searchPages
            updateHoverTitleWidth()
            currentPage = 0
            selectedPath = matches.first.map { $0.path }
            emptyLabel.stringValue = "Nessun risultato per “\(searchField.stringValue)”"
        }
        stopKeyRepeat()
        pageCacheDirty = true
        reloadCurrentPage()
        if let p = selectedPath { refreshRing(old: nil, new: p) }
    }

    // — Jiggle —
    func setJiggle(_ on: Bool) {
        guard on != jiggling, !isSearching else { return }
        jiggling = on
        refreshBuiltPages()
    }
}
