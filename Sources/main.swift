import Cocoa
import CoreImage
import QuartzCore

// ─────────────────────────────────────────────────────────────
//  MioLaunchpad 2.0 — sostituto nativo e completo del Launchpad
//
//  Architettura (dall'originale 1.0, invariata):
//  AppScanner → scansiona /Applications, ordina per data di
//  aggiunta, separa app di sistema. Il controller pagina la
//  griglia, gestisce ricerca, swipe, tastiera e animazioni.
//
//  Novità 2.0:
//  - Cartelle: trascina un'icona sopra un'altra per crearne una
//  - Drag & drop per riordinare, layout salvato su disco
//  - Jiggle con tasto ⌥ + badge × per cestinare le app
//  - Icone grandi (7×6), hover con zoom, animazione di lancio
//  - Tastiera completa: frecce + Invio, pallini cliccabili
// ─────────────────────────────────────────────────────────────

/// Unica definizione della griglia: 7 colonne × 6 righe = 42 app per pagina.
enum GridMetrics {
    static let columns = 7
    static let rows = 6
    static let pageSize = columns * rows
}

extension Notification.Name {
    static let closeLaunchpad = Notification.Name("CloseLaunchpad")
    static let showContextMenu = Notification.Name("ShowContextMenu")
}

// ─────────────────────────────────────────────────────────────
//  Cache delle icone: caricamento in BACKGROUND
//
//  Prima ogni avvio chiamava NSWorkspace.icon(forFile:) per 120+ app
//  sul main thread: era questa la lentezza all'apertura. Ora la cella
//  chiede l'icona e riceve subito un segnaposto; quando il caricamento
//  in background finisce, le celle visibili si aggiornano sul posto
//  (nessun rebuild della griglia).
// ─────────────────────────────────────────────────────────────

final class IconStore {
    static let shared = IconStore()

    static let placeholder: NSImage = NSImage(named: NSImage.applicationIconName)
        ?? NSImage(size: NSSize(width: 64, height: 64))

    private var loaded: [String: NSImage] = [:]   // letto/scritto solo sul main
    private var requested = Set<String>()
    private let queue = DispatchQueue(label: "com.miolaunchpad.icons", qos: .userInitiated)

    /// Chiamata sul main quando un lotto di icone è pronto.
    var onIconsReady: (([String]) -> Void)?

    func cached(_ path: String) -> NSImage? { loaded[path] }

    func icon(for path: String) -> NSImage {
        if let img = loaded[path] { return img }
        request([path])
        return Self.placeholder
    }

    func request(_ paths: [String]) {
        var todo: [String] = []
        for p in paths where !p.isEmpty && !requested.contains(p) {
            requested.insert(p)
            todo.append(p)
        }
        guard !todo.isEmpty else { return }
        queue.async { [weak self] in
            var result: [String: NSImage] = [:]
            for p in todo {
                // Safari in /Applications è un symlink: senza risolverlo l'icona
                // mostra la freccetta di alias in basso a sinistra.
                let resolved = URL(fileURLWithPath: p).resolvingSymlinksInPath().path
                result[p] = NSWorkspace.shared.icon(forFile: resolved)
            }
            DispatchQueue.main.async {
                guard let self else { return }
                for (p, img) in result { self.loaded[p] = img }
                self.onIconsReady?(todo)
            }
        }
    }
}

struct AppItem {
    var name: String
    var path: String
    var date: Date
    var isSystem: Bool

    /// Segnaposto finché IconStore non ha finito (in background).
    var icon: NSImage { IconStore.shared.icon(for: path) }
}

struct FolderItem {
    var id: UUID
    var name: String
    var apps: [AppItem]
}

enum LaunchpadEntry {
    case app(AppItem)
    case folder(FolderItem)
}

// ─────────────────────────────────────────────────────────────
//  Persistenza: ~/.classic_launchpad_state.json
//  Solo percorsi e nomi: le icone restano nella IconStore.
// ─────────────────────────────────────────────────────────────

final class LaunchpadStore {
    static let shared = LaunchpadStore()

    struct SavedFolder: Codable {
        var id: UUID
        var name: String
        var apps: [String]
    }

    /// Un elemento dell'ordine utente: un'app oppure una cartella.
    struct SavedEntry: Codable {
        var app: String?
        var folder: SavedFolder?
    }

    struct SavedState: Codable {
        var version: Int = 1
        var user: [SavedEntry] = []
        /// Formato v1: solo percorsi delle app di sistema, senza cartelle.
        var system: [String] = []
        /// Formato v2: gruppo di sistema completo, con cartelle.
        var systemEntries: [SavedEntry]? = nil
    }

    private let fileURL = URL(fileURLWithPath: NSHomeDirectory() + "/.classic_launchpad_state.json")
    private let legacyURL = FileManager.default.urls(for: .applicationSupportDirectory,
                                                     in: .userDomainMask).first!
        .appendingPathComponent("MioLaunchpad/state.json")

    private(set) var state: SavedState?
    private var loaded = false

    func load() -> SavedState? {
        guard !loaded else { return state }
        loaded = true
        if let data = try? Data(contentsOf: fileURL),
           let saved = try? JSONDecoder().decode(SavedState.self, from: data) {
            state = saved
        } else {
            // Primo avvio col formato nuovo: importa l'ordine del vecchio stato
            // (Application Support) per non riordinare il layout dell'utente.
            state = legacyState()
        }
        return state
    }

    private static func saved(_ entry: LaunchpadEntry) -> SavedEntry {
        switch entry {
        case .app(let a):
            return SavedEntry(app: a.path, folder: nil)
        case .folder(let f):
            return SavedEntry(app: nil,
                              folder: SavedFolder(id: f.id, name: f.name,
                                                  apps: f.apps.map { $0.path }))
        }
    }

    func save(user: [LaunchpadEntry], system: [LaunchpadEntry]) {
        let saved = SavedState(
            version: 1,
            user: user.map(Self.saved),
            // Campo storico: le sole app di sistema, per i lettori vecchi.
            system: system.compactMap {
                if case .app(let a) = $0 { return a.path }
                return nil
            },
            systemEntries: system.map(Self.saved)
        )
        state = saved
        guard let data = try? JSONEncoder().encode(saved) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }

    /// Ripristino layout: dimentica anche il vecchio stato, che altrimenti
    /// verrebbe reimportato come "primo avvio".
    func reset() {
        try? FileManager.default.removeItem(at: fileURL)
        state = SavedState()
        loaded = true
    }

    private func legacyState() -> SavedState? {
        struct LegacyFolder: Codable {
            var id: String
            var name: String
            var members: [String]
        }
        struct LegacyState: Codable {
            var order: [String] = []
            var folders: [LegacyFolder] = []
        }
        guard let data = try? Data(contentsOf: legacyURL),
              let old = try? JSONDecoder().decode(LegacyState.self, from: data) else { return nil }
        let foldered = Set(old.folders.flatMap { $0.members })
        var entries: [SavedEntry] = old.order
            .filter { !foldered.contains($0) }
            .map { SavedEntry(app: $0, folder: nil) }
        for f in old.folders where f.members.count >= 2 {
            entries.append(SavedEntry(app: nil,
                                      folder: SavedFolder(id: UUID(uuidString: f.id) ?? UUID(),
                                                          name: f.name, apps: f.members)))
        }
        return SavedState(version: 1, user: entries, system: [])
    }
}

// ─────────────────────────────────────────────────────────────
//  Scansione applicazioni
// ─────────────────────────────────────────────────────────────

final class AppScanner {
    static func scan() -> (userApps: [AppItem], systemApps: [AppItem]) {
        var mainApps: [AppItem] = []
        var systemApps: [AppItem] = []
        var processed = Set<String>()

        let ownBundle = Bundle.main.bundlePath
        let hiddenNames: Set<String> = ["MioLaunchpad", "CleanLaunchpad"]

        let paths = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path
        ]

        for path in paths {
            guard let files = try? FileManager.default.contentsOfDirectory(atPath: path) else { continue }
            for file in files {
                if file.hasSuffix(".app") {
                    let fullPath = (path as NSString).appendingPathComponent(file)
                    if processed.contains(fullPath) { continue }
                    processed.insert(fullPath)

                    // Nasconde se stesso dalla griglia (come fa il Launchpad originale)
                    let name = (file as NSString).deletingPathExtension
                    if fullPath.hasPrefix(ownBundle) || hiddenNames.contains(name) { continue }

                    // L'icona NON si legge qui: la risolve IconStore in background,
                    // così l'apertura non aspetta 120+ NSWorkspace.icon sul main thread.

                    // Data di aggiunta alla cartella Applicazioni: equivale alla data di download/installazione,
                    // molto più affidabile della data di creazione del bundle .app
                    let fileURL = URL(fileURLWithPath: fullPath)
                    let resourceValues = try? fileURL.resourceValues(forKeys: [.addedToDirectoryDateKey])
                    let date = resourceValues?.addedToDirectoryDate ?? Date.distantPast

                    // Separiamo le app di sistema dalle altre
                    let isSystem = path.hasPrefix("/System") && name != "Safari"
                    let item = AppItem(name: name, path: fullPath, date: date, isSystem: isSystem)
                    if isSystem { systemApps.append(item) } else { mainApps.append(item) }
                }
            }
        }

        mainApps.sort { $0.date < $1.date }
        systemApps.sort { $0.date < $1.date }

        if mainApps.isEmpty && systemApps.isEmpty {
            let finderPath = "/System/Library/CoreServices/Finder.app"
            mainApps.append(AppItem(name: "Finder", path: finderPath,
                                    date: Date(), isSystem: false))
        }

        return (mainApps, systemApps)
    }
}

// ─────────────────────────────────────────────────────────────
//  Finestra + viste di base
// ─────────────────────────────────────────────────────────────

final class LaunchpadWindow: NSWindow {
    // Catch-all: ogni evento destinato alla finestra passa di qui prima di
    // arrivare alle view. È l'unico punto in cui lo scroll del trackpad non
    // può sfuggirci, qualunque view sia sotto il cursore (griglia, scroll
    // view interna, campo di ricerca...).
    var onScroll: ((NSEvent) -> Void)?
    var onSwipe: ((NSEvent) -> Void)?

    override var canBecomeKey: Bool { return true }
    override var canBecomeMain: Bool { return true }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .scrollWheel:
            onScroll?(event)
        case .swipe:
            onSwipe?(event)
        default:
            break
        }
        super.sendEvent(event)
    }
}

final class LaunchpadBackgroundView: NSVisualEffectView {
    override func mouseDown(with event: NSEvent) {
        NotificationCenter.default.post(name: .closeLaunchpad, object: nil)
    }
    override func rightMouseDown(with event: NSEvent) {
        NotificationCenter.default.post(name: .showContextMenu, object: event)
    }
}

final class DimOverlayView: NSView {
    override func mouseDown(with event: NSEvent) {
        NotificationCenter.default.post(name: .closeLaunchpad, object: nil)
    }
    override func rightMouseDown(with event: NSEvent) {
        NotificationCenter.default.post(name: .showContextMenu, object: event)
    }
}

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
    weak var delegate: AppCellDelegate?
    private let iconView = NSImageView()
    private let folderView = FolderIconView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let badge = DeleteBadgeView()
    /// Sfondo discreto mostrato quando la cella è bersaglio di un drop "sopra".
    private let dropBackdrop = NSView()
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
        nameLabel.frame = NSRect(x: 4, y: labelY, width: width - 8, height: labelHeight)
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

    // — Hover con zoom leggero —
    override func mouseEntered(with event: NSEvent) {
        guard let d = delegate, !d.isJiggling, !dropActive else { return }
        hovering = true
        updateRasterization()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.12
            var f = baseIconFrame.insetBy(dx: -5, dy: -5)
            f.origin.x -= 0; f.origin.y -= 5
            iconView.animator().frame = f
            folderView.animator().frame = f
        }
    }
    override func mouseExited(with event: NSEvent) {
        guard !dropActive else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.12
            iconView.animator().frame = baseIconFrame
            folderView.animator().frame = baseIconFrame
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.hovering = false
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

    private func reloadPage() {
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

enum LaunchpadBackgroundMode: String {
    case wallpaper
    case glass
    case solid

    static var selected: LaunchpadBackgroundMode {
        for raw in [ProcessInfo.processInfo.environment["LAUNCHPAD_BACKGROUND_MODE"],
                    UserDefaults.standard.string(forKey: "backgroundMode")] {
            if let raw, let mode = LaunchpadBackgroundMode(rawValue: raw.lowercased()) { return mode }
        }
        return .wallpaper
    }
}

/// Rende lo sfondo del desktop una volta sola: scala come fa il sistema,
/// sfoca, applica velo 18% e tinta, restituisce un CGImage opaco.
/// Cache per display; si ricostruisce solo se URL, data di modifica,
/// dimensione in pixel o opzioni di scala cambiano.
enum WallpaperBackground {
    private struct Cached {
        let key: String
        let image: CGImage?
    }

    private static var cache: [CGDirectDisplayID: Cached] = [:]
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// Raggio della sfocatura in punti: tarato per somigliare al material
    /// .underWindowBackground del vecchio percorso "glass".
    private static let blurPoints: CGFloat = 34
    /// Velo scuro e tinta chiara cotti nell'immagine (prima erano due layer).
    private static let dimAlpha: CGFloat = 0.18
    private static let tintAlpha: CGFloat = 0.035

    static func image(for screen: NSScreen) -> CGImage? {
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        let scale = screen.backingScaleFactor
        let pixelSize = CGSize(width: (screen.frame.width * scale).rounded(),
                               height: (screen.frame.height * scale).rounded())
        let url = NSWorkspace.shared.desktopImageURL(for: screen)
        var modified: TimeInterval = 0
        if let url, let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
           let date = attrs[.modificationDate] as? Date {
            modified = date.timeIntervalSince1970
        }
        let options = NSWorkspace.shared.desktopImageOptions(for: screen) ?? [:]
        let scaling = (options[.imageScaling] as? NSNumber)?.intValue ?? 3
        let clipping = (options[.allowClipping] as? NSNumber)?.boolValue ?? false
        let fillColor = (options[.fillColor] as? NSColor) ?? .black
        let key = "\(url?.path ?? "-")|\(modified)|\(Int(pixelSize.width))x\(Int(pixelSize.height))"
            + "|\(scaling)|\(clipping)|\(fillColor)"

        if let cached = cache[displayID], cached.key == key { return cached.image }
        let image = url.flatMap {
            render(url: $0, pointsSize: screen.frame.size, pixelSize: pixelSize,
                   scaling: scaling, clipping: clipping, fillColor: fillColor)
        }
        cache[displayID] = Cached(key: key, image: image)
        return image
    }

    private static func render(url: URL, pointsSize: CGSize, pixelSize: CGSize,
                               scaling: Int, clipping: Bool, fillColor: NSColor) -> CGImage? {
        guard let source = NSImage(contentsOf: url) else { return nil }
        var proposed = NSRect(origin: .zero, size: source.size)
        guard let cg = source.cgImage(forProposedRect: &proposed, context: nil, hints: nil),
              cg.width > 1, cg.height > 1 else { return nil }

        // Buffer ridotto: la sfocatura costa poco e l'immagine resta identica.
        let factor = min(1, 1280 / max(pixelSize.width, pixelSize.height))
        let smallSize = CGSize(width: max(1, (pixelSize.width * factor).rounded()),
                               height: max(1, (pixelSize.height * factor).rounded()))
        guard let small = makeContext(smallSize) else { return nil }
        small.interpolationQuality = .high
        small.setFillColor(fillColor.cgColor)
        small.fill(CGRect(origin: .zero, size: smallSize))
        draw(cg, into: small, target: CGRect(origin: .zero, size: smallSize),
             scaling: scaling, clipping: clipping)
        guard let smallImage = small.makeImage() else { return nil }

        // Clamp ai bordi prima del blur: nessun alone trasparente sul perimetro.
        let radius = max(1, blurPoints * (smallSize.width / max(pointsSize.width, 1)))
        let ext = CGRect(origin: .zero, size: smallSize)
        let blurred = CIImage(cgImage: smallImage)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: radius)
            .cropped(to: ext)
        guard let blurredImage = ciContext.createCGImage(blurred, from: ext) else { return nil }

        guard let full = makeContext(pixelSize) else { return nil }
        let fullRect = CGRect(origin: .zero, size: pixelSize)
        full.interpolationQuality = .high
        full.setFillColor(fillColor.cgColor)
        full.fill(fullRect)
        full.draw(blurredImage, in: fullRect)
        full.setFillColor(NSColor.black.withAlphaComponent(dimAlpha).cgColor)
        full.fill(fullRect)
        full.setFillColor(NSColor.white.withAlphaComponent(tintAlpha).cgColor)
        full.fill(fullRect)
        return full.makeImage()
    }

    private static func makeContext(_ size: CGSize) -> CGContext? {
        CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                  bitsPerComponent: 8, bytesPerRow: 0, space: colorSpace,
                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)
    }

    /// NSImageScaling: 0 proporzionale, 1 stira, 2 centro, 3 proporzionale.
    /// `allowClipping` acceso = riempi (cover), spento = adatta (contain).
    private static func draw(_ image: CGImage, into ctx: CGContext, target: CGRect,
                             scaling: Int, clipping: Bool) {
        let src = CGSize(width: image.width, height: image.height)
        let srcAspect = src.width / src.height
        let dstAspect = target.width / target.height
        var rect = target

        switch scaling {
        case 1:                                     // stira
            break
        case 2:                                     // centro, dimensione nativa
            rect = CGRect(x: target.midX - src.width / 2, y: target.midY - src.height / 2,
                          width: src.width, height: src.height)
        default:
            if clipping {                           // riempi: taglia i lati lunghi
                if srcAspect > dstAspect {
                    let w = target.height * srcAspect
                    rect = CGRect(x: target.midX - w / 2, y: target.minY, width: w, height: target.height)
                } else {
                    let h = target.width / srcAspect
                    rect = CGRect(x: target.minX, y: target.midY - h / 2, width: target.width, height: h)
                }
            } else {                                // adatta: lascia il colore di riempimento
                if srcAspect > dstAspect {
                    let h = target.width / srcAspect
                    rect = CGRect(x: target.minX, y: target.midY - h / 2, width: target.width, height: h)
                } else {
                    let w = target.height * srcAspect
                    rect = CGRect(x: target.midX - w / 2, y: target.minY, width: w, height: target.height)
                }
            }
        }

        ctx.saveGState()
        ctx.clip(to: target)
        ctx.draw(image, in: rect)
        ctx.restoreGState()
    }
}

/// Sfondo statico: si comporta come il vecchio material per i click.
class StaticBackdropView: NSView {
    override func mouseDown(with event: NSEvent) {
        NotificationCenter.default.post(name: .closeLaunchpad, object: nil)
    }
    override func rightMouseDown(with event: NSEvent) {
        NotificationCenter.default.post(name: .showContextMenu, object: event)
    }
}

/// Gradiente scuro opaco: nessun blur, nessuna trasparenza a schermo intero.
final class SolidBackdropView: StaticBackdropView {
    override func makeBackingLayer() -> CALayer { CAGradientLayer() }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        guard let g = layer as? CAGradientLayer else { return }
        g.colors = [NSColor(srgbRed: 0.055, green: 0.067, blue: 0.110, alpha: 1).cgColor,
                    NSColor(srgbRed: 0.100, green: 0.120, blue: 0.190, alpha: 1).cgColor,
                    NSColor(srgbRed: 0.030, green: 0.040, blue: 0.070, alpha: 1).cgColor]
        g.locations = [0, 0.45, 1]
        g.startPoint = CGPoint(x: 0.5, y: 1)
        g.endPoint = CGPoint(x: 0.5, y: 0)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non usato") }
    override var isOpaque: Bool { true }
}

/// Immagine del desktop già sfocata e scurita: un solo layer opaco con
/// contents statico. Niente material: il WindowServer non ricalcola nulla.
final class WallpaperBackdropView: StaticBackdropView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.contentsGravity = .resize
        layer?.isOpaque = true
        layer?.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) non usato") }
    override var isOpaque: Bool { true }

    func setImage(_ image: CGImage) {
        layer?.contents = image
    }
}

private enum EntryGroup {
    case user
    case system
}

final class LaunchpadWindowController: NSWindowController, NSTextFieldDelegate,
                                       NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout,
                                       AppCellDelegate {
    /// Radice dei contenuti (spazio coordinate di menu, pannelli, hit test).
    private var backgroundView: NSView!
    /// Solo in modalità "glass": il vecchio NSVisualEffectView.
    private var glassBackground: LaunchpadBackgroundView?
    private var solidBackdrop: SolidBackdropView?
    private var wallpaperBackdrop: WallpaperBackdropView?
    private var pageContainerView: NSView!
    private var stripView: NSView!
    private var dotsStackView: NSStackView!
    private var sectionLabel: NSTextField!
    private var emptyLabel: NSTextField!
    private var leftArrow: ArrowView!
    private var rightArrow: ArrowView!
    var searchField: NSTextField!
    private var searchCapsule: SearchCapsuleView!

    var currentPage = 0
    var allPages: [[LaunchpadEntry]] = [[]]
    var originalPages: [[LaunchpadEntry]] = [[]]
    var systemStartIndex = 0
    var isSearching = false
    private var jiggling = false
    var isJiggling: Bool { jiggling }
    private var selectedPath: String?
    private var itemByPath: [String: AppItem] = [:]
    private var userEntries: [LaunchpadEntry] = []
    private var systemEntries: [LaunchpadEntry] = []
    private var folderPanel: FolderPanelController?
    private var dropTargetKey: String?
    private var isDragging = false
    private var pendingClickPoint: NSPoint?
    private var pendingClickIndex: IndexPath?
    private var pendingClickCV: PageCollectionView?

    // — Motore di paginazione —
    // Le pagine sono costruite UNA volta e affiancate in un "nastro": durante
    // lo swipe si sposta solo il frame del nastro, senza ricreare collection
    // view né celle. È questo che rende lo scorrimento fluido.
    private var pagesByIndex: [Int: PageHostView] = [:]
    private var pageCacheDirty = true
    private var neighborWarmupScheduled = false
    private var pageWidth: CGFloat = 1
    private var pageHeight: CGFloat = 1
    private var pageOffset: CGFloat = 0
    private var isAnimatingPage = false
    private var pageAnimationToken = 0
    private var lastPageNavTime: TimeInterval = 0
    private var gestureActive = false
    private var gestureStartOffset: CGFloat = 0
    private var gestureDx: CGFloat = 0
    private var gestureLastDx: CGFloat = 0
    private var lastDiscreteScroll: TimeInterval = 0
    private var gestureTimer: Timer?
    private var keyRepeatTimer: Timer?
    private var keyRepeatDirection = 0
    private var lastKeyRepeatEvent: TimeInterval = 0


    /// Collection view della pagina corrente (selezione, popover, cestino...)
    private var collectionView: PageCollectionView? {
        guard currentPage >= 0, currentPage < allPages.count else { return nil }
        return pagesByIndex[currentPage]?.collectionView ?? pageHost(for: currentPage)?.collectionView
    }

    convenience init() {
        // Schermo sotto il mouse (supporto multi-monitor), non sempre il principale
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        let screenRect = screen?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let window = LaunchpadWindow(contentRect: screenRect, styleMask: [.borderless], backing: .buffered, defer: false)
        window.level = .floating
        window.isOpaque = false
        window.backgroundColor = .clear

        self.init(window: window)

        // Una sola scansione: metadati sul main (veloce), icone in background.
        rebuildModel()
        setupUI(screenRect: screenRect)

        // Catch-all sulla finestra: lo scroll arriva qui SEMPRE, qualunque
        // view sia sotto il cursore.
        window.onScroll = { [weak self] event in self?.handleScroll(event) }
        window.onSwipe = { [weak self] event in
            guard let self, !self.isSearching else { return }
            if event.deltaX > 0 { self.turnPage(direction: -1) }
            else if event.deltaX < 0 { self.turnPage(direction: 1) }
        }
        IconStore.shared.onIconsReady = { [weak self] _ in self?.iconsDidLoad() }

        NotificationCenter.default.addObserver(self, selector: #selector(closeLaunchpad),
                                               name: .closeLaunchpad, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(showMenu(_:)),
                                               name: .showContextMenu, object: nil)

        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self = self else { return event }
            return self.handleKeyDown(event) ? nil : event
        }

        NSEvent.addLocalMonitorForEvents(matching: .keyUp) { [weak self] event in
            if event.keyCode == 123 || event.keyCode == 124 { self?.stopKeyRepeat() }
            return event
        }

        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            guard let self = self else { return event }
            // Come nel Launchpad originale: tenere premuto ⌥ attiva il jiggle
            self.setJiggle(event.modifierFlags.contains(.option))
            return event
        }

        // Lo scroll del trackpad NON passa più da un local monitor: lo prende
        // sendEvent della finestra (catch-all), così non dipende da quale view
        // è sotto il cursore. Qui resta solo l'hover per le frecce ‹ ›.
        NSEvent.addLocalMonitorForEvents(matching: .mouseMoved) { [weak self] event in
            self?.updateArrowHover(x: event.locationInWindow.x)
            return event
        }

        // Un click “vero” è un mouseUp entro 4 pt dal mouseDown, senza drag.
        // Il lancio non può stare in didSelectItemsAt: quello scatta al mouseDown.
        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown]) { [weak self] event in
            guard let self = self else { return event }
            self.pendingClickPoint = event.locationInWindow
            self.pendingClickIndex = nil
            self.pendingClickCV = nil
            guard self.folderPanel == nil,
                  let hit = self.window?.contentView?.hitTest(event.locationInWindow),
                  !(hit is DeleteBadgeView),
                  let cv = self.pageCollectionView(at: event.locationInWindow) else { return event }
            let local = cv.convert(event.locationInWindow, from: nil)
            let index = cv.indexPathForItem(at: local)
            self.pendingClickCV = cv
            self.pendingClickIndex = index
            if let index = index { (cv.item(at: index) as? AppCell)?.setPressed(true) }
            return event
        }

        NSEvent.addLocalMonitorForEvents(matching: [.leftMouseUp]) { [weak self] event in
            guard let self = self else { return event }
            let down = self.pendingClickPoint
            let index = self.pendingClickIndex
            let cv = self.pendingClickCV
            if let cv = cv, let index = index { (cv.item(at: index) as? AppCell)?.setPressed(false) }
            self.pendingClickPoint = nil
            self.pendingClickIndex = nil
            self.pendingClickCV = nil
            guard let down = down, !self.isDragging else { return event }
            let dx = event.locationInWindow.x - down.x
            let dy = event.locationInWindow.y - down.y
            let distance = (dx * dx + dy * dy).squareRoot()
            guard distance < 4 else { return event }

            if let panel = self.folderPanel {
                if panel.contains(event.locationInWindow) {
                    panel.handleClick(atWindowPoint: event.locationInWindow)
                }
                return event
            }

            guard let cv = cv, let ip = index else { return event }
            let page = self.pageIndex(of: cv)
            guard page == self.currentPage, page >= 0, page < self.allPages.count,
                  ip.item < self.allPages[page].count else { return event }
            self.activate(self.allPages[page][ip.item], cell: cv.item(at: ip) as? AppCell)
            return event
        }

        // Le icone si caricano in background: la finestra è già visibile.
        startIconPreload()

    }

    // — Costruzione modello: scansione + stato salvato uniti —
    //  Due gruppi ordinati e simmetrici: `userEntries` ("Le tue app") e
    //  `systemEntries` ("App di sistema"). Entrambi possono contenere
    //  cartelle. Il gruppo di un'entry è quello della lista in cui vive,
    //  non una proprietà dell'app: trascinare un'app nell'altro gruppo la
    //  sposta insieme alla cartella che la contiene.
    private func rebuildModel() {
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
    }

    /// Salva e ridisegna dopo una modifica a ordine/cartelle.
    private func commitModel() {
        LaunchpadStore.shared.save(user: userEntries, system: systemEntries)
        buildPages()
        rebuildPagesUI()
        refreshFolderPanel()
    }

    // — Chiavi e indici delle entries —

    private func entryKey(_ entry: LaunchpadEntry) -> String {
        switch entry {
        case .app(let app): return app.path
        case .folder(let folder): return "folder:" + folder.id.uuidString
        }
    }

    private func entries(in group: EntryGroup) -> [LaunchpadEntry] {
        group == .user ? userEntries : systemEntries
    }

    private func setEntries(_ list: [LaunchpadEntry], in group: EntryGroup) {
        if group == .user { userEntries = list } else { systemEntries = list }
    }

    /// Gruppo di una pagina: il confine è `systemStartIndex`.
    private func group(forPage page: Int) -> EntryGroup? {
        guard page >= 0, page < allPages.count else { return nil }
        return page >= systemStartIndex ? .system : .user
    }

    private func locationOfEntry(key: String) -> (group: EntryGroup, index: Int)? {
        for group in [EntryGroup.user, .system] {
            if let index = entries(in: group).firstIndex(where: { entryKey($0) == key }) {
                return (group, index)
            }
        }
        return nil
    }

    private func folder(withID id: UUID) -> FolderItem? {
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
    private func absoluteIndex(page: Int, item: Int) -> (group: EntryGroup, index: Int)? {
        guard let group = group(forPage: page) else { return nil }
        let startPage = group == .user ? 0 : systemStartIndex
        return (group, min(entries(in: group).count,
                           (page - startPage) * GridMetrics.pageSize + item))
    }

    // — Operazioni sulle cartelle —

    /// Crea una cartella nel gruppo del bersaglio; l'app trascinata lascia
    /// il suo gruppo (anche se è l'altro) e la cartella resta dove sta il
    /// bersaglio del drop.
    private func createFolder(target: AppItem, dragged: AppItem) {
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

    private func addToFolder(_ folderID: UUID, app: AppItem) {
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
    private func removeAppFromFolder(_ folderID: UUID, app: AppItem) {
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

    private func dissolveFolder(_ id: UUID) {
        guard let location = folderLocation(withID: id) else { return }
        var list = entries(in: location.group)
        guard case .folder(let folder) = list[location.index] else { return }
        list.remove(at: location.index)
        list.insert(contentsOf: folder.apps.map { LaunchpadEntry.app($0) },
                    at: min(location.index, list.count))
        setEntries(list, in: location.group)
        commitModel()
    }

    private func renameFolder(_ id: UUID, to newName: String) {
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

    private func removeAppEverywhere(_ path: String) {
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

    private func setupUI(screenRect: NSRect) {
        guard let window = self.window else { return }
        let visible = window.convertFromScreen(window.screen?.visibleFrame ?? screenRect)
        let width = screenRect.width

        let backgroundMode = LaunchpadBackgroundMode.selected
        // Vetro live = finestra trasparente; gli sfondi statici sono opachi.
        window.isOpaque = (backgroundMode != .glass)
        if backgroundMode != .glass { window.backgroundColor = .black }

        let backdrop: NSView
        switch backgroundMode {
        case .glass:
            // Percorso storico, invariato: blur live del desktop.
            let glass = LaunchpadBackgroundView(frame: NSRect(origin: .zero, size: screenRect.size))
            glass.material = .underWindowBackground
            glass.blendingMode = .behindWindow
            glass.state = .active
            // Velo scuro separato: nel glass resta un layer a parte.
            let dim = DimOverlayView(frame: glass.bounds)
            dim.autoresizingMask = [.width, .height]
            dim.wantsLayer = true
            dim.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.18).cgColor
            glass.addSubview(dim)
            glassBackground = glass
            backdrop = glass
        case .wallpaper:
            // Immagine del desktop già sfocata e scurita: un layer opaco.
            if let screen = window.screen ?? NSScreen.main,
               let image = WallpaperBackground.image(for: screen) {
                let view = WallpaperBackdropView(frame: NSRect(origin: .zero, size: screenRect.size))
                view.setImage(image)
                wallpaperBackdrop = view
                backdrop = view
            } else {
                // Wallpaper assente o illeggibile: gradiente, mai il blur live.
                let solid = SolidBackdropView(frame: NSRect(origin: .zero, size: screenRect.size))
                solidBackdrop = solid
                backdrop = solid
            }
        case .solid:
            let solid = SolidBackdropView(frame: NSRect(origin: .zero, size: screenRect.size))
            solidBackdrop = solid
            backdrop = solid
        }
        window.contentView = backdrop
        backgroundView = backdrop

        // Capsula di ricerca: 240 × 32, centrata, 28 pt dal bordo utile.
        let searchW: CGFloat = 240
        let searchH: CGFloat = 32

        let field = NSTextField(frame: .zero)
        field.cell = CenteredTextFieldCell(textCell: "")
        field.delegate = self
        // La cella nuova nasce non editabile: senza questo il campo non
        // accetterebbe il focus (primo responder) né la digitazione.
        field.isEditable = true
        field.isSelectable = true
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.textColor = .white
        field.font = NSFont.systemFont(ofSize: 15)
        field.alignment = .left
        field.cell?.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.cell?.lineBreakMode = .byTruncatingTail
        field.placeholderAttributedString = NSAttributedString(
            string: "Cerca",
            attributes: [.foregroundColor: NSColor.white.withAlphaComponent(0.55),
                         .font: NSFont.systemFont(ofSize: 15)])
        searchField = field

        searchCapsule = SearchCapsuleView(field: field, height: searchH)
        searchCapsule.frame = NSRect(x: (width - searchW) / 2,
                                     y: visible.maxY - 28 - searchH,
                                     width: searchW, height: searchH)
        backgroundView.addSubview(searchCapsule)

        sectionLabel = NSTextField(labelWithString: "")
        sectionLabel.frame = NSRect(x: 0, y: searchCapsule.frame.minY - 24,
                                    width: width, height: 16)
        sectionLabel.alignment = .center
        sectionLabel.font = NSFont.systemFont(ofSize: 12, weight: .regular)
        sectionLabel.textColor = NSColor.white.withAlphaComponent(0.45)
        backgroundView.addSubview(sectionLabel)

        // Pallini 20 pt sopra il bordo inferiore della zona utile (sopra il Dock).
        dotsStackView = NSStackView(frame: NSRect(x: 0, y: visible.minY + 20,
                                                  width: width, height: 8))
        dotsStackView.orientation = .horizontal
        dotsStackView.alignment = .centerY
        dotsStackView.spacing = 14
        backgroundView.addSubview(dotsStackView)

        emptyLabel = NSTextField(labelWithString: "")
        emptyLabel.alignment = .center
        emptyLabel.font = NSFont.systemFont(ofSize: 17, weight: .medium)
        emptyLabel.textColor = NSColor.white.withAlphaComponent(0.7)
        emptyLabel.isHidden = true
        backgroundView.addSubview(emptyLabel)

        let gridTop = sectionLabel.frame.minY - 10
        let gridBottom = dotsStackView.frame.maxY + 22
        pageWidth = width
        pageHeight = max(200, gridTop - gridBottom)
        pageContainerView = NSView(frame: NSRect(x: 0, y: gridBottom,
                                                 width: pageWidth, height: pageHeight))
        pageContainerView.wantsLayer = true
        pageContainerView.layer?.masksToBounds = true
        backgroundView.addSubview(pageContainerView)

        emptyLabel.frame = NSRect(x: 0, y: pageHeight / 2 - 20, width: width, height: 40)

        // Il "nastro" con tutte le pagine affiancate: si sposta solo lui.
        stripView = NSView(frame: NSRect(x: 0, y: 0,
                                         width: pageWidth * CGFloat(max(1, allPages.count)),
                                         height: pageHeight))
        stripView.wantsLayer = true
        pageContainerView.addSubview(stripView)

        leftArrow = ArrowView(pointsLeft: true)
        leftArrow.frame = NSRect(x: 18, y: pageHeight / 2 - 22, width: 44, height: 44)
        leftArrow.onTap = { [weak self] in self?.turnPage(direction: -1) }
        leftArrow.alphaValue = 0
        backgroundView.addSubview(leftArrow)

        rightArrow = ArrowView(pointsLeft: false)
        rightArrow.frame = NSRect(x: pageWidth - 62, y: pageHeight / 2 - 22, width: 44, height: 44)
        rightArrow.onTap = { [weak self] in self?.turnPage(direction: 1) }
        rightArrow.alphaValue = 0
        backgroundView.addSubview(rightArrow)

        rebuildPagesUI()
        animateOpen()
    }

    /// Apertura: si anima SOLO la griglia (dissolvenza + scala 1.04→1, 0.25 s).
    /// Lo sfondo resta fermo: niente blur ricalcolato a ogni fotogramma.
    private func animateOpen() {
        guard let layer = pageContainerView.layer else { return }
        layer.opacity = 1
        layer.transform = CATransform3DIdentity
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1.04
        scale.toValue = 1.0
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.toValue = 1
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.25
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(group, forKey: "launchpadOpen")
    }

    // — Tastiera: frecce navigano la griglia, Invio lancia, Esc chiude a strati —
    private func handleKeyDown(_ event: NSEvent) -> Bool {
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

    private func stopKeyRepeat() {
        keyRepeatTimer?.invalidate()
        keyRepeatTimer = nil
        keyRepeatDirection = 0
    }

    private func pathOf(_ cell: LaunchpadEntry) -> String {
        switch cell {
        case .app(let a): return a.path
        case .folder(let f): return "folder:" + f.id.uuidString
        }
    }

    private func select(_ path: String) {
        let old = selectedPath
        selectedPath = path
        refreshRing(old: old, new: path)
    }

    private func refreshRing(old: String?, new: String?) {
        guard let cv = collectionView else { return }
        for k in [old, new].compactMap({ $0 }) {
            if let ip = indexPath(forCellPath: k, in: cv),
               let cell = cv.item(at: ip) as? AppCell {
                cell.setSelectedRing(k == selectedPath)
            }
        }
    }

    private func indexPath(forCellPath path: String, in cv: NSCollectionView) -> IndexPath? {
        let p = pageIndex(of: cv)
        guard p >= 0, p < allPages.count else { return nil }
        let items = allPages[p]
        guard let i = items.firstIndex(where: { pathOf($0) == path }) else { return nil }
        return IndexPath(item: i, section: 0)
    }

    // ─────────────────────────────────────────────────────────
    //  Nastro di pagine
    // ─────────────────────────────────────────────────────────

    private var maxPageOffset: CGFloat { CGFloat(max(0, allPages.count - 1)) * pageWidth }

    private func applyOffset(_ x: CGFloat) {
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

    private var gridItemSize: NSSize {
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
    private func pageHost(for index: Int) -> PageHostView? {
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
    private func refreshBuiltPages() {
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
    private func prepareNeighbors() {
        guard !neighborWarmupScheduled else { return }
        neighborWarmupScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.neighborWarmupScheduled = false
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

    private func startIconPreload() {
        requestIcons(forPage: currentPage)
        IconStore.shared.request(Array(itemByPath.keys))
    }

    private func iconsDidLoad() {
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

    private func rubberBand(_ x: CGFloat) -> CGFloat {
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
    private func cancelPageAnimation() {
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
    private func snapToPage(_ index: Int, animated: Bool, duration: CFTimeInterval = 0.32) {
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
        let now = ProcessInfo.processInfo.systemUptime
        let rapid = isAnimatingPage || now - lastPageNavTime < 0.4
        lastPageNavTime = now
        snapToPage(currentPage + direction, animated: true,
                   duration: rapid ? 0.18 : 0.28)
    }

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

    private func updateArrowHover(x: CGFloat) {
        let w = window?.frame.width ?? pageWidth
        let showLeft = x <= 92 && currentPage > 0
        let showRight = x >= w - 92 && currentPage < allPages.count - 1
        fade(leftArrow, to: showLeft ? 1 : 0)
        fade(rightArrow, to: showRight ? 1 : 0)
    }

    private func fade(_ v: NSView?, to alpha: CGFloat) {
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

    func cellDidRequestOpenFolder(folder: FolderItem) {
        openFolderPanel(folder)
    }

    private func openFolderPanel(_ folder: FolderItem) {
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

    private func refreshFolderPanel() {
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
    @objc private func rescan() {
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

    // — DataSource / Delegate (ogni pagina ha la sua collection view) —
    private func pageIndex(of cv: NSCollectionView) -> Int {
        (cv as? PageCollectionView)?.pageIndex ?? currentPage
    }

    /// Collection view di pagina sotto il punto (in coordinate finestra).
    private func pageCollectionView(at windowPoint: NSPoint) -> PageCollectionView? {
        guard let root = window?.contentView else { return nil }
        var view: NSView? = root.hitTest(windowPoint)
        while let current = view {
            if let cv = current as? PageCollectionView { return cv }
            view = current.superview
        }
        return nil
    }

    /// Apre l'app o la cartella dopo un click confermato al mouseUp.
    private func activate(_ entry: LaunchpadEntry, cell: AppCell?) {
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

// ─────────────────────────────────────────────────────────────
//  AppDelegate + main
// ─────────────────────────────────────────────────────────────

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var windowController: LaunchpadWindowController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Nessuna dissolvenza: la finestra è subito a schermo. La griglia usa
        // segnaposto e le icone arrivano in background (IconStore).
        windowController = LaunchpadWindowController()
        windowController?.window?.alphaValue = 1.0
        windowController?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        windowController?.focusSearch()
        DispatchQueue.main.async { [weak self] in self?.windowController?.focusSearch() }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let appDelegate = AppDelegate()   // riferimento forte: NSApplication.delegate è weak
app.delegate = appDelegate
app.run()
