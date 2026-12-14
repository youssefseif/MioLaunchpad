import Cocoa
import CoreImage
import QuartzCore

final class PageCollectionView: NSCollectionView {
    var pageIndex: Int = 0
    override func mouseDown(with event: NSEvent) {
        let point = self.convert(event.locationInWindow, from: nil)
        if self.indexPathForItem(at: point) == nil {
            NotificationCenter.default.post(name: .closeLaunchpad, object: nil)
        } else {
            super.mouseDown(with: event)
        }
    }
}

final class PageScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        // Nessuno scorrimento interno: il nastro lo muove il controller.
    }
}

/// Supplementary view completamente trasparente: sostituisce l'indicatore di
/// inserimento predefinito di NSCollectionView (la linea verticale blu che
/// compare fra le celle durante un drag).
final class InvisibleGapView: NSView, NSCollectionViewElement {
    static let identifier = NSUserInterfaceItemIdentifier("InvisibleGap")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non usato") }

    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) {}
}

// Una pagina = una collection view già pronta. Viene costruita una volta e
// poi solo spostata: durante lo swipe non si ricrea NIENTE (60 fps).
final class PageHostView: NSView {
    let pageIndex: Int
    let collectionView: PageCollectionView
    var iconsStale = false
    var needsReload = true

    init(pageIndex: Int, frame: NSRect, itemSize: NSSize, insets: NSEdgeInsets,
         dataSource: NSCollectionViewDataSource, delegate: NSCollectionViewDelegate) {
        self.pageIndex = pageIndex
        let scroll = PageScrollView(frame: NSRect(origin: .zero, size: frame.size))
        scroll.autoresizingMask = [.width, .height]
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        scroll.drawsBackground = false
        scroll.horizontalScrollElasticity = .none
        scroll.verticalScrollElasticity = .none

        let layout = NSCollectionViewFlowLayout()
        layout.itemSize = itemSize
        layout.minimumInteritemSpacing = 0
        layout.minimumLineSpacing = 0
        layout.sectionInset = insets

        let cv = PageCollectionView(frame: NSRect(origin: .zero, size: frame.size))
        cv.pageIndex = pageIndex
        cv.collectionViewLayout = layout
        cv.dataSource = dataSource
        cv.delegate = delegate
        cv.backgroundColors = [.clear]
        cv.isSelectable = true
        cv.focusRingType = .none
        cv.setDraggingSourceOperationMask(.move, forLocal: true)
        cv.registerForDraggedTypes([.string])
        cv.register(AppCell.self, forItemWithIdentifier: NSUserInterfaceItemIdentifier("AppCell"))
        // Linea blu fra le celle durante il drag: view trasparente al suo posto.
        cv.register(InvisibleGapView.self,
                    forSupplementaryViewOfKind: NSCollectionView.elementKindInterItemGapIndicator,
                    withIdentifier: InvisibleGapView.identifier)
        self.collectionView = cv

        super.init(frame: frame)

        scroll.documentView = cv
        addSubview(scroll)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non usato") }
}

// Freccia ‹ › che compare solo col mouse sui bordi, come nell'originale
final class ArrowView: NSView {
    var onTap: (() -> Void)?
    private let pointsLeft: Bool

    init(pointsLeft: Bool) {
        self.pointsLeft = pointsLeft
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non usato") }

    override func draw(_ dirtyRect: NSRect) {
        let bg = NSBezierPath(ovalIn: bounds.insetBy(dx: 2, dy: 2))
        NSColor.black.withAlphaComponent(0.22).setFill()
        bg.fill()

        let cx = bounds.midX, cy = bounds.midY, s: CGFloat = 9
        let p = NSBezierPath()
        let tip = pointsLeft ? cx - s * 0.6 : cx + s * 0.6
        let back = pointsLeft ? cx + s * 0.6 : cx - s * 0.6
        p.move(to: NSPoint(x: back, y: cy + s))
        p.line(to: NSPoint(x: tip, y: cy))
        p.line(to: NSPoint(x: back, y: cy - s))
        p.lineWidth = 2.6
        p.lineCapStyle = .round
        p.lineJoinStyle = .round
        NSColor.white.withAlphaComponent(0.9).setStroke()
        p.stroke()
    }

    override func mouseDown(with event: NSEvent) { onTap?() }
}

// Pallino pagina cliccabile
final class DotView: NSView {
    var isCurrent = false { didSet { if isCurrent != oldValue { needsDisplay = true } } }
    var onClick: (() -> Void)?
    override func draw(_ dirtyRect: NSRect) {
        let d = min(bounds.width, bounds.height)
        let rect = NSRect(x: (bounds.width - d) / 2, y: (bounds.height - d) / 2, width: d, height: d)
        let circle = NSBezierPath(ovalIn: rect)
        (isCurrent ? NSColor.white : NSColor.white.withAlphaComponent(0.25)).setFill()
        circle.fill()
    }
    override func mouseDown(with event: NSEvent) { onClick?() }
}

// Badge × per eliminare in modalità jiggle
final class DeleteBadgeView: NSView {
    var onTap: (() -> Void)?
    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn: bounds)
        NSColor(calibratedWhite: 0.28, alpha: 0.95).setFill()
        circle.fill()
        NSColor.white.withAlphaComponent(0.9).setStroke()
        circle.lineWidth = 1
        circle.stroke()
        let x = NSBezierPath()
        let m = bounds.width * 0.32
        x.move(to: NSPoint(x: m, y: m))
        x.line(to: NSPoint(x: bounds.width - m, y: bounds.height - m))
        x.move(to: NSPoint(x: bounds.width - m, y: m))
        x.line(to: NSPoint(x: m, y: bounds.height - m))
        NSColor.white.setStroke()
        x.lineWidth = 2.5
        x.lineCapStyle = .round
        x.stroke()
    }
    override func mouseDown(with event: NSEvent) { onTap?() }
}

final class CellContainerView: NSView {
    var onRightClick: ((NSEvent) -> Void)?
    override func rightMouseDown(with event: NSEvent) { onRightClick?(event) }
}

protocol AppCellDelegate: AnyObject {
    func cellDidRequestDelete(app: AppItem)
    func cellDidRequestOpenFolder(folder: FolderItem)
    func cellDidRequestFolderMenu(folder: FolderItem, event: NSEvent)
    var isJiggling: Bool { get }
}

// ─────────────────────────────────────────────────────────────
//  Cella: app o cartella, con hover, jiggle e badge ×
// ─────────────────────────────────────────────────────────────

final class AppCell: NSCollectionViewItem {
    /// Larghezza del titolo più lungo della griglia a cui appartiene la cella:
    /// la usa il riquadro hover. La imposta chi crea la cella.
    var hoverTitleWidth: CGFloat = 0
    weak var delegate: AppCellDelegate?
    private let iconView = NSImageView()
    private let folderView = FolderIconView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let badge = DeleteBadgeView()
    /// Sfondo discreto mostrato quando la cella è bersaglio di un drop "sopra".
    private let dropBackdrop = NSView()
    /// Riquadro scuro leggero che compare al passaggio del mouse.
    private let hoverBackdrop = NSView()
    private var dropActive = false
    private var baseIconFrame = NSRect.zero
    private var model: LaunchpadEntry?
    private var tracking: NSTrackingArea?
    private var hovering = false
    private var jigglingHere = false
    /// Rasterizzazione statica: un solo texture per cella invece di 4-5 layer.
    /// Si spegne quando la cella si anima (hover, jiggle, drop, morph).
    private static let rasterizationEnabled =
        ProcessInfo.processInfo.environment["LAUNCHPAD_RASTERIZE"] != "0"
    /// Nel pannello cartella le icone hanno la stessa dimensione della griglia.
    var iconSizeOverride: CGFloat?

    override func loadView() {
        self.view = CellContainerView()
        view.wantsLayer = true
        view.addSubview(iconView)
        view.addSubview(folderView)
        view.addSubview(nameLabel)
        view.addSubview(badge)

        // Feedback del drop: solo un velo bianco arrotondato, nessun colore
        // di sistema (niente evidenziazione blu).
        dropBackdrop.wantsLayer = true
        dropBackdrop.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.18).cgColor
        dropBackdrop.layer?.cornerCurve = .continuous
        dropBackdrop.isHidden = true
        view.addSubview(dropBackdrop, positioned: .below, relativeTo: iconView)

        // Hover: solo un riquadro scuro leggero dietro l'icona, nessuno zoom.
        hoverBackdrop.wantsLayer = true
        hoverBackdrop.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.20).cgColor
        hoverBackdrop.layer?.cornerCurve = .continuous
        hoverBackdrop.isHidden = true
        view.addSubview(hoverBackdrop, positioned: .below, relativeTo: dropBackdrop)

        iconView.imageScaling = .scaleProportionallyUpOrDown
        iconView.wantsLayer = true
        folderView.wantsLayer = true

        nameLabel.alignment = .center
        nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        nameLabel.textColor = .white
        nameLabel.maximumNumberOfLines = 1
        nameLabel.cell?.wraps = false
        nameLabel.cell?.usesSingleLineMode = true
        nameLabel.cell?.lineBreakMode = .byTruncatingTail
        nameLabel.shadow = {
            let s = NSShadow()
            s.shadowColor = NSColor.black.withAlphaComponent(0.6)
            s.shadowBlurRadius = 2.5
            s.shadowOffset = NSSize(width: 0, height: -1)
            return s
        }()

        badge.isHidden = true
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tracking = NSTrackingArea(rect: view.bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        view.addTrackingArea(tracking!)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        stopJiggle()
        hovering = false
        folderView.alphaValue = 1
        iconView.layer?.transform = CATransform3DIdentity
        badge.isHidden = true
        dropActive = false
        dropBackdrop.isHidden = true
        dropBackdrop.alphaValue = 1
        hoverBackdrop.isHidden = true
        hoverBackdrop.alphaValue = 1
        hoverTitleWidth = 0
        view.layer?.borderWidth = 0
        view.layer?.backgroundColor = nil
        (view as? CellContainerView)?.onRightClick = nil
        delegate = nil
        updateRasterization()
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let width = view.bounds.width
        let height = view.bounds.height

        // Etichetta: una riga da 18 pt, 8 pt sotto l'icona (come il Launchpad).
        let labelHeight: CGFloat = 18
        let labelY: CGFloat = 8
        let iconSize = iconSizeOverride ?? max(30, min(width * 0.62, height - labelHeight - 22, 96))
        let iconY = labelY + labelHeight + 8

        baseIconFrame = NSRect(x: (width - iconSize) / 2, y: iconY,
                               width: iconSize, height: iconSize)
        iconView.frame = baseIconFrame
        folderView.frame = baseIconFrame
        dropBackdrop.frame = dropBackdropFrame
        dropBackdrop.layer?.cornerRadius = dropBackdropFrame.width * 0.22
        nameLabel.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        let labelWidth = max(width - 8, hoverTitleWidth + 6)
        nameLabel.frame = NSRect(x: (width - labelWidth) / 2, y: labelY,
                                 width: labelWidth, height: labelHeight)
        // Il riquadro del hover comprende icona e nome.
        hoverBackdrop.frame = hoverBackdropFrame
        hoverBackdrop.layer?.cornerRadius = 14
        badge.frame = NSRect(x: baseIconFrame.minX - 4, y: baseIconFrame.maxY - 20, width: 20, height: 20)
        updateRasterization()
    }

    /// Cella ferma = un solo layer rasterizzato alla scala del display.
    private func updateRasterization() {
        guard let layer = view.layer else { return }
        let canRasterize = Self.rasterizationEnabled
            && !dropActive && !hovering && !jigglingHere && folderView.alphaValue >= 1
        layer.shouldRasterize = canRasterize
        if canRasterize { layer.rasterizationScale = view.window?.backingScaleFactor ?? 2 }
    }

    func configure(with model: LaunchpadEntry, delegate: AppCellDelegate, selected: Bool) {
        self.model = model
        self.delegate = delegate
        let jiggling = delegate.isJiggling

        switch model {
        case .app(let app):
            nameLabel.stringValue = app.name
            iconView.image = app.icon
            iconView.isHidden = false
            folderView.isHidden = true
            (view as? CellContainerView)?.onRightClick = nil
            // Il badge × compare solo in jiggle e solo per app cestinabili
            badge.isHidden = !(jiggling && Self.deletable(app))
            badge.onTap = { [weak self] in
                guard let self, case .app(let a) = self.model else { return }
                self.delegate?.cellDidRequestDelete(app: a)
            }
        case .folder(let folder):
            nameLabel.stringValue = folder.name
            iconView.isHidden = true
            folderView.isHidden = false
            folderView.previewIcons = folder.apps.prefix(9).compactMap { IconStore.shared.cached($0.path) }
            badge.isHidden = true
            (view as? CellContainerView)?.onRightClick = { [weak self] event in
                guard let self, case .folder(let f) = self.model else { return }
                self.delegate?.cellDidRequestFolderMenu(folder: f, event: event)
            }
        }

        if jiggling { startJiggle() } else { stopJiggle() }
        setSelectedRing(selected)
        setPressed(false)
        updateRasterization()
    }

    /// Stato “premuto” al mouseDown: l'icona si attenua, senza bordi di selezione.
    func setPressed(_ pressed: Bool) {
        iconView.alphaValue = pressed ? 0.6 : 1.0
        folderView.alphaValue = pressed ? 0.6 : 1.0
    }

    /// Rettangolo dell'icona (solo il quadrato arrotondato, senza il nome)
    /// nelle coordinate della cella: è il punto da cui nasce il pannello.
    var iconRectInCell: NSRect { baseIconFrame }

    /// Nasconde (o riporta) l'icona della cartella mentre la sua forma è il
    /// pannello: alpha sul layer, nessun layout e nessun cambio di frame.
    func setIconMorphHidden(_ hidden: Bool, duration: CFTimeInterval) {
        let target: CGFloat = hidden ? 0 : 1
        let layer = folderView.layer
        let from = layer?.presentation()?.opacity ?? Float(folderView.alphaValue)
        folderView.alphaValue = target
        guard duration > 0, let layer else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = from
        fade.toValue = target
        fade.duration = duration
        fade.timingFunction = CAMediaTimingFunction(name: hidden ? .easeIn : .easeOut)
        layer.add(fade, forKey: "iconMorph")
        updateRasterization()
    }

    static func deletable(_ app: AppItem) -> Bool {
        // Come l'originale: solo le app non di sistema si possono cestinare
        !app.isSystem && app.name != "Finder"
    }

    /// Aggiorna l'icona quando IconStore ha finito di caricarla in background:
    /// si cambia solo l'immagine, la cella non viene ricreata.
    func refreshIcon() {
        guard let model else { return }
        switch model {
        case .app(let app):
            if let img = IconStore.shared.cached(app.path) { iconView.image = img }
        case .folder(let folder):
            let icons = folder.apps.prefix(9).compactMap { IconStore.shared.cached($0.path) }
            if !icons.isEmpty { folderView.previewIcons = icons }
        }
    }

    /// Rettangolo dell'icona ingrandita (scala 1.08) quando è bersaglio.
    private var scaledIconFrame: NSRect {
        let s: CGFloat = 1.08
        let w = baseIconFrame.width * s, h = baseIconFrame.height * s
        return NSRect(x: baseIconFrame.midX - w / 2, y: baseIconFrame.midY - h / 2,
                      width: w, height: h)
    }

    /// Velo bianco arrotondato dietro l'icona ingrandita.
    private var dropBackdropFrame: NSRect {
        let pad = baseIconFrame.width * 0.07
        return scaledIconFrame.insetBy(dx: -pad, dy: -pad)
    }

    /// Riquadro del hover: contiene icona e nome. La larghezza è quella del
    /// titolo più lungo della griglia, così nessun nome va a capo.
    private var hoverBackdropFrame: NSRect {
        let cellWidth = view.bounds.width
        let textWidth = max(nameLabel.intrinsicContentSize.width, hoverTitleWidth) + 14
        let width = max(baseIconFrame.width + 8, textWidth)
        let bottom: CGFloat = 2
        let top = baseIconFrame.maxY + 6
        return NSRect(x: (cellWidth - width) / 2, y: bottom,
                      width: width, height: top - bottom)
    }

    /// Bersaglio del drag: sfondo bianco discreto e icona a 1.08, senza blu.
    func setDropTarget(_ on: Bool) {
        guard baseIconFrame != .zero, on != dropActive else { return }
        dropActive = on
        updateRasterization()
        let target = on ? scaledIconFrame : baseIconFrame
        if on {
            dropBackdrop.frame = dropBackdropFrame
            dropBackdrop.layer?.cornerRadius = dropBackdropFrame.width * 0.22
            dropBackdrop.alphaValue = 1
            dropBackdrop.isHidden = false
            view.addSubview(dropBackdrop, positioned: .below, relativeTo: iconView)
        }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.14
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            dropBackdrop.animator().alphaValue = on ? 1 : 0
            iconView.animator().frame = target
            folderView.animator().frame = target
        }, completionHandler: { [weak self] in
            guard let self, !self.dropActive else { return }
            self.dropBackdrop.isHidden = true
            self.updateRasterization()
        })
    }

    /// Nessun bordo bianco di selezione: il Launchpad originale non lo mostra.
    func setSelectedRing(_ selected: Bool) {
        guard let layer = view.layer else { return }
        layer.cornerRadius = 0
        layer.borderWidth = 0
        layer.backgroundColor = nil
    }

    /// La collection view non deve mai tingere la cella (blu di sistema).
    private func clearSystemHighlight() {
        guard let layer = view.layer else { return }
        layer.borderWidth = 0
        layer.backgroundColor = nil
    }

    override var isSelected: Bool {
        didSet { clearSystemHighlight() }
    }

    /// Il drop "sopra" è gestito da setDropTarget; gli stati di sistema
    /// vengono azzerati per non mostrare l'evidenziazione blu predefinita.
    override var highlightState: NSCollectionViewItem.HighlightState {
        didSet {
            guard highlightState != oldValue else { return }
            if highlightState == .asDropTarget {
                setDropTarget(true)
            } else if oldValue == .asDropTarget {
                setDropTarget(false)
            }
            clearSystemHighlight()
        }
    }

    // — Hover: nessuno zoom, compare un riquadro scuro leggero dietro l'icona —
    override func mouseEntered(with event: NSEvent) {
        guard let d = delegate, !d.isJiggling, !dropActive, baseIconFrame != .zero else { return }
        hovering = true
        updateRasterization()
        hoverBackdrop.isHidden = false
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            hoverBackdrop.animator().alphaValue = 1
        }
    }
    override func mouseExited(with event: NSEvent) {
        guard !dropActive else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            hoverBackdrop.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self else { return }
            // Se il mouse è già rientrato, la dissolvenza è stata annullata.
            guard self.hoverBackdrop.alphaValue < 0.01 else { return }
            self.hovering = false
            self.hoverBackdrop.isHidden = true
            self.updateRasterization()
        })
    }

    // — Jiggle: tremolio stile iOS —
    func startJiggle() {
        jigglingHere = true
        updateRasterization()
        for v in [iconView, folderView] as [NSView] {
            if v.layer?.animation(forKey: "jiggle") != nil { continue }
            let wobble = CAKeyframeAnimation(keyPath: "transform.rotation")
            wobble.values = [-0.035, 0.035, -0.035]
            wobble.duration = 0.25
            wobble.repeatCount = .infinity
            wobble.timeOffset = CFTimeInterval.random(in: 0...0.25)
            v.layer?.add(wobble, forKey: "jiggle")
        }
    }
    func stopJiggle() {
        iconView.layer?.removeAnimation(forKey: "jiggle")
        folderView.layer?.removeAnimation(forKey: "jiggle")
        iconView.layer?.transform = CATransform3DIdentity
        folderView.layer?.transform = CATransform3DIdentity
        jigglingHere = false
        updateRasterization()
    }

    // Animazione di lancio: l'icona si espande e svanisce
    func playLaunchAnimation(completion: @escaping () -> Void) {
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.16
            iconView.animator().alphaValue = 0.9
            folderView.animator().alphaValue = 0.9
            // Leggero ingrandimento (1.1) mentre la finestra sfuma.
            let f = baseIconFrame.insetBy(dx: -baseIconFrame.width * 0.05,
                                          dy: -baseIconFrame.height * 0.05)
            iconView.animator().frame = f
            folderView.animator().frame = f
        }, completionHandler: completion)
    }
}

// ─────────────────────────────────────────────────────────────
//  Pannello centrale di una cartella
// ─────────────────────────────────────────────────────────────

final class CenteredTextFieldCell: NSTextFieldCell {
    /// Rect del testo ridotto all'altezza della riga e centrato in verticale.
    private func centered(_ rect: NSRect) -> NSRect {
        let font = self.font ?? NSFont.systemFont(ofSize: 15)
        let lineHeight = min(ceil(font.boundingRectForFont.height), rect.height)
        return NSRect(x: rect.minX,
                      y: rect.minY + (rect.height - lineHeight) / 2,
                      width: rect.width,
                      height: lineHeight)
    }

    override func titleRect(forBounds rect: NSRect) -> NSRect {
        centered(super.titleRect(forBounds: rect))
    }

    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        centered(super.drawingRect(forBounds: rect))
    }

    override func select(withFrame rect: NSRect, in controlView: NSView,
                         editor textObj: NSText, delegate: Any?,
                         start selStart: Int, length selLength: Int) {
        super.select(withFrame: centered(rect), in: controlView, editor: textObj,
                     delegate: delegate, start: selStart, length: selLength)
    }

    /// È qui che AppKit imposta i colori del field editor: cursore e selezione
    /// restano bianchi invece dei colori di sistema (blu dell'accento).
    override func setUpFieldEditorAttributes(_ textObj: NSText) -> NSText {
        let editor = super.setUpFieldEditorAttributes(textObj)
        if let textView = editor as? NSTextView {
            textView.drawsBackground = false
            textView.textColor = .white
            textView.insertionPointColor = .white
            textView.selectedTextAttributes = [
                .backgroundColor: NSColor.white.withAlphaComponent(0.3),
                .foregroundColor: NSColor.white
            ]
        }
        return editor
    }
}

/// Capsula della ricerca: lente a sinistra e campo centrato verticalmente.
final class SearchCapsuleView: NSView {
    private let lens = NSImageView()
    private let field: NSTextField
    private let lensSide: CGFloat = 16

    init(field: NSTextField, height: CGFloat) {
        self.field = field
        super.init(frame: NSRect(x: 0, y: 0, width: 240, height: height))
        wantsLayer = true
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.2).cgColor
        layer?.cornerRadius = height / 2
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true

        lens.image = NSImage(systemSymbolName: "magnifyingglass",
                             accessibilityDescription: "Cerca")
        lens.contentTintColor = NSColor.white.withAlphaComponent(0.6)
        lens.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 14, weight: .regular)
        lens.imageScaling = .scaleProportionallyDown
        addSubview(lens)
        addSubview(field)

        arrangeContents(size: bounds.size)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non usato") }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height / 2
        arrangeContents(size: bounds.size)
    }

    /// Frame calcolati dall'altezza: lente e campo restano sul centro.
    private func arrangeContents(size: NSSize) {
        let height = size.height
        lens.frame = NSRect(x: 12, y: (height - lensSide) / 2,
                            width: lensSide, height: lensSide)
        let x = lens.frame.maxX + 7
        field.frame = NSRect(x: x, y: (height - 22) / 2,
                             width: max(10, size.width - x - 12), height: 22)
    }

    /// Un click sulla capsula (lente o margini) porta il cursore nel campo.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(field)
    }
}

// ─────────────────────────────────────────────────────────────
//  Controller principale
// ─────────────────────────────────────────────────────────────

/// Gruppo di una pagina/entry: "Le tue app" oppure "App di sistema".
// ─────────────────────────────────────────────────────────────
//  Sfondo: tre modalità selezionabili
//    "wallpaper" (default) — immagine del desktop pre-sfocata UNA volta,
//                            un solo layer opaco, nessun effetto live
//    "glass"               — NSVisualEffectView .behindWindow storico
//    "solid"               — gradiente scuro opaco
//
//  Scelta: variabile d'ambiente LAUNCHPAD_BACKGROUND_MODE (solo test),
//  poi il default utente `backgroundMode`.
// ─────────────────────────────────────────────────────────────
