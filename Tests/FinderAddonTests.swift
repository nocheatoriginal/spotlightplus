import Foundation

@main
struct FinderAddonTests {
    static func main() throws {
        func check(_ value: @autoclosure () -> Bool, _ message: String) {
            precondition(value(), message)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["", " ", ".", "..", "../escape", "a/b", "a:b", "a\0b", String(repeating: "ä", count: 128)] {
            check(!FinderFiles.validateName(name), "Reject invalid filename: \(name)")
        }
        let name = "Grüße ' $(touch nope) #%.md"
        let file = try FinderFiles.create(name: name, in: directory)
        check(file.lastPathComponent == name, "Keep special characters literally")
        check((try? Data(contentsOf: file)) == Data(), "Create an empty file")
        try Data("preserved".utf8).write(to: file)
        do {
            _ = try FinderFiles.create(name: name, in: directory)
            preconditionFailure("Overwrote existing file")
        } catch { }
        check((try? String(contentsOf: file, encoding: .utf8)) == "preserved", "Existing bytes remain unchanged")
        let link = directory.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        do {
            _ = try FinderFiles.create(name: "link", in: directory)
            preconditionFailure("Overwrote symlink")
        } catch { }
        check(FinderFiles.directory(directory.path) != nil, "Accept existing directory")
        check(FinderFiles.directory(file.path) == nil, "Reject files as action targets")
        check(FinderFiles.directory("relative") == nil, "Reject relative targets")
        var config = FinderConfiguration()
        let create = FinderAction(kind: .newFile, directory: directory.path)
        let open = FinderAction(kind: .openFolder, directory: directory.path, applicationPath: "/Applications/Ghostty.app")
        check(!config.hasActions && !config.allows(create), "Add-on initially off")
        config.enabled = true
        check(config.allows(create) && !config.allows(open), "Only configured apps may launch")
        config.applications = [FinderApplication(path: open.applicationPath!, name: "Ghostty")]
        check(config.allows(open), "Configured app allowed")
        config.newFile = false
        check(!config.allows(create) && config.allows(open), "Independent create switch")
        config.openFolder = false
        check(!config.hasActions && !config.allows(open), "Independent open switch")
        config.newFile = true
        check(config.hasActions && config.allows(create), "Create works without open")
        config.enabled = false
        check(!config.allows(create) && !config.allows(open), "Master switch overrides actions")
        check(FinderChannel.decode(FinderConfiguration.self, from: FinderChannel.encode(config)) == config, "Settings round trip")
        let decoded = FinderChannel.decode(FinderAction.self, from: FinderChannel.encode(FinderAction(kind: .newFile, directory: file.path)))
        check(decoded?.directory == file.path, "IPC preserves special paths")
        check(FinderChannel.decode(FinderAction.self, from: "{}") == nil, "Malformed requests rejected")
        print("Finder add-on checks passed: switches, IPC, filenames, exclusive creation and symlinks")
    }
}
