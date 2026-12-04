import Foundation

// The settings: a JSON file, ~/Library/Application Support/Wholescreen/settings.json,
// read when the app starts and again whenever it is saved. A key that is missing has its
// default, so the file only needs what you have changed. The home screen writes the
// favorites and the number of tiles in a row itself.

public struct Settings: Equatable {
    /// A tap of this key raises the control center: option, left-option, right-option,
    /// cmd, left-cmd, right-cmd, control, fn. Empty for none. (Option, because of the
    /// keys that can be tapped by themselves it is the one least often on its way to
    /// being something else: Command is pressed all day long.)
    public var summonKey = "option"
    /// Enter or leave Wholescreen, from anywhere.
    public var toggleKey = "cmd+shift+escape"
    /// Come back to Wholescreen after logging in, if it was on.
    public var startOnLogin = true
    /// Put the Dock and the menu bar away while it is on.
    public var hideDockAndMenuBar = true
    /// Apps to keep in the system's full screen, where a browser can be the page and
    /// nothing else: "Google Chrome", say. Empty for none.
    public var fullscreenApps = ""
    /// Shortcuts (in the Shortcuts app) that turn a Focus on and off, to hold notifications.
    public var focusOnShortcut = ""
    public var focusOffShortcut = ""
    /// Favorite apps by bundle identifier, in the order they are shown. Empty for the
    /// apps kept in the Dock; the word none for no favorites.
    public var homeApps = ""
    public var gridColumns = 8
    /// How long the layers' animations take, as a part of how long they were drawn to
    /// take: 1 for all of it, 0.5 for half, 0 for none at all.
    public var animationTime = 0.5
    public var searchURL = "https://duckduckgo.com/?q=%s"
    /// Keep the address of the page a thought is jotted on.
    public var pageAddresses = true
    /// When asking Claude about a web page, fetch the page for its text.
    public var askFetchPage = true
    public var askModel = ""
    public var claudeCommand = ""
    public var softLimit = 6
    public var idleMinutes = 30

    public init() {}

    public init(json: [String: Any]) {
        func text(_ key: String, _ fallback: String) -> String { json[key] as? String ?? fallback }
        func flag(_ key: String, _ fallback: Bool) -> Bool { json[key] as? Bool ?? fallback }
        func number(_ key: String, _ fallback: Int, _ range: ClosedRange<Int>) -> Int {
            guard let value = json[key] as? NSNumber else { return fallback }
            return min(range.upperBound, max(range.lowerBound, value.intValue))
        }
        summonKey = text("summon-key", summonKey)
        toggleKey = text("toggle-key", toggleKey)
        startOnLogin = flag("start-on-login", startOnLogin)
        hideDockAndMenuBar = flag("hide-dock-and-menu-bar", hideDockAndMenuBar)
        fullscreenApps = text("fullscreen-apps", fullscreenApps)
        focusOnShortcut = text("focus-on-shortcut", focusOnShortcut)
        focusOffShortcut = text("focus-off-shortcut", focusOffShortcut)
        homeApps = text("home-apps", homeApps)
        gridColumns = number("grid-columns", gridColumns, 4...12)
        if let time = json["animation-time"] as? NSNumber { animationTime = min(3, max(0, time.doubleValue)) }
        searchURL = text("search-url", searchURL)
        pageAddresses = flag("page-addresses", pageAddresses)
        askFetchPage = flag("ask-fetch-page", askFetchPage)
        askModel = text("ask-model", askModel)
        claudeCommand = text("claude-command", claudeCommand)
        softLimit = number("soft-limit", softLimit, 2...40)
        idleMinutes = number("idle-minutes", idleMinutes, 1...600)
    }

    public var json: [String: Any] {
        [
            "summon-key": summonKey,
            "toggle-key": toggleKey,
            "start-on-login": startOnLogin,
            "hide-dock-and-menu-bar": hideDockAndMenuBar,
            "fullscreen-apps": fullscreenApps,
            "focus-on-shortcut": focusOnShortcut,
            "focus-off-shortcut": focusOffShortcut,
            "home-apps": homeApps,
            "grid-columns": gridColumns,
            "animation-time": animationTime,
            "search-url": searchURL,
            "page-addresses": pageAddresses,
            "ask-fetch-page": askFetchPage,
            "ask-model": askModel,
            "claude-command": claudeCommand,
            "soft-limit": softLimit,
            "idle-minutes": idleMinutes,
        ]
    }
}

public final class SettingsStore {
    public var values = Settings()
    public let path: String?
    /// Called after the settings changed, with what they were.
    public var changed: ((Settings) -> Void)?

    /// Without a path nothing is read or written (the tests).
    public init(path: String?) {
        self.path = path
        load()
    }

    public func load() {
        guard let path, let data = FileManager.default.contents(atPath: path),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return }
        let was = values
        values = Settings(json: json)
        if values != was { changed?(was) }
    }

    /// Change the settings from inside the app, and write them down.
    public func update(_ change: (inout Settings) -> Void) {
        let was = values
        change(&values)
        guard values != was else { return }
        save()
        changed?(was)
    }

    public func save() {
        guard let path else { return }
        let directory = (path as NSString).deletingLastPathComponent
        try? FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONSerialization.data(withJSONObject: values.json, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]) else { return }
        try? (data + Data("\n".utf8)).write(to: URL(fileURLWithPath: path), options: .atomic)
    }
}
