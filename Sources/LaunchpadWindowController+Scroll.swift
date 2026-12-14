import Cocoa
import CoreImage
import QuartzCore

// ─────────────────────────────────────────────────────────────
//  Controller — scroll e swipe, frecce, pallini, etichette
// ─────────────────────────────────────────────────────────────
extension LaunchpadWindowController {

    // ─────────────────────────────────────────────────────────
    //  Swipe del trackpad
    // ─────────────────────────────────────────────────────────

    func handleScroll(_ event: NSEvent) {
        // scrollingDeltaX/Y sono già invertiti da macOS secondo "Scorrimento
        // naturale": il flag dice se l'inversione c'è stata. Normalizziamo
        // sempre alla direzione delle dita, così la pagina le segue sia con
        // lo scrolling naturale attivo sia con quello classico.
        let dx = event.isDirectionInvertedFromDevice
            ? event.scrollingDeltaX : -event.scrollingDeltaX
        let dy = event.scrollingDeltaY

        guard !isSearching, allPages.count > 1, folderPanel == nil else { return }
        // L'inerzia dopo il gesto non deve mai cambiare pagina.
        guard event.momentumPhase == [] else { return }
        if event.phase.contains(.mayBegin) { return }

        // IMPORTANTE: l'evento .ended arriva con delta 0 (il dito è già
        // sollevato). Va gestito PRIMA del filtro sul delta, altrimenti il
        // gesto resta appeso e non scatta mai alla pagina.
        if event.phase == .ended || event.phase == .cancelled {
            if gestureActive { endGesture() }
            return
        }

        // Solo gesti chiaramente orizzontali.
        guard abs(dx) > 0, abs(dx) >= abs(dy) else { return }

        if event.phase == .began {
            beginGesture()
            gestureDx = dx
            gestureLastDx = dx
            trackDrag()
        } else if event.phase == .changed {
            if !gestureActive { beginGesture() }
            gestureDx += dx
            gestureLastDx = dx
            trackDrag()
        } else if event.phase == [] {
            // Topo con rotella orizzontale o driver che non manda le fasi:
            // passo discreto con cooldown.
            if gestureActive { endGesture() } else { discreteScroll(event, dx: dx) }
        }
        // Altre fasi (.stationary, .mayBegin...) si ignorano: NON devono
        // chiudere un gesto in corso.
    }

    private func beginGesture() {
        stopKeyRepeat()
        cancelPageAnimation()
        // Se un'animazione era in corso, riallineati alla pagina corrente.
        applyOffset(CGFloat(currentPage) * pageWidth)
        gestureActive = true
        gestureStartOffset = pageOffset
        gestureDx = 0
        gestureLastDx = 0
        restartGestureWatchdog()
    }

    /// Se il sistema smette di mandare eventi senza .ended, il gesto
    /// viene comunque chiuso (altrimenti resterebbe appeso a metà).
    private func restartGestureWatchdog() {
        gestureTimer?.invalidate()
        let t = Timer(timeInterval: 0.25, repeats: false) { [weak self] _ in
            guard let self, self.gestureActive else { return }
            self.endGesture()
        }
        RunLoop.main.add(t, forMode: .common)
        gestureTimer = t
    }

    /// La pagina segue le dita. Il trascinamento è limitato alla pagina
    /// adiacente (una sola pagina per gesto) con rimbalzo elastico ai bordi.
    private func trackDrag() {
        guard gestureActive else { return }
        restartGestureWatchdog()
        var raw = gestureStartOffset - gestureDx
        let lower = CGFloat(max(currentPage - 1, 0)) * pageWidth
        let upper = CGFloat(min(currentPage + 1, allPages.count - 1)) * pageWidth
        // In mezzo al nastro il gesto si ferma alla pagina adiacente; ai due
        // bordi assoluti passa oltre e lo gestisce il rimbalzo elastico.
        if raw < lower { raw = (lower <= 0) ? raw : lower }
        if raw > upper { raw = (upper >= maxPageOffset) ? raw : upper }
        applyOffset(rubberBand(raw))
    }

    private func endGesture() {
        guard gestureActive else { return }
        gestureActive = false
        gestureTimer?.invalidate()
        gestureTimer = nil
        let pull = pageOffset - gestureStartOffset
        let threshold = pageWidth * 0.16
        let flick = abs(gestureLastDx) > 24 && abs(pull) > 6
        var target = currentPage
        // offset che cresce = pagina successiva, offset che cala = precedente
        if pull > 0 && (pull >= threshold || flick) { target = currentPage + 1 }
        else if pull < 0 && (pull <= -threshold || flick) { target = currentPage - 1 }
        snapToPage(target, animated: true)
    }

    private func discreteScroll(_ event: NSEvent, dx: CGFloat) {
        let now = ProcessInfo.processInfo.systemUptime
        guard now - lastDiscreteScroll > 0.28, abs(dx) > 2.5 else { return }
        lastDiscreteScroll = now
        turnPage(direction: dx > 0 ? -1 : 1)
    }

    func updateArrowHover(x: CGFloat) {
        let w = window?.frame.width ?? pageWidth
        let showLeft = x <= 92 && currentPage > 0
        let showRight = x >= w - 92 && currentPage < allPages.count - 1
        fade(leftArrow, to: showLeft ? 1 : 0)
        fade(rightArrow, to: showRight ? 1 : 0)
    }

    func fade(_ v: NSView?, to alpha: CGFloat) {
        guard let v, abs(v.alphaValue - alpha) > 0.02 else { return }
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.16
            v.animator().alphaValue = alpha
        }
    }

    func updateDots() {
        dotsStackView.isHidden = isSearching || allPages.count <= 1
        let totalPages = allPages.count
        let dotWidth: CGFloat = 8
        let spacing: CGFloat = 14
        let totalWidth = CGFloat(totalPages) * dotWidth + CGFloat(totalPages - 1) * spacing
        dotsStackView.frame.origin.x = ((window?.frame.width ?? 1440) - totalWidth) / 2

        // I pallini si ricreano solo quando cambia il NUMERO di pagine: al
        // cambio pagina basta aggiornare lo stato (niente churn sul main).
        if dotsStackView.arrangedSubviews.count != totalPages {
            dotsStackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
            for i in 0..<totalPages {
                let dot = DotView(frame: NSRect(x: 0, y: 0, width: dotWidth, height: dotWidth))
                dot.onClick = { [weak self] in
                    guard let self, i != self.currentPage else { return }
                    self.snapToPage(i, animated: true)
                }
                dotsStackView.addArrangedSubview(dot)
                dot.translatesAutoresizingMaskIntoConstraints = false
                dot.widthAnchor.constraint(equalToConstant: dotWidth).isActive = true
                dot.heightAnchor.constraint(equalToConstant: dotWidth).isActive = true
            }
        }
        for (i, view) in dotsStackView.arrangedSubviews.enumerated() {
            (view as? DotView)?.isCurrent = (i == currentPage)
        }
    }

    func updateSectionLabel() {
        guard currentPage >= 0, currentPage < allPages.count else { return }
        if isSearching {
            let n = allPages.reduce(0) { $0 + $1.count }
            sectionLabel.stringValue = n == 0 ? "" : "\(n) risultati"
            return
        }
        if systemStartIndex == 0 {
            // Nessuna pagina utente: tutte le pagine sono di sistema.
            sectionLabel.stringValue = systemEntries.isEmpty ? "" : "App di sistema"
        } else if systemStartIndex < allPages.count {
            sectionLabel.stringValue = currentPage >= systemStartIndex ? "App di sistema" : "Le tue app"
        } else {
            sectionLabel.stringValue = ""
        }
        if allPages[currentPage].isEmpty {
            emptyLabel.stringValue = "Nessuna app in questa pagina"
        }
    }
}
