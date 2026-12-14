import Cocoa
import CoreImage
import ImageIO
import QuartzCore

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

    /// Versione del formato del file su disco. Sta nel nome del file: se il
    /// formato cambia, i file vecchi non vengono letti e si cancellano al
    /// primo avvio. Raggio di sfocatura, velo e tinta sono nella chiave,
    /// quindi ritoccarli basta a rifare l'immagine.
    private static let diskFormat = 2

    /// Cache su disco: la copia sfocata sta in ~/Library/Caches, che non è una
    /// cartella protetta. Il file del wallpaper si rilegge solo quando la
    /// chiave cambia, quindi il permesso su Downloads serve una volta sola.
    private static var diskDirectory: URL? {
        let fm = FileManager.default
        guard let base = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let dir = base.appendingPathComponent("com.aristotle.miolaunchpad", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private static func diskKeyURL(_ displayID: CGDirectDisplayID) -> URL? {
        diskDirectory?.appendingPathComponent("wallpaper-v\(diskFormat)-\(displayID).key")
    }

    private static func diskImageURL(_ displayID: CGDirectDisplayID) -> URL? {
        diskDirectory?.appendingPathComponent("wallpaper-v\(diskFormat)-\(displayID).png")
    }

    private static var prunedOldFiles = false

    /// Toglie dalla cache i file che non sono la coppia attuale di questa
    /// versione: nomi di versioni precedenti e formati vecchi. Una volta sola
    /// per avvio.
    private static func pruneOldFiles(keep displayID: CGDirectDisplayID) {
        guard !prunedOldFiles, let dir = diskDirectory,
              let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path)
        else { return }
        prunedOldFiles = true
        for name in names where name.hasPrefix("wallpaper-") {
            // Le altre versioni di questa versione restano: sono di altri display.
            if name.hasPrefix("wallpaper-v\(diskFormat)-") { continue }
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }

    /// Immagine salvata da un avvio precedente, se la chiave coincide.
    private static func cachedOnDisk(displayID: CGDirectDisplayID, key: String) -> CGImage? {
        guard let keyURL = diskKeyURL(displayID),
              let imageURL = diskImageURL(displayID),
              let stored = try? String(contentsOf: keyURL, encoding: .utf8),
              stored == key,
              let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        return image
    }

    /// Scrive prima il PNG e poi la chiave: se il salvataggio si interrompe la
    /// chiave non c'è e al prossimo avvio si rifà il render.
    private static func storeOnDisk(_ image: CGImage?, displayID: CGDirectDisplayID, key: String) {
        guard let image,
              let keyURL = diskKeyURL(displayID),
              let imageURL = diskImageURL(displayID),
              let dest = CGImageDestinationCreateWithURL(imageURL as CFURL, "public.png" as CFString, 1, nil)
        else { return }
        CGImageDestinationAddImage(dest, image, nil)
        guard CGImageDestinationFinalize(dest) else { return }
        try? key.write(to: keyURL, atomically: true, encoding: .utf8)
    }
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
        pruneOldFiles(keep: displayID)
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
        let key = "v\(diskFormat)|\(blurPoints)|\(dimAlpha)|\(tintAlpha)"
            + "|\(url?.path ?? "-")|\(modified)|\(Int(pixelSize.width))x\(Int(pixelSize.height))"
            + "|\(scaling)|\(clipping)|\(fillColor)"

        if let cached = cache[displayID], cached.key == key { return cached.image }
        if let onDisk = cachedOnDisk(displayID: displayID, key: key) {
            cache[displayID] = Cached(key: key, image: onDisk)
            return onDisk
        }
        let image = url.flatMap {
            render(url: $0, pointsSize: screen.frame.size, pixelSize: pixelSize,
                   scaling: scaling, clipping: clipping, fillColor: fillColor)
        }
        cache[displayID] = Cached(key: key, image: image)
        storeOnDisk(image, displayID: displayID, key: key)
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
