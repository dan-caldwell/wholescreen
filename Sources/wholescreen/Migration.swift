import Foundation
import WholescreenCore

// Wholescreen was called Keyboard Desktop before 1.0, and kept what it remembers in
// ~/Library/Application Support/keyboard-desktop. The first time Wholescreen runs, with
// nothing of its own yet, it brings over the settings, the scratchpad and the groups.
//
// And what the old app left put away: if it stopped without giving back the Dock, the
// menu bar or a Focus, the record of how they were comes over too, and Wholescreen,
// which starts off, gives them back when it starts. The windows it resized are not
// carried over (they are known by numbers that only mean something to it).

enum Migration {
    static let oldDirectory = FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Application Support/keyboard-desktop"

    /// Returns true if anything was brought over.
    @discardableResult
    static func run(from old: String = oldDirectory, into directory: String) -> Bool {
        let files = FileManager.default
        guard !files.fileExists(atPath: directory), files.fileExists(atPath: old) else { return false }
        do {
            try files.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch {
            return false
        }
        var moved = false
        if files.fileExists(atPath: old + "/settings.json"),
           (try? files.copyItem(atPath: old + "/settings.json", toPath: directory + "/settings.json")) != nil {
            moved = true
        }
        if let bytes = files.contents(atPath: old + "/state.json"),
           var data = try? JSONDecoder().decode(StateData.self, from: bytes) {
            data.active = false
            data.restore = [:]
            data.fullscreened = []
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            if let out = try? encoder.encode(data), (try? out.write(to: URL(fileURLWithPath: directory + "/state.json"), options: .atomic)) != nil {
                moved = true
            }
        }
        return moved
    }
}
