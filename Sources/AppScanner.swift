import Cocoa
import CoreImage
import QuartzCore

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
