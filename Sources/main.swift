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
//  - Icone grandi (7×6), hover con riquadro scuro, animazione di lancio
//  - Tastiera completa: frecce + Invio, pallini cliccabili
// ─────────────────────────────────────────────────────────────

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
