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
        let first = try FinderFiles.createUntitled(in: directory)
        check(first.lastPathComponent == "Neue Datei.txt", "Default inline filename")
        try Data("keep".utf8).write(to: first)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("Neue Datei 2.txt"), withIntermediateDirectories: false)
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent("Neue Datei 3.txt"), withDestinationURL: directory.appendingPathComponent("missing"))
        let next = try FinderFiles.createUntitled(in: directory)
        check(next.lastPathComponent == "Neue Datei 4.txt", "Skip files, directories and dangling symlinks")
        let preserved = try String(contentsOf: first, encoding: .utf8)
        check(preserved == "keep", "Inline creation preserves existing contents")
        let bookmark = try next.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
        let renamed = directory.appendingPathComponent("Renamed.md")
        try FileManager.default.moveItem(at: next, to: renamed)
        var stale = false
        let resolved = try URL(resolvingBookmarkData: bookmark, options: .withoutUI, relativeTo: nil, bookmarkDataIsStale: &stale)
        check(resolved.resolvingSymlinksInPath() == renamed.resolvingSymlinksInPath(), "Last-created bookmark follows Finder rename")
        let legacy = "{\"enabled\":true,\"newFile\":true,\"openFolder\":true,\"applications\":[{\"path\":\"/Applications/Test.app\",\"name\":\"Test\"}]}"
        let migrated = FinderChannel.decode(FinderConfiguration.self, from: legacy)!
        check(migrated.enabled && migrated.createInline && migrated.applications.count == 1, "Old settings survive with inline mode enabled")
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
        config.createInline = false
        check(FinderChannel.decode(FinderConfiguration.self, from: FinderChannel.encode(config))?.createInline == false, "Dialog preference survives restart and IPC")
        let decoded = FinderChannel.decode(FinderAction.self, from: FinderChannel.encode(FinderAction(kind: .newFile, directory: file.path)))
        check(decoded?.directory == file.path, "IPC preserves special paths")
        check(FinderChannel.decode(FinderAction.self, from: "{}") == nil, "Malformed requests rejected")
        print("Finder add-on checks passed: switches, IPC, filenames, exclusive creation and symlinks")
    }
}
