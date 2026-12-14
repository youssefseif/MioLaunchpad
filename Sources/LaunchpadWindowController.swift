import Cocoa
import CoreImage
import QuartzCore

/// Gruppo di una pagina/entry: "Le tue app" oppure "App di sistema".
enum EntryGroup {
    case user
    case system
}

// ─────────────────────────────────────────────────────────────
//  Controller principale: proprietà, init, setupUI, animateOpen.
//  Il resto sta nelle estensioni +Model, +Pages, +Scroll, +Keyboard,
//  +Search, +Folders, +Menu, +Grid.
// ─────────────────────────────────────────────────────────────

final class LaunchpadWindowController: NSWindowController, NSTextFieldDelegate,
                                       NSCollectionViewDataSource, NSCollectionViewDelegateFlowLayout,
                                       AppCellDelegate {
    /// Radice dei contenuti (spazio coordinate di menu, pannelli, hit test).
    var backgroundView: NSView!
    /// Solo in modalità "glass": il vecchio NSVisualEffectView.
    private var glassBackground: LaunchpadBackgroundView?
    private var solidBackdrop: SolidBackdropView?
    private var wallpaperBackdrop: WallpaperBackdropView?
    var pageContainerView: NSView!
    var stripView: NSView!
    var dotsStackView: NSStackView!
    var sectionLabel: NSTextField!
    var emptyLabel: NSTextField!
    var leftArrow: ArrowView!
    var rightArrow: ArrowView!
    var searchField: NSTextField!
    private var searchCapsule: SearchCapsuleView!

    var currentPage = 0
    var allPages: [[LaunchpadEntry]] = [[]]
    var originalPages: [[LaunchpadEntry]] = [[]]
    var systemStartIndex = 0
    var isSearching = false
    var jiggling = false
    var isJiggling: Bool { jiggling }
    var selectedPath: String?
    var itemByPath: [String: AppItem] = [:]
    /// Larghezza del titolo più lungo fra le voci visibili (riquadro hover).
    var hoverTitleWidth: CGFloat = 0
    var userEntries: [LaunchpadEntry] = []
    var systemEntries: [LaunchpadEntry] = []
    var folderPanel: FolderPanelController?
    var dropTargetKey: String?
    var isDragging = false
    /// Vero durante l'animazione di apertura (0,25 s): pagine vicine e icone
    /// aspettano, così il main resta libero per i fotogrammi.
    var isOpening = false
    private var pendingClickPoint: NSPoint?
    private var pendingClickIndex: IndexPath?
    private var pendingClickCV: PageCollectionView?

    // — Motore di paginazione —
    // Le pagine sono costruite UNA volta e affiancate in un "nastro": durante
    // lo swipe si sposta solo il frame del nastro, senza ricreare collection
    // view né celle. È questo che rende lo scorrimento fluido.
    var pagesByIndex: [Int: PageHostView] = [:]
    var pageCacheDirty = true
    var neighborWarmupScheduled = false
    var pageWidth: CGFloat = 1
    var pageHeight: CGFloat = 1
    var pageOffset: CGFloat = 0
    var isAnimatingPage = false
    var pageAnimationToken = 0
    var lastPageNavTime: TimeInterval = 0
    var gestureActive = false
    var gestureStartOffset: CGFloat = 0
    var gestureDx: CGFloat = 0
    var gestureLastDx: CGFloat = 0
    var lastDiscreteScroll: TimeInterval = 0
    var gestureTimer: Timer?
    var keyRepeatTimer: Timer?
    var keyRepeatDirection = 0
    var lastKeyRepeatEvent: TimeInterval = 0


    /// Collection view della pagina corrente (selezione, popover, cestino...)
    var collectionView: PageCollectionView? {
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
        // Le icone partono subito, prima di costruire la finestra: il tempo
        // di caricarle in background si sovrappone al resto dell'avvio.
        startIconPreload()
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
            let dim = StaticBackdropView(frame: glass.bounds)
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
        guard let layer = pageContainerView.layer, !isOpening else { return }
        isOpening = true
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
        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self else { return }
            self.isOpening = false
            self.prepareNeighbors()
            self.iconsDidLoad()
        }
        layer.add(group, forKey: "launchpadOpen")
        CATransaction.commit()
    }
}
