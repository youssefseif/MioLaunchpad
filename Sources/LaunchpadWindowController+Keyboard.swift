import Cocoa
import CoreImage
import QuartzCore

// ─────────────────────────────────────────────────────────────
//  Controller — tastiera: frecce, Invio, Esc e ripetizione
// ─────────────────────────────────────────────────────────────
extension LaunchpadWindowController {

    // — Tastiera: frecce navigano la griglia, Invio lancia, Esc chiude a strati —
    func handleKeyDown(_ event: NSEvent) -> Bool {
        // Con una cartella aperta: Esc chiude solo il pannello, il resto dei
        // tasti va al campo nome (se in modifica) e non muove le pagine.
        if let panel = folderPanel {
            if event.keyCode == 53 {
                panel.close()
                return true
            }
            return false
        }
        switch event.keyCode {
        case 53: // Esc: ricerca → jiggle → chiudi
            if isSearching && !searchField.stringValue.isEmpty {
                searchField.stringValue = ""
                controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
                window?.makeFirstResponder(pageContainerView)
                return true
            } else if jiggling {
                setJiggle(false)
                return true
            } else {
                closeLaunchpad()
                return true
            }
        case 123, 124, 125, 126: // frecce
            guard !isSearching else { return false }
            let horizontal = event.keyCode == 123 || event.keyCode == 124
            if event.isARepeat && horizontal && selectedPath == nil {
                // Tasto tenuto premuto: un passo ogni 0.15 s, non uno per
                // ognuno dei ~30 eventi di auto-repeat al secondo.
                continueKeyRepeat(event.keyCode)
            } else {
                stopKeyRepeat()
                moveSelectionOrPage(keyCode: event.keyCode)
            }
            return true
        case 36: // Invio: lancia la selezione
            if let path = selectedPath, let app = itemByPath[path] {
                launch(app: app, fromCell: nil)
                return true
            }
            return false
        default:
            return false
        }
    }

    private func moveSelectionOrPage(keyCode: UInt16) {
        let items = allPages[currentPage]
        if selectedPath == nil {
            if keyCode == 123 { turnPage(direction: -1); return }
            if keyCode == 124 { turnPage(direction: 1); return }
            if let first = items.first { select(pathOf(first)) }
            return
        }
        guard let idx = items.firstIndex(where: { pathOf($0) == selectedPath }) else {
            selectedPath = nil
            return
        }
        let col = idx % GridMetrics.columns
        var target: Int?
        switch keyCode {
        case 123: target = col == 0 ? nil : idx - 1          // ← a inizio riga: pagina prima
        case 124: target = (col == GridMetrics.columns - 1 || idx == items.count - 1) ? nil : idx + 1
        case 126: target = idx - GridMetrics.columns < 0 ? nil : idx - GridMetrics.columns // ↑
        case 125: target = idx + GridMetrics.columns >= items.count ? nil : idx + GridMetrics.columns
        default: break
        }
        if let t = target {
            select(pathOf(items[t]))
        } else {
            // Bordo griglia: cambia pagina e seleziona il bordo opposto
            let dir = (keyCode == 123 || keyCode == 126) ? -1 : 1
            let old = currentPage
            turnPage(direction: dir)
            if currentPage != old {
                let next = allPages[currentPage]
                if keyCode == 123, let last = next.last { select(pathOf(last)) }
                else if let first = next.first { select(pathOf(first)) }
            }
        }
    }

    /// Auto-repeat della freccia: la pagina avanza a passi regolari finché
    /// il tasto resta giù. Gli eventi di ripetizione non accumulano turni.
    private func continueKeyRepeat(_ keyCode: UInt16) {
        keyRepeatDirection = keyCode == 123 ? -1 : 1
        lastKeyRepeatEvent = ProcessInfo.processInfo.systemUptime
        guard keyRepeatTimer == nil else { return }
        let timer = Timer(timeInterval: 0.15, repeats: true) { [weak self] _ in
            guard let self, self.keyRepeatDirection != 0 else { return }
            if ProcessInfo.processInfo.systemUptime - self.lastKeyRepeatEvent > 0.3 {
                self.stopKeyRepeat()   // keyUp perso: fermati da solo
                return
            }
            self.turnPage(direction: self.keyRepeatDirection)
        }
        RunLoop.main.add(timer, forMode: .common)
        keyRepeatTimer = timer
    }

    func stopKeyRepeat() {
        keyRepeatTimer?.invalidate()
        keyRepeatTimer = nil
        keyRepeatDirection = 0
    }

    func pathOf(_ cell: LaunchpadEntry) -> String {
        switch cell {
        case .app(let a): return a.path
        case .folder(let f): return "folder:" + f.id.uuidString
        }
    }

    func select(_ path: String) {
        let old = selectedPath
        selectedPath = path
        refreshRing(old: old, new: path)
    }

    func refreshRing(old: String?, new: String?) {
        guard let cv = collectionView else { return }
        for k in [old, new].compactMap({ $0 }) {
            if let ip = indexPath(forCellPath: k, in: cv),
               let cell = cv.item(at: ip) as? AppCell {
                cell.setSelectedRing()
            }
        }
    }

    func indexPath(forCellPath path: String, in cv: NSCollectionView) -> IndexPath? {
        let p = pageIndex(of: cv)
        guard p >= 0, p < allPages.count else { return nil }
        let items = allPages[p]
        guard let i = items.firstIndex(where: { pathOf($0) == path }) else { return nil }
        return IndexPath(item: i, section: 0)
    }
}
