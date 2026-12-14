import Cocoa
import CoreImage
import QuartzCore

// ─────────────────────────────────────────────────────────────
//  Controller — pagine: nastro, icone in background, animazioni
// ─────────────────────────────────────────────────────────────
extension LaunchpadWindowController {

    // ─────────────────────────────────────────────────────────
    //  Nastro di pagine
    // ─────────────────────────────────────────────────────────

    var maxPageOffset: CGFloat { CGFloat(max(0, allPages.count - 1)) * pageWidth }

    func applyOffset(_ x: CGFloat) {
        pageOffset = x
        var f = stripView.frame
        f.origin.x = -x
        stripView.frame = f
    }

    /// Margini della griglia: compatti per lasciare spazio a icona e nome
    /// su due righe dentro ogni cella.
    private var gridInsets: NSEdgeInsets {
        let side = pageWidth * 0.08
        return NSEdgeInsets(top: 14, left: side, bottom: 14, right: side)
    }

    var gridItemSize: NSSize {
        let w = floor((pageWidth - gridInsets.left - gridInsets.right) / CGFloat(GridMetrics.columns)) - 1
        let h = floor((pageHeight - gridInsets.top - gridInsets.bottom) / CGFloat(GridMetrics.rows)) - 1
        return NSSize(width: max(70, w), height: max(60, h))
    }

    /// Crea la pagina `index` e la aggancia al nastro, senza caricare le celle.
    private func makePageHost(_ index: Int) -> PageHostView {
        let host = PageHostView(pageIndex: index,
                                frame: NSRect(x: CGFloat(index) * pageWidth, y: 0,
                                              width: pageWidth, height: pageHeight),
                                itemSize: gridItemSize, insets: gridInsets,
                                dataSource: self, delegate: self)
        stripView.addSubview(host)
        pagesByIndex[index] = host
        return host
    }

    /// Restituisce la pagina `index` (dalla cache quando possibile).
    @discardableResult
    func pageHost(for index: Int) -> PageHostView? {
        guard index >= 0, index < allPages.count else { return nil }
        let host = pagesByIndex[index] ?? makePageHost(index)
        if host.needsReload {
            host.needsReload = false
            host.collectionView.reloadData()
            requestIcons(forPage: index)
        }
        return host
    }

    /// Ricostruisce il nastro quando cambia il MODELLO (ricerca, cartelle,
    /// drag, cestino). Le view restano in cache finché `allPages` non cambia:
    /// jiggle e selezione non le distruggono più.
    func rebuildPagesUI() {
        stopKeyRepeat()
        if pageCacheDirty {
            for (_, host) in pagesByIndex { host.removeFromSuperview() }
            pagesByIndex.removeAll()
            pageCacheDirty = false
        }
        cancelPageAnimation()
        gestureActive = false
        gestureTimer?.invalidate()
        gestureTimer = nil

        pageWidth = window?.frame.width ?? pageWidth
        pageHeight = pageContainerView.bounds.height
        currentPage = min(max(currentPage, 0), max(0, allPages.count - 1))

        stripView.frame = NSRect(x: 0, y: 0,
                                 width: pageWidth * CGFloat(max(1, allPages.count)),
                                 height: pageHeight)
        applyOffset(CGFloat(currentPage) * pageWidth)

        pageHost(for: currentPage)
        updateDots()
        updateSectionLabel()
        emptyLabel.isHidden = !allPages[currentPage].isEmpty
        prepareNeighbors()
    }

    // Vecchio nome usato in molti punti (ricerca, jiggle, drag, rescan...).
    func reloadCurrentPage() { rebuildPagesUI() }

    /// Ridisegna le celle delle pagine già costruite (jiggle) senza buttare
    /// via né collection view né pagine in cache.
    func refreshBuiltPages() {
        for (_, host) in pagesByIndex where !host.needsReload {
            host.collectionView.reloadData()
        }
    }

    /// Precostruisce una pagina adiacente in idle: la view nasce subito, le
    /// celle si materializzano al giro successivo del runloop.
    private func warmPage(_ index: Int) {
        guard index >= 0, index < allPages.count,
              pagesByIndex[index] == nil else { return }
        let host = makePageHost(index)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.pagesByIndex[index] === host, host.needsReload else { return }
            host.needsReload = false
            host.collectionView.reloadData()
            self.requestIcons(forPage: index)
        }
    }

    /// Tiene calde le pagine adiacenti: vengono costruite appena dopo il
    /// cambio pagina, così il tasto successivo non deve costruire nulla.
    func prepareNeighbors() {
        guard !isOpening, !neighborWarmupScheduled else { return }
        neighborWarmupScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.neighborWarmupScheduled = false
            guard !self.isOpening else { return }
            self.warmPage(self.currentPage - 1)
            self.warmPage(self.currentPage + 1)
        }
    }

    private func requestIcons(forPage index: Int) {
        guard index >= 0, index < allPages.count else { return }
        var paths: [String] = []
        for cell in allPages[index] {
            switch cell {
            case .app(let app): paths.append(app.path)
            case .folder(let f): paths.append(contentsOf: f.apps.map { $0.path })
            }
        }
        IconStore.shared.request(paths)
    }

    func startIconPreload() {
        requestIcons(forPage: currentPage)
        IconStore.shared.request(Array(itemByPath.keys))
    }

    func iconsDidLoad() {
        // Se l'utente sta swipando, rimanda: niente lavoro extra sul main
        // durante un'animazione.
        if gestureActive || isAnimatingPage {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                self?.iconsDidLoad()
            }
            return
        }
        for (index, host) in pagesByIndex {
            if index == currentPage {
                let cv = host.collectionView
                for ip in cv.indexPathsForVisibleItems() {
                    (cv.item(at: ip) as? AppCell)?.refreshIcon()
                }
            } else {
                host.iconsStale = true
            }
        }
    }

    private func refreshIconsIfStale(_ index: Int) {
        guard let host = pagesByIndex[index], host.iconsStale else { return }
        host.iconsStale = false
        // Solo le immagini delle celle già visibili: niente reloadData.
        for ip in host.collectionView.indexPathsForVisibleItems() {
            (host.collectionView.item(at: ip) as? AppCell)?.refreshIcon()
        }
    }

    func rubberBand(_ x: CGFloat) -> CGFloat {
        let limit = pageWidth * 0.35
        if x < 0 {
            let d = -x
            return -(1 - 1 / (d * 0.55 / limit + 1)) * limit
        }
        if x > maxPageOffset {
            let d = x - maxPageOffset
            return maxPageOffset + (1 - 1 / (d * 0.55 / limit + 1)) * limit
        }
        return x
    }

    /// Invalida i completion handler delle animazioni superate e ferma il
    /// nastro dove sta il modello (usato dallo swipe e dai rebuild).
    func cancelPageAnimation() {
        pageAnimationToken += 1
        stripView.layer?.removeAnimation(forKey: "pageSlide")
        isAnimatingPage = false
    }

    /// Muove il nastro con Core Animation partendo da ciò che si vede ORA
    /// (presentation layer): interrompere un turno non produce salti.
    private func animateStrip(to targetOffset: CGFloat, duration: CFTimeInterval) {
        guard let layer = stripView.layer else {
            isAnimatingPage = false
            applyOffset(targetOffset)
            return
        }
        let fromX = (layer.presentation() ?? layer).position.x
        applyOffset(targetOffset)              // modello subito a destinazione
        let toX = -targetOffset + layer.bounds.width * layer.anchorPoint.x
        guard abs(toX - fromX) > 0.5 else {
            isAnimatingPage = false
            return
        }

        pageAnimationToken += 1
        let token = pageAnimationToken
        let slide = CABasicAnimation(keyPath: "position.x")
        slide.fromValue = fromX
        slide.toValue = toX
        slide.duration = duration
        slide.timingFunction = CAMediaTimingFunction(name: .easeOut)
        slide.isRemovedOnCompletion = true

        isAnimatingPage = true
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, self.pageAnimationToken == token else { return }
            self.isAnimatingPage = false
            self.applyOffset(targetOffset)
            self.refreshIconsIfStale(self.currentPage)
            self.prepareNeighbors()
        }
        layer.add(slide, forKey: "pageSlide")
        CATransaction.commit()
    }

    /// Scatta alla pagina `index`: il nastro è già disegnato, si muove solo
    /// la sua posizione. Un nuovo turno interrompe il precedente senza salti.
    func snapToPage(_ index: Int, animated: Bool, duration: CFTimeInterval = 0.356) {
        let oldPage = currentPage
        let target = min(max(index, 0), max(0, allPages.count - 1))
        gestureActive = false

        // Già in volo proprio verso questa pagina: lascia finire.
        if target == oldPage && isAnimatingPage { return }

        let targetOffset = CGFloat(target) * pageWidth
        pageHost(for: target)   // con la cache calda qui non costruisce nulla
        currentPage = target
        if target != oldPage { selectedPath = nil }
        updateDots()
        updateSectionLabel()
        emptyLabel.isHidden = !allPages[target].isEmpty
        updateArrowHover(x: window?.mouseLocationOutsideOfEventStream.x ?? -1)
        prepareNeighbors()

        // Un'animazione vera ha senso solo tra pagine adiacenti: per un salto
        // lungo si arriva subito (le pagine intermedie potrebbero non esserci).
        guard animated, abs(target - oldPage) <= 1, abs(targetOffset - pageOffset) > 0.5 else {
            cancelPageAnimation()
            applyOffset(targetOffset)
            refreshIconsIfStale(target)
            return
        }
        animateStrip(to: targetOffset, duration: duration)
    }

    /// Freccia/tasto: nessun turno scartato. Se il precedente è ancora in
    /// volo si riparte dalla posizione visibile, con durata più corta.
    func turnPage(direction: Int) {
        guard allPages.count > 1, folderPanel == nil else { return }
        // 90% della velocità di prima: durata divisa per 0,9.
        let now = ProcessInfo.processInfo.systemUptime
        let rapid = isAnimatingPage || now - lastPageNavTime < 0.4
        lastPageNavTime = now
        snapToPage(currentPage + direction, animated: true,
                   duration: rapid ? 0.2 : 0.311)
    }
}
