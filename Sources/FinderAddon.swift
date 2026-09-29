import AppKit
import SwiftUI
import FinderSync

final class FinderAddon: ObservableObject {
    @Published var configuration: FinderConfiguration { didSet { saveAndPublish() } }
    @Published private(set) var lastCreatedFile: URL? = nil
    @Published var extensionEnabled = FIFinderSyncController.isExtensionEnabled
    private var timer: Timer?
    private var showingDialog = false

    init() {
        if let data = UserDefaults.standard.data(forKey: "finderAddon"),
           let stored = try? JSONDecoder().decode(FinderConfiguration.self, from: data) {
            configuration = stored
        } else {
            var initial = FinderConfiguration()
            initial.applications = ["com.mitchellh.ghostty", "com.microsoft.VSCode"].compactMap {
                guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) else { return nil }
                return Self.application(url)
            }
            configuration = initial
        }
        // Remove the persisted path from earlier builds; this is now session-only state.
        UserDefaults.standard.removeObject(forKey: "finderLastCreatedFile")
    }

    func revealLastCreatedFile() {
        guard let url = lastCreatedFile else { return }
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            lastCreatedFile = nil
            showError("Die zuletzt erstellte Datei wurde verschoben oder gelöscht.")
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    func start() {
        let center = DistributedNotificationCenter.default()
        center.addObserver(self, selector: #selector(publish), name: FinderChannel.request, object: nil)
        center.addObserver(self, selector: #selector(receiveAction(_:)), name: FinderChannel.action, object: nil)
        publish()
        // Renew the menu lease; an abruptly terminated app cannot leave working-looking entries.
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            self?.extensionEnabled = FIFinderSyncController.isExtensionEnabled
            self?.publish()
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stop() {
        timer?.invalidate()
        DistributedNotificationCenter.default().removeObserver(self)
        FinderChannel.post(FinderChannel.settings, value: FinderConfiguration())
    }

    private func saveAndPublish() {
        if let data = try? JSONEncoder().encode(configuration) {
            UserDefaults.standard.set(data, forKey: "finderAddon")
        }
        publish()
    }

    @objc private func publish() {
        FinderChannel.post(FinderChannel.settings, value: configuration)
    }

    static func application(_ url: URL) -> FinderApplication {
        FinderApplication(path: url.path, name: FileManager.default.displayName(atPath: url.path).replacingOccurrences(of: ".app", with: ""))
    }

    func addApplication() {
        let picker = NSOpenPanel()
        picker.title = "Apps zum Öffnen von Ordnern auswählen"
        picker.message = "Die App muss Ordner öffnen können, z. B. Ghostty oder Visual Studio Code."
        picker.directoryURL = URL(fileURLWithPath: "/Applications")
        picker.allowedContentTypes = [.applicationBundle]
        picker.allowsMultipleSelection = true
        guard picker.runModal() == .OK else { return }
        for url in picker.urls where !configuration.applications.contains(where: { $0.path == url.path }) {
            configuration.applications.append(Self.application(url))
        }
    }

    @objc private func receiveAction(_ notification: Notification) {
        guard let action = FinderChannel.decode(FinderAction.self, from: notification.object),
              configuration.allows(action), !showingDialog else { return }
        guard let directory = FinderFiles.directory(action.directory) else {
            showError("Dieser Ordner ist nicht mehr verfügbar.")
            return
        }
        switch action.kind {
        case .newFile:
            createFile(in: directory)
        case .openFolder:
            guard let path = action.applicationPath, FileManager.default.fileExists(atPath: path) else {
                showError("Die App wurde verschoben oder gelöscht. Bitte füge sie in den Finder-Einstellungen erneut hinzu.")
                return
            }
            // Native directory-open events also tell Ghostty to start its shell in this folder.
            // No shell interpolation, CLI installation or Automation permission is needed.
            let options = NSWorkspace.OpenConfiguration()
            options.activates = true
            NSWorkspace.shared.open([directory], withApplicationAt: URL(fileURLWithPath: path), configuration: options) { [weak self] _, error in
                if let error { DispatchQueue.main.async { self?.showError(error.localizedDescription) } }
            }
        }
    }

    private func createFile(in directory: URL) {
        showingDialog = true
        defer { showingDialog = false }
        let previousApp = NSWorkspace.shared.frontmostApplication
        let dialog = NewFileDialog { [weak self] name in
            guard let self, self.configuration.enabled && self.configuration.newFile else {
                return "„Neue Datei“ ist inzwischen deaktiviert."
            }
            guard FinderFiles.validateName(name) else {
                return "Bitte einen gültigen Namen ohne / oder : eingeben."
            }
            do {
                self.lastCreatedFile = try FinderFiles.create(name: name, in: directory)
                return nil
            } catch {
                return error.localizedDescription
            }
        }
        dialog.run()
        // Return focus without opening a Finder window or changing its selection.
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == ProcessInfo.processInfo.processIdentifier {
            previousApp?.activate(options: [])
        }
    }

    private func showError(_ message: String) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Finder-Add-on"
        alert.informativeText = message
        alert.runModal()
    }
}

// A small filename prompt instead of NSAlert's large icon and explanatory layout.
final class NewFileDialog: NSObject, NSWindowDelegate {
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 136),
                                styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let field = NSTextField(string: "")
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let stack = NSStackView()
    private let submit: (String) -> String?

    init(submit: @escaping (String) -> String?) {
        self.submit = submit
        super.init()
        panel.title = "Neue Datei"
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        field.placeholderString = "Untitled.txt"
        field.setAccessibilityLabel("Dateiname mit Endung")
        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.textColor = .systemRed
        errorLabel.preferredMaxLayoutWidth = 320
        errorLabel.maximumNumberOfLines = 3
        errorLabel.isHidden = true
        let cancel = NSButton(title: "Abbrechen", target: self, action: #selector(cancel))
        cancel.bezelStyle = .rounded
        cancel.keyEquivalent = "\u{1b}"
        let create = NSButton(title: "Erstellen", target: self, action: #selector(create))
        create.bezelStyle = .rounded
        create.keyEquivalent = "\r"
        let buttons = NSStackView(views: [NSView(), cancel, create])
        buttons.orientation = .horizontal
        buttons.spacing = 8
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 12
        stack.detachesHiddenViews = true
        for view in [field, errorLabel, buttons] {
            stack.addArrangedSubview(view)
            view.widthAnchor.constraint(equalToConstant: 320).isActive = true
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        panel.contentView!.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: panel.contentView!.leadingAnchor, constant: 20),
            stack.topAnchor.constraint(equalTo: panel.contentView!.topAnchor, constant: 16)
        ])
        panel.initialFirstResponder = field
        panel.defaultButtonCell = create.cell as? NSButtonCell
        resizeToFit()
        panel.center()
    }

    private func resizeToFit() {
        stack.layoutSubtreeIfNeeded()
        panel.setContentSize(NSSize(width: 360, height: stack.fittingSize.height + 32))
    }

    func run() {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        field.selectText(nil)
        NSApp.runModal(for: panel)
        panel.orderOut(nil)
    }

    @objc private func create() {
        if let error = submit(field.stringValue) {
            errorLabel.stringValue = error
            errorLabel.toolTip = error
            errorLabel.isHidden = false
            resizeToFit()
        } else {
            NSApp.stopModal()
        }
    }

    @objc private func cancel() { NSApp.stopModal() }
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        cancel()
        return false
    }
}

struct FinderAddonView: View {
    @ObservedObject var addon: FinderAddon
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Finder-Add-on").font(.title2.bold())
                Text("Kleine Helfer direkt im Kontextmenü deiner Ordner.").foregroundStyle(.secondary)
            }
            Toggle("Finder-Add-on aktivieren", isOn: $addon.configuration.enabled).font(.headline)
            GroupBox {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: addon.extensionEnabled ? "checkmark.circle.fill" : "puzzlepiece.extension")
                        .foregroundStyle(addon.extensionEnabled ? .green : .orange)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(addon.extensionEnabled ? "Finder-Erweiterung freigegeben" : "Einmalig in macOS freigeben").font(.headline)
                        Text("Aktiviere „Spotlight Plus Finder“ in den Finder-Erweiterungen. Spotlight Plus muss für die Aktionen laufen.")
                            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        Button("Finder-Erweiterungen öffnen …") { FIFinderSyncController.showExtensionManagementInterface() }
                    }
                    Spacer(minLength: 0)
                }.padding(8)
            }
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Toggle("Neue Datei …", isOn: $addon.configuration.newFile)
                    Spacer()
                    Button("Zuletzt erstellt anzeigen") { addon.revealLastCreatedFile() }
                        .disabled(addon.lastCreatedFile == nil)
                        .help(addon.lastCreatedFile?.path ?? "Erstelle zuerst eine Datei über das Finder-Kontextmenü.")
                }
                Divider()
                Toggle("Ordner öffnen in", isOn: $addon.configuration.openFolder)
                HStack {
                    Text("Apps für Ordner").font(.headline)
                    Spacer()
                    Button("App hinzufügen …") { addon.addApplication() }
                }.disabled(!addon.configuration.openFolder)
                List {
                    if addon.configuration.applications.isEmpty {
                        Text("Füge Ghostty, Visual Studio Code oder eine andere App hinzu, die Ordner öffnen kann.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(addon.configuration.applications) { application in
                        HStack {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: application.path)).resizable().frame(width: 24, height: 24)
                            Text(application.name)
                            if !FileManager.default.fileExists(atPath: application.path) {
                                Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help("App nicht mehr vorhanden. Bitte erneut hinzufügen.")
                            }
                            Spacer()
                            Button {
                                addon.configuration.applications.removeAll { $0.id == application.id }
                            } label: { Image(systemName: "minus.circle") }.help("Entfernen")
                        }
                    }
                }.listStyle(.inset).frame(height: 105).disabled(!addon.configuration.openFolder)
            }.disabled(!addon.configuration.enabled)
            Spacer(minLength: 0)
        }.padding(24)
    }
}
