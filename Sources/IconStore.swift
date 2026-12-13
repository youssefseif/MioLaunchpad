import Cocoa
import CoreImage
import QuartzCore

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
