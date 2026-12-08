import Foundation

// String-only distributed notifications work across the Finder extension's sandbox.
// Preferences and file operations stay in the containing app; no shared-container entitlement.
enum FinderChannel {
    static let request = Notification.Name("de.nils.spotlightplus.finder.request")
    static let settings = Notification.Name("de.nils.spotlightplus.finder.settings")
    static let action = Notification.Name("de.nils.spotlightplus.finder.action")
    static func encode<T: Encodable>(_ value: T) -> String? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return String(data: data, encoding: .utf8)
    }
    static func decode<T: Decodable>(_ type: T.Type, from object: Any?) -> T? {
        guard let string = object as? String, string.utf8.count < 65536,
              let data = string.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
    static func post<T: Encodable>(_ name: Notification.Name, value: T) {
        guard let object = encode(value) else { return }
        DistributedNotificationCenter.default().postNotificationName(name, object: object, userInfo: nil, deliverImmediately: true)
    }
}

struct FinderApplication: Codable, Identifiable, Equatable {
    var id: String { path }
    let path: String
    let name: String
}

struct FinderConfiguration: Codable, Equatable {
    var enabled = false
    var newFile = true
    var openFolder = true
    var applications: [FinderApplication] = []
    // Optional on disk/wire so settings from older releases still decode intact.
    private var inlineCreation: Bool? = nil
    var createInline: Bool {
        get { inlineCreation ?? true }
        set { inlineCreation = newValue }
    }
    var hasActions: Bool { enabled && (newFile || (openFolder && !applications.isEmpty)) }
    func allows(_ action: FinderAction) -> Bool {
        guard enabled else { return false }
        switch action.kind {
        case .newFile: return newFile && action.applicationPath == nil
        case .openFolder: return openFolder && applications.contains { $0.path == action.applicationPath }
        }
    }
}

struct FinderAction: Codable {
    enum Kind: String, Codable { case newFile, openFolder }
    let kind: Kind
    let directory: String
    var applicationPath: String? = nil
}

enum FinderFiles {
    static func createUntitled(in directory: URL) throws -> URL {
        for number in 1...10000 {
            let name = number == 1 ? "Neue Datei.txt" : "Neue Datei \(number).txt"
            do {
                return try create(name: name, in: directory)
            } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteFileExistsError {
                continue
            }
        }
        throw CocoaError(.fileWriteFileExists)
    }

    static func validateName(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name != "." && name != ".." &&
        !name.contains("/") && !name.contains(":") && !name.contains("\0") && name.utf8.count <= 255
    }
    static func directory(_ path: String) -> URL? {
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey]),
              values.isDirectory == true, values.isPackage != true else { return nil }
        return url
    }
    static func create(name: String, in directory: URL) throws -> URL {
        guard validateName(name) else { throw CocoaError(.fileWriteInvalidFileName) }
        let url = directory.appendingPathComponent(name, isDirectory: false)
        // Exclusive creation: never truncate an existing file, directory or symlink.
        try Data().write(to: url, options: .withoutOverwriting)
        return url
    }
}
