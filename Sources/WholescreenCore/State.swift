import Foundation

// What Wholescreen remembers between restarts and logins: whether it was on,
// the scratchpad, the saved groups, and which windows it changed (so it can put their
// sizes back when you leave).
//
// It lives in ~/Library/Application Support/Wholescreen/state.json. Windows are
// remembered by their window number, which only means something until you log out, so
// everything keyed by window is dropped when the login session changes.

/// The window a thought was jotted in.
public final class Source: Codable {
    public var win: UInt32
    public var session: String
    public var app: String
    public var appID: String
    public var title: String
    public var browser: Bool?
    /// For a browser's window, the address of the page, once it is known.
    public var uri: String?
    /// Set once that window has gone.
    public var closed: Bool?

    public init(win: UInt32, session: String, app: String, appID: String, title: String, browser: Bool) {
        self.win = win
        self.session = session
        self.app = app
        self.appID = appID
        self.title = title
        self.browser = browser ? true : nil
    }
}

public final class Thought: Codable {
    public var id: String
    public var text: String
    public var at: Double
    public var done: Bool
    public var from: Source?

    public init(id: String, text: String, at: Double, from: Source?) {
        self.id = id
        self.text = text
        self.at = at
        self.done = false
        self.from = from
    }
}

public struct GroupWindow: Codable {
    public var win: UInt32
    public var title: String
    public var app: String
}

public final class Group: Codable {
    public var id: String
    public var name: String
    public var at: Double
    public var windows: [GroupWindow]

    public init(id: String, name: String, at: Double, windows: [GroupWindow]) {
        self.id = id
        self.name = name
        self.at = at
        self.windows = windows
    }
}

/// A window as it was before Wholescreen arranged it.
public struct Saved: Codable {
    public var rect: Rect
    public var full: Bool
}

/// How the Dock and the menu bar were set before they were put away.
public struct Chrome: Codable, Equatable {
    public var dock: Bool
    public var menuBar: Bool

    public init(dock: Bool, menuBar: Bool) {
        self.dock = dock
        self.menuBar = menuBar
    }
}

public struct StateData: Codable {
    public var active = false
    public var session = ""
    public var seq = 0
    public var thoughts: [Thought] = []
    public var groups: [Group] = []
    /// Windows this desktop put into the system's full screen.
    public var fullscreened: [UInt32] = []
    /// Window number -> the window as it was before.
    public var restore: [String: Saved] = [:]
    public var chrome: Chrome?
    /// Whether a Focus was turned on to hold notifications.
    public var held = false
}

public final class State {
    public var data = StateData()
    public let path: String?
    public let session: String
    private var pending: Cancel?
    private let schedule: (Double, @escaping () -> Void) -> Cancel

    /// Without a path nothing is read or written (the tests). `schedule` runs something
    /// a number of milliseconds later.
    public init(path: String?, session: String, schedule: @escaping (Double, @escaping () -> Void) -> Cancel) {
        self.path = path
        self.session = session
        self.schedule = schedule
        load()
    }

    public func load() {
        var fresh = StateData()
        fresh.session = session
        if let path, let bytes = FileManager.default.contents(atPath: path),
           let saved = try? JSONDecoder().decode(StateData.self, from: bytes) {
            fresh.active = saved.active
            fresh.seq = saved.seq
            fresh.thoughts = saved.thoughts
            fresh.chrome = saved.chrome
            fresh.held = saved.held
            if saved.session == session {
                fresh.groups = saved.groups
                fresh.fullscreened = saved.fullscreened
                fresh.restore = saved.restore
            }
        }
        data = fresh
    }

    public func nextId(_ prefix: String) -> String {
        data.seq += 1
        return "\(prefix)\(data.seq)"
    }

    /// Written a moment later, so a burst of changes is one write.
    public func save() {
        guard pending == nil else { return }
        pending = schedule(250) { [weak self] in
            self?.pending = nil
            self?.flush()
        }
    }

    public func flush() {
        pending?.cancel()
        pending = nil
        guard let path else { return }
        let directory = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        guard let bytes = try? encoder.encode(data) else { return }
        try? bytes.write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
