import Cocoa
import CoreImage
import QuartzCore

extension LaunchpadWindowController {

    // — DataSource / Delegate (ogni pagina ha la sua collection view) —
    func pageIndex(of cv: NSCollectionView) -> Int {
        (cv as? PageCollectionView)?.pageIndex ?? currentPage
    }

    /// Collection view di pagina sotto il punto (in coordinate finestra).
    func pageCollectionView(at windowPoint: NSPoint) -> PageCollectionView? {
        guard let root = window?.contentView else { return nil }
        var view: NSView? = root.hitTest(windowPoint)
        while let current = view {
            if let cv = current as? PageCollectionView { return cv }
            view = current.superview
        }
        return nil
    }

    /// Apre l'app o la cartella dopo un click confermato al mouseUp.
    func activate(_ entry: LaunchpadEntry, cell: AppCell?) {
        switch entry {
        case .app(let app):
            if jiggling { setJiggle(false); return }
            select(app.path)
            launch(app: app, fromCell: cell)
        case .folder(let folder):
            if jiggling { setJiggle(false); return }
            select(entryKey(.folder(folder)))
            openFolderPanel(folder)
        }
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        let p = pageIndex(of: collectionView)
        guard p >= 0, p < allPages.count else { return 0 }
        return allPages[p].count
    }

    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: NSUserInterfaceItemIdentifier("AppCell"), for: indexPath)
        let p = pageIndex(of: collectionView)
        if let cell = item as? AppCell, p >= 0, p < allPages.count, indexPath.item < allPages[p].count {
            let model = allPages[p][indexPath.item]
            cell.hoverTitleWidth = hoverTitleWidth
            cell.configure(with: model, delegate: self,
                           selected: p == currentPage && pathOf(model) == selectedPath)
        }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        // La selezione scatta al mouseDown: qui non si lancia niente, altrimenti
        // ogni trascinamento aprirebbe l'app prima ancora di iniziare il drag.
        // Il click viene confermato al mouseUp (soglia 4 pt, nessun drag).
    }

    /// Indicatore di inserimento fra le celle: view trasparente al posto
    /// della linea verticale blu predefinita di NSCollectionView.
    func collectionView(_ collectionView: NSCollectionView,
                        viewForSupplementaryElementOfKind kind: NSCollectionView.SupplementaryElementKind,
                        at indexPath: IndexPath) -> NSView {
        if kind == NSCollectionView.elementKindInterItemGapIndicator {
            return collectionView.makeSupplementaryView(ofKind: kind,
                                                       withIdentifier: InvisibleGapView.identifier,
                                                       for: indexPath)
        }
        return NSView(frame: .zero)
    }

        // — Drag & drop: cartelle, aggiunte e riordino libero —
    func collectionView(_ collectionView: NSCollectionView,
                        pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        let p = pageIndex(of: collectionView)
        guard !isSearching, folderPanel == nil, p >= 0, p < allPages.count,
              indexPath.item < allPages[p].count else { return nil }
        let pb = NSPasteboardItem()
        pb.setString(entryKey(allPages[p][indexPath.item]), forType: .string)
        return pb
    }

    private func draggedKey(_ info: NSDraggingInfo) -> String? {
        (info.draggingPasteboard.readObjects(forClasses: [NSPasteboardItem.self], options: nil)
            as? [NSPasteboardItem])?.first?.string(forType: .string)
    }

    /// Solo un'app può essere messa SOPRA qualcosa (crea/aggiunge a cartella).
    private func canDrop(_ key: String, on target: LaunchpadEntry) -> Bool {
        guard !key.hasPrefix("folder:"), itemByPath[key] != nil else { return false }
        switch target {
        case .app(let app): return app.path != key
        case .folder: return true
        }
    }

    private func setDropTarget(_ key: String?) {
        guard key != dropTargetKey else { return }
        dropTargetKey = key
        for (page, host) in pagesByIndex {
            guard page >= 0, page < allPages.count else { continue }
            for ip in host.collectionView.indexPathsForVisibleItems() where ip.item < allPages[page].count {
                let cellKey = entryKey(allPages[page][ip.item])
                (host.collectionView.item(at: ip) as? AppCell)?.setDropTarget(cellKey == key)
            }
        }
    }

    func collectionView(_ collectionView: NSCollectionView, validateDrop draggingInfo: NSDraggingInfo,
                        proposedIndexPath: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
                        dropOperation proposedDropOperation: UnsafeMutablePointer<NSCollectionView.DropOperation>) -> NSDragOperation {
        let p = pageIndex(of: collectionView)
        guard !isSearching, folderPanel == nil, p >= 0, p < allPages.count,
              let key = draggedKey(draggingInfo), !key.isEmpty else { return [] }

        // Sopra un'app o una cartella = .on (crea/aggiunge); altrimenti .before.
        if proposedDropOperation.pointee == .on,
           let ip = proposedIndexPath.pointee as IndexPath?,
           ip.item < allPages[p].count,
           canDrop(key, on: allPages[p][ip.item]) {
            setDropTarget(entryKey(allPages[p][ip.item]))
            return .move
        }
        proposedDropOperation.pointee = .before
        setDropTarget(nil)
        return .move
    }

    func collectionView(_ collectionView: NSCollectionView, acceptDrop draggingInfo: NSDraggingInfo,
                        indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation) -> Bool {
        defer { setDropTarget(nil) }
        let p = pageIndex(of: collectionView)
        guard !isSearching, folderPanel == nil, p >= 0, p < allPages.count,
              let key = draggedKey(draggingInfo) else { return false }
        return performDrop(key: key, page: p, item: indexPath.item, operation: dropOperation)
    }

    /// Cuore di acceptDrop, identico per le pagine utente e di sistema.
    @discardableResult
    private func performDrop(key: String, page: Int, item: Int,
                             operation: NSCollectionView.DropOperation) -> Bool {
        guard let target = absoluteIndex(page: page, item: item) else { return false }
        if operation == .on, item < allPages[page].count {
            switch allPages[page][item] {
            case .folder(let folder):
                guard let app = itemByPath[key],
                      folder.apps.allSatisfy({ $0.path != key }) else { return false }
                addToFolder(folder.id, app: app)
                return true
            case .app(let targetApp):
                guard let app = itemByPath[key], targetApp.path != key else { return false }
                createFolder(target: targetApp, dragged: app)
                return true
            }
        }
        // .before: sposta l'entry (app o cartella) prima del bersaglio.
        return moveEntry(key: key, to: target)
    }

    /// Sposta un'app o una cartella (per chiave) all'indice assoluto indicato,
    /// anche cambiando gruppo se il bersaglio è nell'altro.
    @discardableResult
    private func moveEntry(key: String, to target: (group: EntryGroup, index: Int)) -> Bool {
        guard let from = locationOfEntry(key: key) else { return false }
        var source = entries(in: from.group)
        let entry = source.remove(at: from.index)
        setEntries(source, in: from.group)
        var destination = entries(in: target.group)
        var at = target.index
        if from.group == target.group && from.index < at { at -= 1 }
        destination.insert(entry, at: min(max(at, 0), destination.count))
        setEntries(destination, in: target.group)
        commitModel()
        return true
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        isDragging = true
        if let cv = self.collectionView {
            for ip in cv.indexPathsForVisibleItems() {
                (cv.item(at: ip) as? AppCell)?.setPressed(false)
            }
        }
    }

    func collectionView(_ collectionView: NSCollectionView, draggingSession session: NSDraggingSession,
                        endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        setDropTarget(nil)
        // Il mouseUp del drag non deve mai diventare un click che lancia l'app.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.isDragging = false
        }
    }
}
