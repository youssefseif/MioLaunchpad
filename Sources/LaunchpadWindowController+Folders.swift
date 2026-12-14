import Cocoa
import CoreImage
import QuartzCore

// ─────────────────────────────────────────────────────────────
//  Controller — cestino, pannello cartella, menu cartella
// ─────────────────────────────────────────────────────────────
extension LaunchpadWindowController {

    func cellDidRequestDelete(app: AppItem) {
        let alert = NSAlert()
        alert.messageText = "Cestinare “\(app.name)”?"
        alert.informativeText = "L'applicazione verrà spostata nel Cestino."
        alert.addButton(withTitle: "Sposta nel Cestino")
        alert.addButton(withTitle: "Annulla")
        alert.alertStyle = .warning
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try FileManager.default.trashItem(at: URL(fileURLWithPath: app.path), resultingItemURL: nil)
        } catch {
            let err = NSAlert(error: error)
            err.runModal()
            return
        }
        setJiggle(false)
        removeAppEverywhere(app.path)
    }

    func openFolderPanel(_ folder: FolderItem) {
        guard folderPanel == nil, backgroundView != nil else { return }
        stopKeyRepeat()
        cancelPageAnimation()
        // Solo l'icona (quadrato arrotondato), non la cella col nome.
        let hit = folderIconLocation(folder.id)
        let panel = FolderPanelController(folder: folder, iconSize: 96,
                                          itemSize: gridItemSize,
                                          iconRect: hit?.rect ?? .zero)
        panel.sourceRectProvider = { [weak self] in self?.folderIconLocation(folder.id)?.rect }
        panel.onRestoreGridIcon = { [weak self] in
            self?.folderIconLocation(folder.id)?.cell.setIconMorphHidden(false, duration: 0.16)
        }
        panel.onClose = { [weak self] in
            self?.folderPanel = nil
            self?.window?.makeFirstResponder(self?.searchField)
        }
        panel.onOpenApp = { [weak self] app, cell in self?.launch(app: app, fromCell: cell) }
        panel.onDragOut = { [weak self] app in self?.removeAppFromFolder(folder.id, app: app) }
        panel.onRename = { [weak self] newName in self?.renameFolder(folder.id, to: newName) }
        panel.onDragState = { [weak self] dragging in self?.isDragging = dragging }
        folderPanel = panel
        panel.present(in: backgroundView)
        panel.focusContents()
        // L'icona in griglia sparisce mentre la sua forma diventa il pannello.
        hit?.cell.setIconMorphHidden(true, duration: 0.22)
    }

    /// Icona di una cartella nella griglia corrente, in coordinate di
    /// `backgroundView`, insieme alla cella che la disegna.
    private func folderIconLocation(_ id: UUID) -> (rect: NSRect, cell: AppCell)? {
        guard let cv = collectionView, currentPage >= 0, currentPage < allPages.count else { return nil }
        let key = "folder:" + id.uuidString
        guard let idx = allPages[currentPage].firstIndex(where: { entryKey($0) == key }),
              let cell = cv.item(at: IndexPath(item: idx, section: 0)) as? AppCell,
              cell.iconRectInCell.width > 1 else { return nil }
        return (backgroundView.convert(cell.iconRectInCell, from: cell.view), cell)
    }

    func refreshFolderPanel() {
        guard let panel = folderPanel else { return }
        guard let folder = folder(withID: panel.folderID) else {
            folderPanel = nil
            panel.close()
            return
        }
        panel.update(folder: folder)
    }

    func cellDidRequestFolderMenu(folder: FolderItem, event: NSEvent) {
        let menu = NSMenu()
        let rename = NSMenuItem(title: "Rinomina", action: #selector(renameFolderFromMenu(_:)), keyEquivalent: "")
        rename.target = self
        rename.representedObject = folder.id.uuidString
        menu.addItem(rename)
        let dissolve = NSMenuItem(title: "Sciogli cartella", action: #selector(dissolveFolderFromMenu(_:)), keyEquivalent: "")
        dissolve.target = self
        dissolve.representedObject = folder.id.uuidString
        menu.addItem(dissolve)
        let point = backgroundView.convert(event.locationInWindow, from: nil)
        menu.popUp(positioning: nil, at: point, in: backgroundView)
    }

    @objc private func renameFolderFromMenu(_ sender: NSMenuItem) {
        guard let id = UUID(uuidString: sender.representedObject as? String ?? ""),
              let folder = folder(withID: id) else { return }
        if folderPanel == nil { openFolderPanel(folder) }
        DispatchQueue.main.async { self.folderPanel?.beginRename() }
    }

    @objc private func dissolveFolderFromMenu(_ sender: NSMenuItem) {
        guard let id = UUID(uuidString: sender.representedObject as? String ?? "") else { return }
        dissolveFolder(id)
    }
}
