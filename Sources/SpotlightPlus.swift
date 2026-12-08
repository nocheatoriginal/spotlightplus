import AppKit
import SwiftUI
import ApplicationServices
import Combine

struct Favorite: Codable, Identifiable, Equatable {
    var id: String { path }
    let path: String
    var name: String { FileManager.default.displayName(atPath: path).replacingOccurrences(of: ".app", with: "") }
}

enum ShortcutPolicy {
    static let codes: [Int64] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    static func index(code: Int64, flags: CGEventFlags, count: Int, visible: Bool) -> Int? {
        let modifiers = flags.intersection([.maskCommand, .maskShift, .maskControl, .maskAlternate])
        guard visible, modifiers == .maskCommand, let index = codes.firstIndex(of: code), index < count else { return nil }
        return index
    }
}

final class Favorites: ObservableObject {
    @Published var items: [Favorite] = [] { didSet { save() } }
    @Published var error: String?
    init() {
        if let data = UserDefaults.standard.data(forKey: "favorites"),
           let stored = try? JSONDecoder().decode([Favorite].self, from: data) {
            items = Array(stored.prefix(9))
        }
    }
    private func save() {
        if let data = try? JSONEncoder().encode(items) { UserDefaults.standard.set(data, forKey: "favorites") }
    }
    func add() {
        let picker = NSOpenPanel()
        picker.title = "Apps zu deinen Favoriten hinzufügen"
        picker.directoryURL = URL(fileURLWithPath: "/Applications")
        picker.allowedContentTypes = [.applicationBundle]
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        guard picker.runModal() == .OK else { return }
        for url in picker.urls where !items.contains(where: { $0.path == url.path }) {
            guard items.count < 9 else { error = "Es sind maximal neun Favoriten möglich."; break }
            items.append(Favorite(path: url.path))
        }
    }
    func move(_ index: Int, by delta: Int) {
        let destination = index + delta
        guard items.indices.contains(index), items.indices.contains(destination) else { return }
        items.swapAt(index, destination)
    }
}

enum PanelStyle: String, CaseIterable, Identifiable {
    case original, macOS
    static let defaultsKey = "panelStyle"
    var id: String { rawValue }
    var title: String { self == .original ? "Original" : "macOS" }
    var cornerRadius: CGFloat { self == .original ? 24 : 26 }
    static func stored(in defaults: UserDefaults = .standard) -> PanelStyle {
        defaults.string(forKey: defaultsKey).flatMap(PanelStyle.init(rawValue:)) ?? .original
    }
}

final class PanelAppearance: ObservableObject {
    @Published var style: PanelStyle { didSet { UserDefaults.standard.set(style.rawValue, forKey: PanelStyle.defaultsKey) } }
    init() { style = .stored() }
}

// Icon lookups hit Launch Services; resolve each app once instead of on every SwiftUI render.
enum IconCache {
    private static var images: [String: NSImage] = [:]
    static func icon(for path: String) -> NSImage {
        if let cached = images[path] { return cached }
        let image = NSWorkspace.shared.icon(forFile: path)
        image.size = NSSize(width: 64, height: 64)
        images[path] = image
        return image
    }
}

struct SpotlightWindow: Equatable {
    let id: CGWindowID
    let pid: pid_t
    let rect: CGRect // Accessibility uses a top-left origin.
    var alpha: Double = 1
}

// Spotlight keeps its window and only fades its alpha (measured on macOS 26/27: 0 → 1 in 1–3
// frames, 1 → 0 within ~80 ms, 60 Hz). The bar copies that alpha; hysteresis ignores the
// tiny residual alpha Spotlight leaves after closing.
struct FadeFollower {
    static let showThreshold = 0.05
    static let hideThreshold = 0.02
    private(set) var shown = false
    mutating func update(alpha: Double?) -> Double? {
        guard let alpha else { shown = false; return nil }
        shown = alpha >= (shown ? Self.hideThreshold : Self.showThreshold)
        return shown ? min(1, alpha) : nil
    }
}

enum SpotlightHost: String, CaseIterable {
    case classic = "com.apple.Spotlight"
    case siriAI = "com.apple.campo"

    // Includes fully transparent windows when minimumAlpha is 0, so a closed panel stays tracked.
    // The most opaque candidate wins; the current window wins ties.
    func window(in entries: [[String: Any]], pid: pid_t, preferredID: CGWindowID? = nil, minimumAlpha: Double = 0.01) -> SpotlightWindow? {
        var best: SpotlightWindow?
        for info in entries {
            guard (info[kCGWindowIsOnscreen as String] as? Bool) == true,
                  (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  let id = info[kCGWindowNumber as String] as? CGWindowID,
                  (info[kCGWindowAlpha as String] as? Double ?? 1) >= minimumAlpha,
                  let bounds = info[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width > 250, rect.height > 35 else { continue }
            // Campo uses layer 23 for its search panel and layer 0 for conversation windows.
            if self == .siriAI && (info[kCGWindowLayer as String] as? Int) != 23 {
                continue
            }
            let window = SpotlightWindow(id: id, pid: pid, rect: rect, alpha: info[kCGWindowAlpha as String] as? Double ?? 1)
            if let current = best, window.alpha < current.alpha || (window.alpha == current.alpha && current.id == preferredID) { continue }
            best = window
        }
        return best
    }
}

struct DismissalGate {
    private var id: CGWindowID?
    private var until: TimeInterval = 0
    mutating func dismiss(_ id: CGWindowID?, now: TimeInterval) {
        self.id = id
        until = now + 0.35
    }
    mutating func filter(_ window: SpotlightWindow?, now: TimeInterval) -> SpotlightWindow? {
        guard let window else { id = nil; return nil }
        if now >= until { id = nil }
        return window.id == id ? nil : window
    }
}

final class SpotlightBridge: ObservableObject {
    @Published var permitted = AXIsProcessTrusted()
    @Published var listening = false
    @Published var status = "Freigabe wird geprüft …"
    @Published var placementNote = ""
    var changed: ((SpotlightWindow?) -> Void)?
    var launch: ((Int) -> Void)?
    var favoriteCount: () -> Int = { 0 }
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var timer: Timer?
    private var swallowed = Set<Int64>()
    static let syntheticTag: Int64 = 0x53504C5553

    private var current: SpotlightWindow?
    private var trackedID: CGWindowID?
    private var dismissal = DismissalGate()
    private var follower = FadeFollower()
    private var fastUntil: TimeInterval = 0
    private var fastMode = false
    private var spotlightHost: (kind: SpotlightHost, pid: pid_t)?
    private var lastPermissionCheck = Date.distantPast
    private var observer: AXObserver?
    private var observedPID: pid_t?
    private var workspaceTokens: [NSObjectProtocol] = []

    // Observe lifecycle changes, but retain a polling fallback for unsupported AX notifications.
    private func observeSpotlight(_ pid: pid_t?) {
        guard observedPID != pid else { return }
        if let observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        observer = nil
        observedPID = nil
        guard let pid else { return }
        var newObserver: AXObserver?
        guard AXObserverCreate(pid, { _, _, notification, context in
            guard let context else { return }
            let bridge = Unmanaged<SpotlightBridge>.fromOpaque(context).takeUnretainedValue()
            bridge.boost()
        }, &newObserver) == .success, let newObserver else { return }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, 0.02)
        for name in [kAXApplicationShownNotification, kAXApplicationHiddenNotification,
                     kAXApplicationActivatedNotification, kAXFocusedWindowChangedNotification,
                     kAXWindowCreatedNotification] {
            _ = AXObserverAddNotification(newObserver, application, name as CFString, Unmanaged.passUnretained(self).toOpaque())
        }
        observer = newObserver
        observedPID = pid
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .commonModes)
    }
    // One window-list query costs ~0.13 ms. Sample every 8 ms while Spotlight is open or about
    // to open, otherwise at 10 Hz so an idle menu bar app stays cheap.
    static let fastInterval: TimeInterval = 1.0 / 120
    static let idleInterval: TimeInterval = 0.1
    private func schedule(fast: Bool) {
        guard timer == nil || fast != fastMode else { return }
        fastMode = fast
        timer?.invalidate()
        let timer = Timer(timeInterval: fast ? Self.fastInterval : Self.idleInterval, repeats: true) { [weak self] _ in self?.refresh() }
        timer.tolerance = fast ? 0.001 : 0.02
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }
    // A trigger (⌘Space, Escape, click, app switch) may start a Spotlight fade: follow it frame by frame.
    func boost(for duration: TimeInterval = 1.0) {
        fastUntil = max(fastUntil, ProcessInfo.processInfo.systemUptime + duration)
        schedule(fast: true)
        refresh()
    }

    func start() {
        refresh()
        schedule(fast: false)
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didLaunchApplicationNotification] {
            workspaceTokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let self else { return }
                if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                   let bundleID = app.bundleIdentifier, SpotlightHost(rawValue: bundleID) != nil {
                    self.lastPermissionCheck = .distantPast
                }
                self.boost(for: 0.5)
            })
        }
    }
    func requestPermission() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        lastPermissionCheck = .distantPast
    }
    func refresh() {
        if Date().timeIntervalSince(lastPermissionCheck) > 1 {
            lastPermissionCheck = Date()
            let trusted = AXIsProcessTrusted()
            if permitted != trusted { permitted = trusted }
            spotlightHost = SpotlightHost.allCases.lazy.compactMap { host in
                NSRunningApplication.runningApplications(withBundleIdentifier: host.rawValue).first
                    .map { (kind: host, pid: $0.processIdentifier) }
            }.first
            if permitted && tap == nil { installTap() }
            observeSpotlight(permitted ? spotlightHost?.pid : nil)
            if !permitted, let tap {
                CFMachPortInvalidate(tap)
                if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
                self.tap = nil
                self.source = nil
                listening = false
            }
        }
        guard permitted && listening, let host = spotlightHost else {
            publish(nil)
            schedule(fast: false)
            if !permitted {
                setStatus("macOS hat dieser App-Version noch keine Bedienungshilfen-Freigabe erteilt.")
            } else if !listening {
                setStatus("Freigabe erkannt, aber Tastaturzugriff blockiert. Bitte die App neu starten.")
            } else {
                setStatus("Spotlight-Prozess nicht gefunden. Öffne Spotlight mit ⌘Leertaste.")
            }
            return
        }
        let sample = Self.scan(host: host.kind, pid: host.pid, preferredID: trackedID)
        trackedID = sample?.id
        publish(sample)
        schedule(fast: current != nil || ProcessInfo.processInfo.systemUptime < fastUntil)
        setStatus(current == nil ? "Freigabe aktiv. Warte auf ein sichtbares Spotlight-Fenster." : "Spotlight erkannt · Favoritenleiste aktiv")
    }
    private func setStatus(_ text: String) {
        if status != text { status = text }
    }
    private func publish(_ window: SpotlightWindow?) {
        let filtered = dismissal.filter(window, now: ProcessInfo.processInfo.systemUptime)
        let next = follower.update(alpha: filtered?.alpha) == nil ? nil : filtered
        let wasVisible = current != nil
        current = next
        if next != nil || wasVisible { changed?(next) }
    }
    // Called before launching: the bar leaves at once and cannot return during Spotlight's fade.
    func dismiss() {
        dismissal.dismiss(current?.id, now: ProcessInfo.processInfo.systemUptime)
        current = nil
        _ = follower.update(alpha: nil)
        changed?(nil)
    }
    // Sampled every 8 ms while visible, so this is current without a query inside the event tap.
    func visibleWindow() -> SpotlightWindow? { current }
    private static func scan(host: SpotlightHost, pid: pid_t, preferredID: CGWindowID?) -> SpotlightWindow? {
        // WindowServer geometry and alpha are sufficient; no blocking cross-process AX calls.
        guard let entries = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        return host.window(in: entries, pid: pid, preferredID: preferredID, minimumAlpha: 0)
    }
    private func installTap() {
        let mask = [CGEventType.keyDown, .keyUp, .leftMouseDown, .rightMouseDown].reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                               eventsOfInterest: mask, callback: { _, type, event, context in
            guard let context else { return Unmanaged.passUnretained(event) }
            let bridge = Unmanaged<SpotlightBridge>.fromOpaque(context).takeUnretainedValue()
            return bridge.handle(type, event)
        }, userInfo: Unmanaged.passUnretained(self).toOpaque())
        guard let tap else { listening = false; return }
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        listening = true
    }
    private func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            swallowed.removeAll()
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticTag { return Unmanaged.passUnretained(event) }
        if type == .leftMouseDown || type == .rightMouseDown {
            // Clicks outside close Spotlight; clicks in the menu bar may open it.
            if current != nil || event.location.y < 40 { boost() }
            return Unmanaged.passUnretained(event)
        }
        let code = event.getIntegerValueField(.keyboardEventKeycode)
        if type == .keyDown, code == 49, event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]) == .maskCommand,
           event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
            // ⌘Space toggles Spotlight; its own fade decides when the bar appears or leaves.
            boost()
        } else if type == .keyDown, current != nil, code == 53 || code == 36 || code == 76 {
            // Escape can clear the query without closing Spotlight; follow the window, don't guess.
            boost()
        }
        if type == .keyUp, swallowed.remove(code) != nil { return nil }
        if type == .keyDown, swallowed.contains(code) { return nil }
        guard type == .keyDown,
              let index = ShortcutPolicy.index(code: code, flags: event.flags, count: favoriteCount(), visible: true),
              visibleWindow() != nil else { return Unmanaged.passUnretained(event) }
        swallowed.insert(code)
        DispatchQueue.main.async { [weak self] in self?.launch?(index) }
        return nil
    }
    func send(_ code: CGKeyCode, flags: CGEventFlags, to pid: pid_t) {
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
            event.flags = flags
            event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticTag)
            event.postToPid(pid)
        }
    }
    func category(_ index: Int) {
        guard let window = visibleWindow() else { return }
        send(CGKeyCode(ShortcutPolicy.codes[index]), flags: .maskCommand, to: window.pid)
    }
}

enum PanelPlacement {
    static let height: CGFloat = 148
    static let minimumWidth: CGFloat = 480
    static let appWidth: CGFloat = 80
    static let appSpacing: CGFloat = 8
    static func frame(available: CGRect, favoriteCount: Int) -> CGRect {
        let count = CGFloat(min(9, max(0, favoriteCount)))
        let desired = max(minimumWidth, 40 + count * appWidth + max(0, count - 1) * appSpacing)
        let width = min(desired, available.width - 32)
        return CGRect(x: available.midX - width / 2,
                      y: available.maxY - height - 10, width: width, height: height)
    }
}

// Immediate hover and press feedback; no implicit animations that delay the visible response.
struct PanelButtonStyle: ButtonStyle {
    var cornerRadius: CGFloat = 10
    var resting: Double = 0
    func makeBody(configuration: Configuration) -> some View { PanelButtonBody(configuration: configuration, cornerRadius: cornerRadius, resting: resting) }
    private struct PanelButtonBody: View {
        let configuration: Configuration
        let cornerRadius: CGFloat
        let resting: Double
        @State private var hovering = false
        var body: some View {
            configuration.label
                .background(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(Color.primary.opacity(configuration.isPressed ? 0.16 : hovering ? 0.09 : resting)))
                .scaleEffect(configuration.isPressed ? 0.96 : 1)
                .contentShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .onHover { hovering = $0 }
        }
    }
}

struct FavoritesBar: View {
    @ObservedObject var favorites: Favorites
    @ObservedObject var appearance: PanelAppearance
    let launch: (Int) -> Void
    let category: (Int) -> Void
    let settings: () -> Void
    private let categories = [("Apps", "square.grid.2x2"), ("Dateien", "doc"), ("Aktionen", "bolt"), ("Zwischenablage", "clipboard")]
    private var native: Bool { appearance.style == .macOS }
    var body: some View {
        VStack(alignment: .leading, spacing: native ? 10 : 8) {
            if favorites.items.isEmpty {
                Button(action: settings) { Label("Deine Lieblingsapps hinzufügen", systemImage: "plus.circle").frame(maxWidth: .infinity).padding(.vertical, 12) }
                    .buttonStyle(PanelButtonStyle(cornerRadius: 12))
            } else {
                HStack(spacing: PanelPlacement.appSpacing) {
                    ForEach(Array(favorites.items.enumerated()), id: \.element.id) { index, item in
                        Button { launch(index) } label: { tile(item, index: index) }
                            .buttonStyle(PanelButtonStyle(cornerRadius: native ? 14 : 10))
                            .help("\(item.name) öffnen · ⌘\(index + 1)")
                    }
                }.frame(maxWidth: .infinity).frame(height: 76)
            }
            if !native { Divider() }
            HStack(spacing: native ? 6 : 16) {
                ForEach(0..<categories.count, id: \.self) { index in
                    Button { category(index) } label: {
                        Label(categories[index].0, systemImage: categories[index].1).font(.system(size: 11, weight: native ? .medium : .regular))
                            .padding(.horizontal, native ? 9 : 4).padding(.vertical, native ? 5 : 2)
                    }.buttonStyle(PanelButtonStyle(cornerRadius: native ? 13 : 6, resting: native ? 0.06 : 0))
                }
                Spacer(minLength: 0)
                Button(action: settings) { Image(systemName: "slider.horizontal.3").padding(5) }
                    .buttonStyle(PanelButtonStyle(cornerRadius: 13)).help("Favoriten bearbeiten")
            }.foregroundStyle(.secondary)
        }.padding(.horizontal, 20).padding(.vertical, native ? 12 : 14).frame(maxWidth: .infinity, maxHeight: .infinity).ignoresSafeArea()
        .transaction { $0.animation = nil }
    }
    private func tile(_ item: Favorite, index: Int) -> some View {
        VStack(spacing: native ? 2 : 3) {
            Image(nsImage: IconCache.icon(for: item.path)).resizable().interpolation(.high)
                .frame(width: native ? 40 : 36, height: native ? 40 : 36)
            Text(item.name).font(.system(size: native ? 11 : 10)).lineLimit(1).minimumScaleFactor(0.85).truncationMode(.tail)
            Text("⌘\(index + 1)").font(.system(size: native ? 10 : 11, weight: .medium, design: .rounded)).foregroundStyle(.secondary)
        }.frame(maxWidth: PanelPlacement.appWidth).padding(.vertical, 4).padding(.horizontal, 2)
    }
}

struct SettingsView: View {
    @ObservedObject var favorites: Favorites
    @ObservedObject var bridge: SpotlightBridge
    @ObservedObject var appearance: PanelAppearance
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(nsImage: AppArtwork.icon ?? NSImage()).resizable().frame(width: 48, height: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Spotlight Plus").font(.title2.bold())
                }
            }
            GroupBox {
                HStack {
                    Image(systemName: bridge.listening ? "checkmark.circle.fill" : "hand.raised.fill").foregroundStyle(bridge.listening ? .green : .orange)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(bridge.listening ? "Bereit für Spotlight" : "Bedienungshilfen erlauben").font(.headline)
                        Text(bridge.placementNote.isEmpty ? bridge.status : bridge.placementNote).font(.caption).foregroundStyle(.secondary)
                        if !bridge.permitted {
                            Text("Falls der Eintrag bereits aktiviert ist: beende die App, entferne den alten Eintrag und füge genau diese App erneut hinzu.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    if !bridge.permitted { Button("Freigeben") { bridge.requestPermission() } }
                }.padding(8)
            }
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Darstellung der Leiste").font(.headline)
                    Text(appearance.style == .original ? "Dunkles Violett, unabhängig vom Systemmodus." : "Glas wie Spotlight, folgt Hell- und Dunkelmodus.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Darstellung", selection: $appearance.style) {
                    ForEach(PanelStyle.allCases) { Text($0.title).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().frame(width: 180)
            }
            HStack {
                Text("Deine Reihenfolge").font(.headline)
                Spacer()
                Text("\(favorites.items.count) / 9 Apps").foregroundStyle(.secondary)
                Button { favorites.add() } label: { Label("App hinzufügen", systemImage: "plus") }.disabled(favorites.items.count >= 9)
            }
            List {
                if favorites.items.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "square.grid.2x2").font(.largeTitle).foregroundStyle(.tertiary)
                        Text("Platz für deine Lieblingsapps").font(.headline)
                        Text("Füge Apps hinzu und bestimme ihre Reihenfolge.").foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity).padding(40)
                }
                ForEach(Array(favorites.items.enumerated()), id: \.element.id) { index, item in
                    HStack(spacing: 12) {
                        Text("⌘\(index + 1)").monospaced().foregroundStyle(.secondary).frame(width: 32)
                        Image(nsImage: IconCache.icon(for: item.path)).resizable().frame(width: 28, height: 28)
                        Text(item.name)
                        if !FileManager.default.fileExists(atPath: item.path) { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help("App wurde verschoben oder gelöscht. Bitte erneut hinzufügen.") }
                        Spacer()
                        Button { favorites.move(index, by: -1) } label: { Image(systemName: "chevron.up") }.disabled(index == 0).help("Nach vorne")
                        Button { favorites.move(index, by: 1) } label: { Image(systemName: "chevron.down") }.disabled(index == favorites.items.count - 1).help("Nach hinten")
                        Button { favorites.items.remove(at: index) } label: { Image(systemName: "minus.circle") }.help("Entfernen")
                    }.padding(.vertical, 4)
                }
            }.listStyle(.inset).frame(minHeight: 220)
            Text("Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "–")").font(.caption2).foregroundStyle(.tertiary).textSelection(.enabled)
        }.padding(24).frame(width: 580, height: 570)
        .alert("Hinweis", isPresented: Binding(get: { favorites.error != nil }, set: { if !$0 { favorites.error = nil } })) { Button("OK") { favorites.error = nil } } message: { Text(favorites.error ?? "") }
    }
}

// Keep the requested dark tint explicit while allowing the desktop to show through.
final class SpotlightSurface: NSView {
    override var isOpaque: Bool { false }
    override func draw(_ dirtyRect: NSRect) { Self.paint(in: bounds) }

    static func paint(in bounds: CGRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 24, yRadius: 24)
        NSColor(srgbRed: 29.0 / 255, green: 21.0 / 255, blue: 48.0 / 255, alpha: 0.84).setFill()
        shape.fill()
        NSColor(srgbRed: 0.40, green: 0.45, blue: 0.78, alpha: 0.35).setStroke()
        shape.lineWidth = 0.5
        shape.stroke()
    }
}

enum AppArtwork {
    static var icon: NSImage? {
        guard let filename = Bundle.main.object(forInfoDictionaryKey: "CFBundleIconFile") as? String,
              let url = Bundle.main.resourceURL?.appendingPathComponent(filename) else { return nil }
        return NSImage(contentsOf: url)
    }
    static func menuIcon() -> NSImage {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
            NSColor.black.setStroke()
            let ring = NSBezierPath(ovalIn: CGRect(x: 2, y: 6, width: 10, height: 10))
            ring.lineWidth = 1.6
            ring.stroke()
            let marks = NSBezierPath()
            marks.move(to: CGPoint(x: 10.6, y: 7.4)); marks.line(to: CGPoint(x: 16, y: 2))
            marks.move(to: CGPoint(x: 4.5, y: 11)); marks.line(to: CGPoint(x: 9.5, y: 11))
            marks.move(to: CGPoint(x: 7, y: 8.5)); marks.line(to: CGPoint(x: 7, y: 13.5))
            marks.lineWidth = 1.5
            marks.lineCapStyle = .round
            marks.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Spotlight Plus"
        return image
    }
}

final class CompanionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let favorites = Favorites()
    let bridge = SpotlightBridge()
    let finderAddon = FinderAddon()
    var statusItem: NSStatusItem!
    var panel: CompanionPanel!
    var settingsWindow: NSWindow!
    let appearance = PanelAppearance()
    private var panelContent: NSHostingView<FavoritesBar>!
    private var styleToken: AnyCancellable?
    private var sessionScreen: NSScreen?

    // Swap only the backing surface; the SwiftUI content and its layout are reused.
    private func applyPanelStyle(_ style: PanelStyle) {
        let content: NSView = panelContent
        content.removeFromSuperview()
        let background: NSView
        switch style {
        case .original:
            panel.appearance = NSAppearance(named: .darkAqua)
            background = SpotlightSurface()
            background.addSubview(content)
        case .macOS:
            panel.appearance = nil // Follow the system's light or dark mode like Spotlight.
            if #available(macOS 26, *) {
                let glass = NSGlassEffectView()
                glass.cornerRadius = style.cornerRadius
                glass.style = .regular
                glass.contentView = content
                background = glass
            } else {
                let effect = NSVisualEffectView()
                effect.material = .popover
                effect.blendingMode = .behindWindow
                effect.state = .active
                effect.maskImage = Self.roundedMask(radius: style.cornerRadius)
                effect.addSubview(content)
                background = effect
            }
        }
        content.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            content.topAnchor.constraint(equalTo: background.topAnchor),
            content.bottomAnchor.constraint(equalTo: background.bottomAnchor)
        ])
        panel.contentView = background
        panel.contentView?.layoutSubtreeIfNeeded()
        panel.invalidateShadow()
    }
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if let icon = AppArtwork.icon { NSApp.applicationIconImage = icon }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = AppArtwork.menuIcon()
        let menu = NSMenu()
        menu.addItem(withTitle: "Einstellungen …", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Spotlight Plus beenden", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        statusItem.menu = menu
        panel = CompanionPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isMovable = false
        panel.animationBehavior = .none
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.level = .popUpMenu
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.acceptsMouseMovedEvents = true
        panelContent = NSHostingView(rootView: FavoritesBar(favorites: favorites, appearance: appearance, launch: { [weak self] in self?.launch($0) }, category: { [weak self] in self?.bridge.category($0) }, settings: { [weak self] in self?.showSettings() }))
        applyPanelStyle(appearance.style)
        styleToken = appearance.$style.dropFirst().removeDuplicates().sink { [weak self] style in
            DispatchQueue.main.async { self?.applyPanelStyle(style) }
        }
        // Prepare layout while hidden so the first opening does not pay the initial layout cost.
        if let screen = NSScreen.main {
            panel.setFrame(PanelPlacement.frame(available: screen.visibleFrame, favoriteCount: favorites.items.count), display: false)
            panel.contentView?.layoutSubtreeIfNeeded()
        }
        bridge.favoriteCount = { [weak self] in self?.favorites.items.count ?? 0 }
        bridge.launch = { [weak self] in self?.launch($0) }
        bridge.changed = { [weak self] in self?.updatePanel($0) }
        bridge.start()
        finderAddon.start()
        if favorites.items.isEmpty || !bridge.permitted { showSettings() }
    }
    func applicationWillTerminate(_ notification: Notification) {
        finderAddon.stop()
    }
    func updatePanel(_ window: SpotlightWindow?) {
        guard let window, let primary = NSScreen.screens.first else {
            if panel.isVisible { panel.orderOut(nil) }
            panel.alphaValue = 1
            sessionScreen = nil
            if !bridge.placementNote.isEmpty { bridge.placementNote = "" }
            return
        }
        if sessionScreen == nil || !NSScreen.screens.contains(where: { $0 == sessionScreen }) {
            let spotlightTop = CGPoint(x: window.rect.midX, y: primary.frame.maxY - window.rect.minY - 1)
            sessionScreen = NSScreen.screens.first(where: { $0.frame.contains(spotlightTop) }) ?? primary
        }
        // Lock the screen for this opening. Spotlight's position and results never move the strip.
        guard let screen = sessionScreen else { return }
        let frame = PanelPlacement.frame(available: screen.visibleFrame, favoriteCount: favorites.items.count)
        if !bridge.placementNote.isEmpty { bridge.placementNote = "" }
        if abs(panel.frame.minX - frame.minX) > 1 || abs(panel.frame.minY - frame.minY) > 1 || panel.frame.size != frame.size {
            panel.setFrame(frame, display: false, animate: false)
        }
        // Fade exactly with Spotlight: its window alpha is copied every sample.
        let alpha = CGFloat(window.alpha)
        if abs(panel.alphaValue - alpha) > 0.002 { panel.alphaValue = alpha }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
    @objc func showSettings() {
        panel.orderOut(nil)
        if settingsWindow == nil {
            settingsWindow = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 628, height: 618), styleMask: [.titled, .closable, .miniaturizable], backing: .buffered, defer: false)
            settingsWindow.delegate = self
            settingsWindow.title = "Spotlight Plus"
            settingsWindow.isReleasedWhenClosed = false
            settingsWindow.contentView = NSHostingView(rootView:
                TabView {
                    SettingsView(favorites: favorites, bridge: bridge, appearance: appearance).tabItem { Label("Spotlight", systemImage: "magnifyingglass") }
                    FinderAddonView(addon: finderAddon).tabItem { Label("Finder", systemImage: "folder") }
                }.padding(12).frame(width: 628, height: 640)
            )
            settingsWindow.center()
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updatePanel(self.bridge.visibleWindow())
        }
    }
    func launch(_ index: Int) {
        guard favorites.items.indices.contains(index) else { return }
        let item = favorites.items[index]
        guard FileManager.default.fileExists(atPath: item.path) else {
            favorites.error = "\(item.name) wurde nicht gefunden. Füge die App bitte erneut hinzu."
            showSettings()
            return
        }
        let spotlight = bridge.visibleWindow()
        bridge.dismiss()
        if let spotlight { bridge.send(53, flags: [], to: spotlight.pid) }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: item.path), configuration: config) { [weak self] _, error in
            if let error { DispatchQueue.main.async { self?.favorites.error = error.localizedDescription; self?.showSettings() } }
        }
    }
}

if CommandLine.arguments.contains("--self-test") {
    func check(_ condition: Bool, _ label: String) {
        if !condition { fatalError("FAIL: \(label)") }
    }
    for (index, code) in ShortcutPolicy.codes.enumerated() {
        check(ShortcutPolicy.index(code: code, flags: .maskCommand, count: 9, visible: true) == index, "number \(index + 1)")
        check(ShortcutPolicy.index(code: code, flags: .maskCommand, count: 9, visible: false) == nil, "outside Spotlight")
        check(ShortcutPolicy.index(code: code, flags: [.maskCommand, .maskShift], count: 9, visible: true) == nil, "modified shortcut")
        check(ShortcutPolicy.index(code: code, flags: .maskCommand, count: index, visible: true) == nil, "unassigned slot")
    }
    check(ShortcutPolicy.index(code: 18, flags: [], count: 9, visible: true) == nil, "plain typing")
    check(ShortcutPolicy.index(code: 29, flags: .maskCommand, count: 9, visible: true) == nil, "command zero")
    check(ShortcutPolicy.index(code: 18, flags: [.maskCommand, .maskAlphaShift], count: 9, visible: true) == 0, "caps lock")
    let desktop = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let collapsed = CGRect(x: 400, y: 570, width: 640, height: 60)
    func windowInfo(id: CGWindowID, layer: Int, visible: Bool = true, alpha: Double = 1) -> [String: Any] {
        [
            kCGWindowNumber as String: id,
            kCGWindowOwnerPID as String: pid_t(123),
            kCGWindowLayer as String: layer,
            kCGWindowIsOnscreen as String: visible,
            kCGWindowAlpha as String: alpha,
            kCGWindowBounds as String: collapsed.dictionaryRepresentation
        ]
    }
    let conversation = windowInfo(id: 41, layer: 0)
    let searchPanel = windowInfo(id: 42, layer: 23)
    check(SpotlightHost.siriAI.window(in: [conversation, searchPanel], pid: 123)?.id == 42, "Siri AI Spotlight panel")
    check(SpotlightHost.siriAI.window(in: [conversation], pid: 123) == nil, "Siri AI conversation does not activate shortcuts")
    check(SpotlightHost.siriAI.window(in: [windowInfo(id: 42, layer: 23, visible: false)], pid: 123) == nil, "hidden Siri AI Spotlight panel")
    check(SpotlightHost.classic.window(in: [conversation, searchPanel], pid: 123, preferredID: 42)?.id == 42, "classic Spotlight keeps its current window")
    let initial = PanelPlacement.frame(available: desktop, favoriteCount: 4)
    check(desktop.contains(initial), "bar fully inside display")
    check(initial.midX == desktop.midX, "bar horizontally centered")
    check(initial.maxY == desktop.maxY - 10, "fixed gap below menu bar")
    let secondary = CGRect(x: -1440, y: -200, width: 1440, height: 900)
    check(secondary.contains(PanelPlacement.frame(available: secondary, favoriteCount: 9)), "negative-origin display")
    let narrow = CGRect(x: 0, y: 0, width: 500, height: 800)
    check(narrow.contains(PanelPlacement.frame(available: narrow, favoriteCount: 9)), "narrow display keeps margins")
    check(PanelPlacement.frame(available: desktop, favoriteCount: 1).width == 480, "single app keeps enough room for category buttons")
    check(PanelPlacement.frame(available: desktop, favoriteCount: 0).width == 480, "empty state minimum width")
    let sixApps = PanelPlacement.frame(available: desktop, favoriteCount: 6)
    let nineApps = PanelPlacement.frame(available: desktop, favoriteCount: 9)
    check(sixApps.width > initial.width && nineApps.width > sixApps.width, "width grows with favorites beyond minimum")
    check(nineApps.midX == initial.midX && nineApps.maxY == initial.maxY, "resizing keeps fixed top center")
    check(nineApps.width - 40 >= 9 * PanelPlacement.appWidth + 8 * PanelPlacement.appSpacing, "all nine tiles fit without clipping")
    var gate = DismissalGate()
    let testWindow = SpotlightWindow(id: 42, pid: 123, rect: collapsed)
    gate.dismiss(42, now: 10)
    check(gate.filter(testWindow, now: 10.1) == nil, "hide during dismissal animation")
    check(gate.filter(testWindow, now: 10.4) == testWindow, "reused window ID must not stay hidden indefinitely")
    gate.dismiss(42, now: 20)
    check(gate.filter(nil, now: 20.1) == nil, "closed Spotlight clears dismissal")
    check(gate.filter(testWindow, now: 20.2) == testWindow, "immediate reopening with reused ID")
    gate.dismiss(42, now: 30)
    let replacement = SpotlightWindow(id: 43, pid: 123, rect: collapsed)
    check(gate.filter(replacement, now: 30.1) == replacement, "replacement window is visible")
    var follower = FadeFollower()
    check(follower.update(alpha: 0.01) == nil, "Spotlight's closed residual alpha keeps the bar hidden")
    check(follower.update(alpha: 0.346) == 0.346, "bar fades in with Spotlight's first frame")
    check(follower.update(alpha: 1) == 1 && follower.update(alpha: 0.99) == 0.99, "bar follows Spotlight's opening shimmer")
    check(follower.update(alpha: 0.42) == 0.42, "bar fades out with Spotlight")
    check(follower.update(alpha: 0.01) == nil && follower.update(alpha: 0.03) == nil, "bar leaves after the fade and ignores the residual bump")
    check(follower.update(alpha: nil) == nil && follower.update(alpha: 0.2) == 0.2, "reopening after the window was gone")
    check(SpotlightHost.classic.window(in: [windowInfo(id: 41, layer: 23, alpha: 0), windowInfo(id: 42, layer: 23)], pid: 123, preferredID: 41, minimumAlpha: 0)?.id == 42, "visible Spotlight window beats a hidden tracked one")
    check(SpotlightHost.classic.window(in: [windowInfo(id: 41, layer: 23, alpha: 0)], pid: 123, minimumAlpha: 0)?.alpha == 0, "closed Spotlight window stays tracked at alpha 0")
    let styleDefaults = UserDefaults(suiteName: "de.nils.spotlightplus.selftest")!
    styleDefaults.removePersistentDomain(forName: "de.nils.spotlightplus.selftest")
    check(PanelStyle.stored(in: styleDefaults) == .original, "existing users keep the original colors")
    styleDefaults.set("liquid", forKey: PanelStyle.defaultsKey)
    check(PanelStyle.stored(in: styleDefaults) == .original, "unknown style falls back to original")
    styleDefaults.set(PanelStyle.macOS.rawValue, forKey: PanelStyle.defaultsKey)
    check(PanelStyle.stored(in: styleDefaults) == .macOS, "macOS style is restored after restart")
    styleDefaults.removePersistentDomain(forName: "de.nils.spotlightplus.selftest")
    // Render the actual background painter without a window; catch a washed-out or missing fill.
    let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 400, pixelsHigh: 148,
                                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                  isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
    SpotlightSurface.paint(in: CGRect(x: 0, y: 0, width: 400, height: 148))
    NSGraphicsContext.restoreGraphicsState()
    let fill = bitmap.colorAt(x: 200, y: 74)!.usingColorSpace(.sRGB)!
    check(fill.redComponent < 0.25 && fill.greenComponent < 0.30 && fill.blueComponent < 0.50, "rendered background stays dark")
    check(abs(fill.alphaComponent - 0.84) < 0.02, "background remains dark while allowing visible transparency")
    check(fill.blueComponent > fill.redComponent && fill.redComponent > fill.greenComponent, "rendered fill preserves Alacritty violet")
    check(bitmap.colorAt(x: 0, y: 0)!.alphaComponent == 0, "rounded corners remain transparent")
    check(abs(fill.redComponent - 29.0 / 255) < 0.025 && abs(fill.greenComponent - 21.0 / 255) < 0.025 && abs(fill.blueComponent - 48.0 / 255) < 0.025, "rendered tint matches Alacritty #1d1530")
    if CommandLine.arguments.contains("--check-icons") {
        // AppKit's ICNS decoder requires the desktop session and can abort inside a sandbox.
        check(AppArtwork.icon?.isValid == true, "bundle icon decodes successfully")
        check(AppArtwork.menuIcon().isTemplate, "menu icon adapts to light and dark menu bars")
        print("2 icon checks passed")
    }
    print("69 behavior and 5 rendered appearance checks passed")
} else {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.run()
}
