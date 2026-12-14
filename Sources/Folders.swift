import Cocoa
import CoreImage
import QuartzCore

// Icona di cartella: quadrato arrotondato traslucido + anteprima 3x3.
// Il raggio e la curva continua stanno sul layer, così il disegno resta
// identico alla forma delle icone delle app.
final class FolderIconView: NSView {
    var previewIcons: [NSImage] = [] { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.25).cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non usato") }

    override func layout() {
        super.layout()
        let side = min(bounds.width, bounds.height)
        layer?.cornerRadius = side * 0.22
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
    }

    override func draw(_ dirtyRect: NSRect) {
        let side = min(bounds.width, bounds.height)
        let box = NSRect(x: (bounds.width - side) / 2, y: (bounds.height - side) / 2,
                         width: side, height: side)
        let n = min(9, previewIcons.count)
        guard n > 0 else { return }

        // Padding ~10% e griglia 3x3: il blocco usato resta centrato.
        let inset = side * 0.10
        let area = side - inset * 2
        let cell = area / 3
        let columns = min(3, n)
        let rows = Int(ceil(Double(n) / 3.0))
        let blockW = CGFloat(columns) * cell
        let blockH = CGFloat(rows) * cell
        let originX = box.minX + inset + (area - blockW) / 2
        let originY = box.minY + inset + (area - blockH) / 2

        for i in 0..<n {
            let col = i % 3, row = i / 3
            let slot = NSRect(x: originX + CGFloat(col) * cell,
                              y: originY + blockH - CGFloat(row + 1) * cell,
                              width: cell, height: cell)
            drawAspectFit(previewIcons[i], in: slot.insetBy(dx: cell * 0.06, dy: cell * 0.06))
        }
    }

    private func drawAspectFit(_ image: NSImage, in rect: NSRect) {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        let scale = min(rect.width / size.width, rect.height / size.height)
        let w = size.width * scale, h = size.height * scale
        let r = NSRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h)
        image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1.0)
    }
}

final class FolderOverlayView: NSView {
    var onClickOutside: (() -> Void)?
    override func mouseDown(with event: NSEvent) { onClickOutside?() }
}

final class FolderPanelView: NSVisualEffectView {
    // I click sul pannello non devono chiuderlo.
    override func mouseDown(with event: NSEvent) {}
}

/// Contenitore di titolo, icone e pallini: la sua opacità si anima senza
/// toccare il material né rifare layout.
final class FolderContentView: NSView {
    // I click sul contenuto non devono chiudere il pannello.
    override func mouseDown(with event: NSEvent) {}
}

/// Velo scuro dietro al pannello: non intercetta i click (li vede l'overlay,
/// che chiude), così il click fuori funziona come prima.
final class FolderDimView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

final class FolderPanelController: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate,
                                   AppCellDelegate, NSTextFieldDelegate {
    private let overlay = FolderOverlayView()
    private let dim = FolderDimView()     // attenua la griglia dietro
    private let host = NSView()           // porta ombra e trasformazione
    private let plainBackdrop = NSView()  // sfondo semplice durante la morph
    private let panel = FolderPanelView()
    private let contentHost = FolderContentView()
    private let titleField = NSTextField()
    private let grid = NSCollectionView()
    private let dotsStack = NSStackView()

    private var apps: [AppItem]
    private var name: String
    private var draggingApp: AppItem?
    private(set) var folderID: UUID
    private(set) var isVisible = false
    private(set) var isDragging = false

    /// Rettangolo dell'icona da cui nasce il pannello; alla chiusura il
    /// controller lo ricalcola (la griglia può essere cambiata nel frattempo).
    private let iconRectAtOpen: NSRect
    var sourceRectProvider: (() -> NSRect?)?
    var onRestoreGridIcon: (() -> Void)?
    private let panelRadius: CGFloat = 38
    private let openDuration: CFTimeInterval = 0.35
    private let closeDuration: CFTimeInterval = 0.28
    private var isClosing = false
    private var morphToken = 0

    private var page = 0
    private var pageApps: [AppItem] = []
    private var pageCount = 1
    /// Larghezza del titolo più lungo della cartella (riquadro hover).
    private var hoverTitleWidth: CGFloat = 0

    var onClose: (() -> Void)?
    var onOpenApp: ((AppItem, AppCell?) -> Void)?
    var onDragOut: ((AppItem) -> Void)?
    var onRename: ((String) -> Void)?
    var onDragState: ((Bool) -> Void)?

    // Stesse proporzioni della griglia principale: icona 96, etichetta sotto.
    private let iconSize: CGFloat
    private let cellWidth: CGFloat
    private let cellHeight: CGFloat
    private let spacing: CGFloat = 0
    private let sidePadding: CGFloat = 42
    private let titleArea: CGFloat = 78
    private let bottomPadding: CGFloat = 22
    private let dotsArea: CGFloat = 26
    private let perPage = 21

    init(folder: FolderItem, iconSize: CGFloat, itemSize: NSSize, iconRect: NSRect) {
        self.folderID = folder.id
        self.name = folder.name
        self.apps = folder.apps
        self.iconSize = iconSize
        self.cellWidth = itemSize.width
        self.cellHeight = itemSize.height
        self.iconRectAtOpen = iconRect
        super.init()
        build()
    }

    // — Dimensioni sul contenuto —
    private var maxColumns: Int { min(max(apps.count, 1), 7) }
    private var maxRows: Int {
        min(3, max(1, Int(ceil(Double(max(apps.count, 1)) / Double(maxColumns)))))
    }
    private var panelWidth: CGFloat {
        sidePadding * 2 + CGFloat(maxColumns) * cellWidth + CGFloat(maxColumns - 1) * spacing
    }
    private var panelHeight: CGFloat {
        titleArea + CGFloat(maxRows) * cellHeight + CGFloat(maxRows - 1) * spacing
            + bottomPadding + (pageCount > 1 ? dotsArea : 0)
    }

    private func build() {
        overlay.wantsLayer = true
        overlay.onClickOutside = { [weak self] in self?.close() }

        dim.wantsLayer = true
        dim.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.28).cgColor
        overlay.addSubview(dim)

        host.wantsLayer = true
        host.layer?.shadowColor = NSColor.black.cgColor
        host.layer?.shadowOpacity = 0.5
        host.layer?.shadowRadius = 30
        host.layer?.shadowOffset = CGSize(width: 0, height: -12)

        // Sfondo semplice usato mentre la forma cresce o rientra: il blur
        // vero si accende in dissolvenza solo a fine apertura.
        plainBackdrop.wantsLayer = true
        plainBackdrop.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
        plainBackdrop.layer?.cornerCurve = .continuous
        plainBackdrop.layer?.masksToBounds = true
        plainBackdrop.layer?.borderWidth = 0.5
        plainBackdrop.layer?.borderColor = NSColor.white.withAlphaComponent(0.15).cgColor
        host.addSubview(plainBackdrop)

        panel.material = .hudWindow
        panel.blendingMode = .withinWindow
        panel.state = .active
        panel.wantsLayer = true
        panel.layer?.cornerRadius = panelRadius
        panel.layer?.cornerCurve = .continuous
        panel.layer?.masksToBounds = true
        panel.layer?.borderWidth = 0.5
        panel.layer?.borderColor = NSColor.white.withAlphaComponent(0.15).cgColor
        panel.autoresizingMask = [.width, .height]
        host.addSubview(panel)

        // Il contenuto non è figlio del material: la sua opacità si anima
        // senza toccare il blur.
        contentHost.wantsLayer = true
        host.addSubview(contentHost)

        // Tinta chiara appena percettibile: il material hudWindow resta
        // traslucido ma non diventa un blocco scuro.
        let tint = NSView(frame: panel.bounds)
        tint.autoresizingMask = [.width, .height]
        tint.wantsLayer = true
        tint.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.06).cgColor
        panel.addSubview(tint)

        titleField.stringValue = name
        titleField.font = NSFont.systemFont(ofSize: 25, weight: .medium)
        titleField.alignment = .center
        titleField.textColor = .white
        titleField.isBordered = false
        titleField.isEditable = false
        titleField.isSelectable = false
        titleField.drawsBackground = false
        titleField.focusRingType = .none
        titleField.delegate = self
        let rename = NSClickGestureRecognizer(target: self, action: #selector(beginRename))
        rename.numberOfClicksRequired = 1
        titleField.addGestureRecognizer(rename)
        contentHost.addSubview(titleField)

        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = NSSize(width: cellWidth, height: cellHeight)
        layout.minimumInteritemSpacing = spacing
        layout.minimumLineSpacing = spacing
        layout.sectionInset = NSEdgeInsetsZero
        grid.collectionViewLayout = layout
        grid.dataSource = self
        grid.delegate = self
        grid.backgroundColors = [.clear]
        grid.isSelectable = true
        grid.focusRingType = .none
        grid.register(AppCell.self, forItemWithIdentifier: NSUserInterfaceItemIdentifier("AppCell"))
        grid.setDraggingSourceOperationMask(.move, forLocal: false)
        grid.registerForDraggedTypes([.string])
        contentHost.addSubview(grid)

        dotsStack.orientation = .horizontal
        dotsStack.alignment = .centerY
        dotsStack.spacing = 14
        contentHost.addSubview(dotsStack)

        reloadPage()
    }

    /// Il pannello misura i suoi nomi: la larghezza della griglia principale
    /// non vale qui.
    private func updateHoverTitleWidth() {
        let font = NSFont.systemFont(ofSize: 13, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        var widest: CGFloat = 0
        for app in apps {
            widest = max(widest, (app.name as NSString).size(withAttributes: attrs).width)
        }
        hoverTitleWidth = ceil(widest)
    }

    private func reloadPage() {
        updateHoverTitleWidth()
        pageCount = max(1, Int(ceil(Double(apps.count) / Double(perPage))))
        page = min(max(page, 0), pageCount - 1)
        let start = page * perPage
        let end = min(start + perPage, apps.count)
        pageApps = start < end ? Array(apps[start..<end]) : []
        layoutPanel()
        grid.reloadData()
        updateDots()
    }

    private func layoutPanel() {
        let size = NSSize(width: panelWidth, height: panelHeight)
        panel.frame = NSRect(origin: .zero, size: size)
        plainBackdrop.frame = panel.frame
        contentHost.frame = panel.frame

        let cols = max(1, min(pageApps.count, 7))
        let rows = max(1, min(3, Int(ceil(Double(max(pageApps.count, 1)) / Double(cols)))))
        let gridW = CGFloat(cols) * cellWidth + CGFloat(cols - 1) * spacing
        let gridH = CGFloat(rows) * cellHeight + CGFloat(rows - 1) * spacing
        grid.frame = NSRect(x: (panelWidth - gridW) / 2,
                            y: bottomPadding + (pageCount > 1 ? dotsArea : 0),
                            width: gridW, height: gridH)

        titleField.frame = NSRect(x: 24, y: panelHeight - 54,
                                  width: panelWidth - 48, height: 32)

        dotsStack.isHidden = pageCount <= 1
        if !dotsStack.isHidden {
            let total = CGFloat(pageCount) * 7 + CGFloat(pageCount - 1) * 14
            dotsStack.frame = NSRect(x: (panelWidth - total) / 2, y: 12, width: total, height: 8)
        }
    }

    private func updateDots() {
        guard dotsStack.arrangedSubviews.count != pageCount else {
            for (i, v) in dotsStack.arrangedSubviews.enumerated() {
                (v as? DotView)?.isCurrent = (i == page)
            }
            return
        }
        dotsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for i in 0..<pageCount {
            let dot = DotView(frame: NSRect(x: 0, y: 0, width: 7, height: 7))
            dot.isCurrent = (i == page)
            dot.onClick = { [weak self] in
                guard let self, i != self.page else { return }
                self.page = i
                self.reloadPage()
            }
            dotsStack.addArrangedSubview(dot)
            dot.translatesAutoresizingMaskIntoConstraints = false
            dot.widthAnchor.constraint(equalToConstant: 7).isActive = true
            dot.heightAnchor.constraint(equalToConstant: 7).isActive = true
        }
    }

    func focusContents() {
        overlay.window?.makeFirstResponder(grid)
    }

    func contains(_ windowPoint: NSPoint) -> Bool {
        guard isVisible, host.window != nil else { return false }
        return host.bounds.contains(host.convert(windowPoint, from: nil))
    }

    func handleClick(atWindowPoint windowPoint: NSPoint) {
        guard isVisible, !isDragging else { return }
        let local = grid.convert(windowPoint, from: nil)
        guard let ip = grid.indexPathForItem(at: local), ip.item < pageApps.count else { return }
        onOpenApp?(pageApps[ip.item], grid.item(at: ip) as? AppCell)
    }

    func present(in parent: NSView) {
        guard !isVisible, !isClosing, let hostLayer = host.layer else { return }
        isVisible = true
        morphToken += 1
        let token = morphToken

        overlay.frame = parent.bounds
        overlay.autoresizingMask = [.width, .height]
        dim.frame = overlay.bounds
        dim.autoresizingMask = [.width, .height]

        let size = NSSize(width: panelWidth, height: panelHeight)
        let frame = NSRect(x: (parent.bounds.width - size.width) / 2,
                           y: (parent.bounds.height - size.height) / 2 + 10,
                           width: size.width, height: size.height)
        host.frame = frame
        layoutPanel()        // pannello, sfondo e contenuto alla stessa misura
        // Ombra con path esplicito: la forma non viene dedotta dal contenuto.
        hostLayer.shadowPath = CGPath(roundedRect: host.bounds,
                                      cornerWidth: panelRadius, cornerHeight: panelRadius,
                                      transform: nil)
        grid.reloadData()    // prima dell'animazione: dopo, niente lavoro sul main

        overlay.removeFromSuperview()
        parent.addSubview(overlay)
        overlay.addSubview(host)
        overlay.layoutSubtreeIfNeeded()
        grid.layoutSubtreeIfNeeded()

        // AppKit ancora i layer delle view in basso a sinistra: l'ancora si
        // fissa qui e la trasformazione si calcola su questa geometria reale.
        hostLayer.anchorPoint = CGPoint(x: 0, y: 0)
        hostLayer.position = CGPoint(x: frame.minX, y: frame.minY)

        // Stato iniziale: la forma del pannello coincide con l'icona della
        // cartella. Solo transform: frame e layout restano quelli finali.
        let icon = iconRectAtOpen
        let width = size.width
        let hasIcon = icon.width > 1
        let startRect = hasIcon
            ? icon
            : NSRect(x: frame.midX - frame.width * 0.45,
                     y: frame.midY - frame.height * 0.45,
                     width: frame.width * 0.9, height: frame.height * 0.9)
        let startTransform = morphTransform(to: startRect, of: hostLayer)
        // Raggio apparente iniziale = raggio dell'icona (22% del suo lato).
        let startRadius = hasIcon ? 0.22 * width : panelRadius

        let timing = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1.0)
        let now = hostLayer.convertTime(CACurrentMediaTime(), from: nil)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        hostLayer.opacity = 1
        hostLayer.transform = CATransform3DIdentity
        let morph = CABasicAnimation(keyPath: "transform")
        morph.fromValue = NSValue(caTransform3D: startTransform)
        morph.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        morph.duration = openDuration
        morph.timingFunction = timing
        morph.fillMode = .backwards
        hostLayer.add(morph, forKey: "folderMorph")

        for surface in [panel.layer, plainBackdrop.layer] {
            guard let surface else { continue }
            surface.shouldRasterize = true
            surface.rasterizationScale = parent.window?.backingScaleFactor ?? 2
            surface.cornerRadius = panelRadius
            let radius = CABasicAnimation(keyPath: "cornerRadius")
            radius.fromValue = startRadius
            radius.toValue = panelRadius
            radius.duration = openDuration
            radius.timingFunction = timing
            radius.fillMode = .backwards
            surface.add(radius, forKey: "folderRadius")
        }

        // Contenuto: nei primi 30% si vede solo lo sfondo, poi dissolvenza.
        if let layer = contentHost.layer {
            layer.opacity = 1
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = Float(0)
            fade.toValue = Float(1)
            fade.beginTime = now + openDuration * 0.3
            fade.duration = openDuration * 0.7
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fade.fillMode = .backwards
            layer.add(fade, forKey: "folderContent")
        }

        // Blur vero solo a fine crescita: crossfade con lo sfondo semplice.
        if let layer = panel.layer {
            layer.opacity = 1
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = Float(0)
            fade.toValue = Float(1)
            fade.beginTime = now + openDuration * 0.55
            fade.duration = openDuration * 0.45
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fade.fillMode = .backwards
            layer.add(fade, forKey: "folderBlur")
        }
        if let layer = plainBackdrop.layer {
            layer.opacity = 0
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = Float(1)
            fade.toValue = Float(0)
            fade.beginTime = now + openDuration * 0.55
            fade.duration = openDuration * 0.45
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fade.fillMode = .backwards
            layer.add(fade, forKey: "folderBackdrop")
        }

        // Griglia dietro: si attenua in parallelo, stessa durata.
        if let layer = dim.layer {
            layer.opacity = 1
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = Float(0)
            fade.toValue = Float(1)
            fade.duration = openDuration
            fade.fillMode = .backwards
            layer.add(fade, forKey: "folderDim")
        }

        CATransaction.commit()

        DispatchQueue.main.asyncAfter(deadline: .now() + openDuration) { [weak self] in
            guard let self, self.morphToken == token, self.isVisible, !self.isClosing else { return }
            self.endMorphRasterization()
        }
    }

    func close() {
        guard isVisible, !isClosing else { return }
        isClosing = true
        isVisible = false
        finishRenameIfNeeded()
        morphToken += 1
        let token = morphToken

        guard let hostLayer = host.layer else {
            completeClose(token: token)
            return
        }

        // Se l'apertura è ancora in volo si riparte da ciò che si vede ora.
        let animated = hostLayer.presentation() ?? hostLayer
        let fromTransform = animated.transform
        let fromContent = contentHost.layer?.presentation()?.opacity
            ?? contentHost.layer?.opacity ?? 1

        // L'icona può essersi spostata o la cartella può essersi sciolta:
        // il rettangolo di arrivo si ricalcola adesso.
        let icon = sourceRectProvider?()
        let width = hostLayer.bounds.width
        let hasIcon = (icon?.width ?? 0) > 1
        let box = hostLayer.frame
        let endRect = hasIcon
            ? icon!
            : NSRect(x: box.midX - box.width * 0.45,
                     y: box.midY - box.height * 0.45,
                     width: box.width * 0.9, height: box.height * 0.9)
        let target = morphTransform(to: endRect, of: hostLayer)
        let targetRadius = hasIcon ? 0.22 * width : panelRadius

        let timing = CAMediaTimingFunction(controlPoints: 0.4, 0.0, 0.6, 1.0)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        hostLayer.transform = target
        let morph = CABasicAnimation(keyPath: "transform")
        morph.fromValue = NSValue(caTransform3D: fromTransform)
        morph.toValue = NSValue(caTransform3D: target)
        morph.duration = closeDuration
        morph.timingFunction = timing
        morph.fillMode = .backwards
        hostLayer.add(morph, forKey: "folderMorph")

        for surface in [panel.layer, plainBackdrop.layer] {
            guard let surface else { continue }
            surface.shouldRasterize = true
            surface.rasterizationScale = overlay.window?.backingScaleFactor ?? 2
            let from = (surface.presentation() ?? surface).cornerRadius
            surface.cornerRadius = targetRadius
            let radius = CABasicAnimation(keyPath: "cornerRadius")
            radius.fromValue = from
            radius.toValue = targetRadius
            radius.duration = closeDuration
            radius.timingFunction = timing
            radius.fillMode = .backwards
            surface.add(radius, forKey: "folderRadius")
        }

        // Il contenuto sparisce per primo (primi ~30%).
        if let layer = contentHost.layer {
            layer.opacity = 0
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = fromContent
            fade.toValue = Float(0)
            fade.duration = closeDuration * 0.3
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fade.fillMode = .backwards
            layer.add(fade, forKey: "folderContent")
        }

        // Il blur torna allo sfondo semplice mentre la forma si restringe.
        if let layer = panel.layer {
            let from = (layer.presentation() ?? layer).opacity
            layer.opacity = 0
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = from
            fade.toValue = Float(0)
            fade.duration = closeDuration * 0.35
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fade.fillMode = .backwards
            layer.add(fade, forKey: "folderBlur")
        }
        if let layer = plainBackdrop.layer {
            let from = (layer.presentation() ?? layer).opacity
            layer.opacity = 1
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = from
            fade.toValue = Float(1)
            fade.duration = closeDuration * 0.35
            fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
            fade.fillMode = .backwards
            layer.add(fade, forKey: "folderBackdrop")
        }

        // Velo dietro: dissolvenza inversa, stessa durata della chiusura.
        if let layer = dim.layer {
            let from = (layer.presentation() ?? layer).opacity
            layer.opacity = 0
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = from
            fade.toValue = Float(0)
            fade.duration = closeDuration
            fade.timingFunction = timing
            fade.fillMode = .backwards
            layer.add(fade, forKey: "folderDim")
        }

        // Cartella sciolta o pagina ricostruita: niente icona, chiudi al centro.
        if !hasIcon {
            let from = (hostLayer.presentation() ?? hostLayer).opacity
            hostLayer.opacity = 0
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = from
            fade.toValue = Float(0)
            fade.duration = closeDuration
            fade.timingFunction = timing
            fade.fillMode = .backwards
            hostLayer.add(fade, forKey: "folderFadeOut")
        }

        CATransaction.commit()

        DispatchQueue.main.asyncAfter(deadline: .now() + closeDuration) { [weak self] in
            self?.completeClose(token: token)
        }
    }

    private func endMorphRasterization() {
        panel.layer?.shouldRasterize = false
        plainBackdrop.layer?.shouldRasterize = false
    }

    private func completeClose(token: Int) {
        guard morphToken == token, isClosing else { return }
        isClosing = false
        endMorphRasterization()
        overlay.removeFromSuperview()
        // Stato pronto per la prossima apertura.
        host.layer?.opacity = 1
        host.layer?.transform = CATransform3DIdentity
        panel.layer?.opacity = 1
        plainBackdrop.layer?.opacity = 1
        contentHost.layer?.opacity = 1
        dim.layer?.opacity = 1
        onRestoreGridIcon?()
        onClose?()
    }

    /// Transform che porta la forma del pannello (già alla posizione finale)
    /// a coincidere con `rect`: scala sul lato e traslazione calcolate sulla
    /// geometria reale del layer, quindi giuste con qualunque ancora.
    private func morphTransform(to rect: NSRect, of layer: CALayer) -> CATransform3D {
        let size = layer.bounds.size
        let scale = rect.width / max(size.width, 1)
        let a = layer.anchorPoint
        // Il centro del pannello deve cadere nel centro del rettangolo: la
        // scala è uniforme sul lato, quindi l'altezza non coincide con quella
        // dell'icona e va allineato il centro, non l'origine.
        let tx = rect.midX - layer.position.x - (0.5 - a.x) * size.width * scale
        let ty = rect.midY - layer.position.y - (0.5 - a.y) * size.height * scale
        // Prima la scala (attorno all'ancora), poi la traslazione in punti:
        // CATransform3DConcat applica gli argomenti in quest'ordine.
        return CATransform3DConcat(CATransform3DMakeScale(scale, scale, 1),
                                   CATransform3DMakeTranslation(tx, ty, 0))
    }

    func update(folder: FolderItem) {
        apps = folder.apps
        name = folder.name
        if !titleField.isEditable { titleField.stringValue = folder.name }
        if isVisible { reloadPage() }
    }

    @objc func beginRename() {
        guard isVisible else { return }
        titleField.isEditable = true
        titleField.isSelectable = true
        titleField.isBordered = false
        titleField.drawsBackground = false
        titleField.focusRingType = .none
        overlay.window?.makeFirstResponder(titleField)
        if let editor = titleField.currentEditor() as? NSTextView {
            editor.textColor = .white
            editor.insertionPointColor = .white
        }
        titleField.currentEditor()?.selectAll(nil)
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard obj.object as? NSTextField === titleField else { return }
        finishRenameIfNeeded()
    }

    private func finishRenameIfNeeded() {
        guard titleField.isEditable else { return }
        let clean = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        let newName = clean.isEmpty ? "Cartella" : clean
        titleField.isEditable = false
        titleField.isSelectable = false
        titleField.isBordered = false
        titleField.drawsBackground = false
        titleField.stringValue = newName
        if newName != name {
            name = newName
            onRename?(newName)
        }
    }

    // — Griglia interna —
    func collectionView(_ cv: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        pageApps.count
    }

    func collectionView(_ cv: NSCollectionView,
                        itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = cv.makeItem(withIdentifier: NSUserInterfaceItemIdentifier("AppCell"), for: indexPath)
        if let cell = item as? AppCell, indexPath.item < pageApps.count {
            cell.iconSizeOverride = iconSize
            cell.hoverTitleWidth = hoverTitleWidth
            cell.configure(with: .app(pageApps[indexPath.item]), delegate: self, selected: false)
        }
        return item
    }

    func collectionView(_ cv: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        // Il click viene confermato al mouseUp dal controller.
    }

    func collectionView(_ cv: NSCollectionView,
                        pasteboardWriterForItemAt indexPath: IndexPath) -> NSPasteboardWriting? {
        guard indexPath.item < pageApps.count else { return nil }
        let app = pageApps[indexPath.item]
        draggingApp = app
        let pb = NSPasteboardItem()
        pb.setString(app.path, forType: .string)
        return pb
    }

    func collectionView(_ cv: NSCollectionView, draggingSession session: NSDraggingSession,
                        willBeginAt screenPoint: NSPoint, forItemsAt indexPaths: Set<IndexPath>) {
        isDragging = true
        onDragState?(true)
    }

    func collectionView(_ cv: NSCollectionView, draggingSession session: NSDraggingSession,
                        endedAt screenPoint: NSPoint, dragOperation operation: NSDragOperation) {
        if let app = draggingApp {
            draggingApp = nil
            if let window = panel.window {
                let panelOnScreen = window.convertToScreen(host.frame)
                if !panelOnScreen.contains(screenPoint) {
                    onDragOut?(app)   // rilasciata fuori dal pannello: torna nella griglia
                }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { [weak self] in
            self?.isDragging = false
            self?.onDragState?(false)
        }
    }

    // — AppCellDelegate (la cartella non ha jiggle né sottocartelle) —
    func cellDidRequestDelete(app: AppItem) {}
    func cellDidRequestOpenFolder(folder: FolderItem) {}
    func cellDidRequestFolderMenu(folder: FolderItem, event: NSEvent) {}
    var isJiggling: Bool { false }
}

// ─────────────────────────────────────────────────────────────
//  Barra di ricerca: capsula disegnata + campo senza bordo
//
//  Lo sfondo e il bordo stanno sulla capsula (non sul campo): così il
//  testo non può “uscire” dalla forma. La cella centra verticalmente lo
//  stesso rect per placeholder, testo digitato e field editor.
// ─────────────────────────────────────────────────────────────
