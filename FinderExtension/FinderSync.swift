import AppKit
import FinderSync

@objc(SpotlightFinderSync)
final class SpotlightFinderSync: FIFinderSync {
    private var configuration = FinderConfiguration()
    private var receivedAt = Date.distantPast
    private var actions: [Int: FinderAction] = [:]
    private var nextTag = 0

    override init() {
        super.init()
        FIFinderSyncController.default().directoryURLs = []
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(settingsChanged(_:)), name: FinderChannel.settings, object: nil)
        DistributedNotificationCenter.default().postNotificationName(FinderChannel.request, object: nil, userInfo: nil, deliverImmediately: true)
    }

    @objc private func settingsChanged(_ notification: Notification) {
        guard let value = FinderChannel.decode(FinderConfiguration.self, from: notification.object) else { return }
        configuration = value
        receivedAt = Date()
        // No filesystem traversal or badges. Finder supplies the context on demand.
        FIFinderSyncController.default().directoryURLs = value.hasActions ? [URL(fileURLWithPath: "/", isDirectory: true)] : []
    }

    override func menu(for menuKind: FIMenuKind) -> NSMenu? {
        guard configuration.hasActions, Date().timeIntervalSince(receivedAt) < 15 else { return nil }
        let controller = FIFinderSyncController.default()
        let candidate: URL?
        switch menuKind {
        case .contextualMenuForContainer:
            candidate = controller.targetedURL()
        case .contextualMenuForItems:
            let selected = controller.selectedItemURLs() ?? []
            guard selected.count == 1 else { return nil }
            candidate = selected.first
        case .contextualMenuForSidebar:
            candidate = controller.targetedURL()
        default:
            return nil
        }
        guard let candidate, candidate.isFileURL,
              let directory = FinderFiles.directory(candidate.path) else { return nil }
        actions.removeAll()
        let menu = NSMenu(title: "Spotlight Plus")
        if configuration.newFile {
            add(configuration.createInline ? "Neue Datei" : "Neue Datei …", to: menu, action: FinderAction(kind: .newFile, directory: directory.path))
        }
        if configuration.openFolder && !configuration.applications.isEmpty {
            let parent = NSMenuItem(title: "Ordner öffnen in", action: #selector(openFolderMenu(_:)), keyEquivalent: "")
            parent.target = self
            parent.isEnabled = true
            let submenu = NSMenu(title: parent.title)
            for application in configuration.applications {
                add(application.name, to: submenu, action: FinderAction(kind: .openFolder, directory: directory.path, applicationPath: application.path), image: menuIcon(for: application.path))
            }
            parent.submenu = submenu
            menu.addItem(parent)
        }
        return menu
    }

    private func menuIcon(for path: String) -> NSImage? {
        let source = NSWorkspace.shared.icon(forFile: path)
        // Resolve the full-size system artwork first: some apps supply different,
        // older artwork for small sizes. Then downsample for the Retina menu.
        // Concrete pixels also survive Finder's cross-process menu copying.
        guard let artwork = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 256, pixelsHigh: 256,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                             isPlanar: false, colorSpaceName: .deviceRGB,
                                             bytesPerRow: 0, bitsPerPixel: 0),
              let artworkContext = NSGraphicsContext(bitmapImageRep: artwork),
              let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 32, pixelsHigh: 32,
                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                            isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = artworkContext
        source.draw(in: NSRect(x: 0, y: 0, width: 256, height: 256), from: .zero,
                    operation: .copy, fraction: 1)
        NSGraphicsContext.current = context
        context.imageInterpolation = .high
        artwork.draw(in: NSRect(x: 0, y: 0, width: 32, height: 32))
        NSGraphicsContext.restoreGraphicsState()
        bitmap.size = NSSize(width: 16, height: 16)
        let image = NSImage(size: bitmap.size)
        image.addRepresentation(bitmap)
        return image
    }

    private func add(_ title: String, to menu: NSMenu, action: FinderAction, image: NSImage? = nil) {
        let item = NSMenuItem(title: title, action: #selector(performAction(_:)), keyEquivalent: "")
        item.image = image
        item.target = self
        // Capture the clicked directory, not a later Finder selection.
        // Finder copies menu items across processes and preserves tags, not representedObject.
        nextTag += 1
        item.tag = nextTag
        actions[item.tag] = action
        menu.addItem(item)
    }

    // Finder may dispatch a click on the submenu heading itself. Handle it silently;
    // only a concrete application item is allowed to send an open-folder request.
    @objc private func openFolderMenu(_ sender: NSMenuItem) { }

    @objc private func performAction(_ sender: NSMenuItem) {
        guard let action = actions[sender.tag],
              configuration.allows(action) else { return }
        FinderChannel.post(FinderChannel.action, value: action)
    }
}
