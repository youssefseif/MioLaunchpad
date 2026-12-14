import Cocoa
import CoreImage
import QuartzCore

// ─────────────────────────────────────────────────────────────
//  Controller — lancio app, menu contestuale, chiusura
// ─────────────────────────────────────────────────────────────
extension LaunchpadWindowController {

    // — Lancio app con animazione —
    func launch(app: AppItem, fromCell cell: AppCell?) {
        // Un click confermato (mouseUp entro 4 pt, senza drag): l'app parte e
        // il launchpad si chiude subito, senza aspettare che l'app finisca di
        // avviarsi. Premere e tenere premuto per spostare un'icona non arriva
        // qui (isDragging o distanza > 4 pt bloccano il click), quindi la
        // griglia resta aperta durante il trascinamento.
        let url = URL(fileURLWithPath: app.path).resolvingSymlinksInPath()
        NSWorkspace.shared.openApplication(at: url,
                                           configuration: NSWorkspace.OpenConfiguration(),
                                           completionHandler: nil)
        cell?.playLaunchAnimation(completion: {})
        closeLaunchpad()
    }

    // — Menu contestuale (click destro sullo sfondo) —
    @objc func showMenu(_ note: Notification) {
        guard let event = note.object as? NSEvent else { return }
        let menu = NSMenu()
        let edit = NSMenuItem(title: jiggling ? "Fine modifica layout" : "Modifica layout",
                              action: #selector(toggleJiggle), keyEquivalent: "")
        edit.target = self
        menu.addItem(edit)
        let rescan = NSMenuItem(title: "Riscansiona applicazioni", action: #selector(rescan), keyEquivalent: "")
        rescan.target = self
        menu.addItem(rescan)
        let reset = NSMenuItem(title: "Ripristina layout originale", action: #selector(resetLayout), keyEquivalent: "")
        reset.target = self
        menu.addItem(reset)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Esci da MioLaunchpad", action: #selector(closeLaunchpad), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        let point = backgroundView.convert(event.locationInWindow, from: nil)
        menu.popUp(positioning: nil, at: point, in: backgroundView)
    }

    @objc private func toggleJiggle() { setJiggle(!jiggling) }
    @objc func rescan() {
        rebuildModel()
        reloadCurrentPage()
    }
    @objc private func resetLayout() {
        LaunchpadStore.shared.reset()
        rebuildModel()
        reloadCurrentPage()
    }

    @objc func closeLaunchpad() {
        stopKeyRepeat()
        // Chiusura: stessa regola dell'apertura, si anima solo la griglia.
        if let layer = pageContainerView.layer, layer.animation(forKey: "launchpadClose") == nil {
            let scale = CABasicAnimation(keyPath: "transform.scale")
            scale.fromValue = 1.0
            scale.toValue = 1.02
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 1
            fade.toValue = 0
            let group = CAAnimationGroup()
            group.animations = [scale, fade]
            group.duration = 0.22
            group.timingFunction = CAMediaTimingFunction(name: .easeIn)
            layer.add(group, forKey: "launchpadClose")
            layer.transform = CATransform3DMakeScale(1.02, 1.02, 1)
            layer.opacity = 0
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22) { NSApp.terminate(nil) }
    }
}
