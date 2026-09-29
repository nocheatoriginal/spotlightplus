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
            add("Neue Datei …", to: menu, action: FinderAction(kind: .newFile, directory: directory.path))
        }
        if configuration.openFolder && !configuration.applications.isEmpty {
            let parent = NSMenuItem(title: "Ordner öffnen in", action: #selector(openFolderMenu(_:)), keyEquivalent: "")
            parent.target = self
            parent.isEnabled = true
            let submenu = NSMenu(title: parent.title)
            for application in configuration.applications {
                add(application.name, to: submenu, action: FinderAction(kind: .openFolder, directory: directory.path, applicationPath: application.path))
            }
            parent.submenu = submenu
            menu.addItem(parent)
        }
        return menu
    }

    private func add(_ title: String, to menu: NSMenu, action: FinderAction) {
        let item = NSMenuItem(title: title, action: #selector(performAction(_:)), keyEquivalent: "")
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
