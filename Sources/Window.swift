import Cocoa
import CoreImage
import QuartzCore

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
