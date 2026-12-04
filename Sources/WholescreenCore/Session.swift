import Foundation

// One Wholescreen: its settings, what it remembers, its model and its layers.
//
//   State       what is remembered between restarts
//   Desktop     the model, and making the real windows match it
//   Controller  the home screen, control center and scratchpad, and their keys

public final class Session {
    public let system: System
    public let settings: SettingsStore
    public let state: State
    public private(set) var desktop: Desktop!
    public private(set) var view: Controller!

    /// Called after the settings changed, from the file or from the home screen.
    public var onSettings: (() -> Void)?
    /// Called when Wholescreen has been entered (true) or left (false).
    public var onActive: ((Bool) -> Void)?

    private var homeIDs: [String]?
    private var fullscreenNames: [String]?

    public init(system: System, settingsPath: String?, statePath: String?) {
        self.system = system
        settings = SettingsStore(path: settingsPath)
        state = State(path: statePath, session: system.sessionID) { ms, fn in system.later(ms, fn) }
        desktop = Desktop(self)
        view = Controller(self, desktop)
        desktop.view = view
        settings.changed = { [weak self] was in self?.settingsChanged(was) }
    }

    private func settingsChanged(_ was: Settings) {
        let now = settings.values
        fullscreenNames = nil
        if now.homeApps != was.homeApps { forgetHomeApps() }
        if now.gridColumns != was.gridColumns { view.regrid() }
        view.queueSync()
        onSettings?()
    }

    // ----- entering and leaving -----

    public func enter() { desktop.enter() }
    public func exit() { desktop.exit() }

    public func toggle() {
        if desktop.active { desktop.exit() } else { desktop.enter() }
    }

    /// When the app has just started: back in, if that is how it was left. If not, give
    /// back anything a run that ended badly (a crash, a kill) left put away: the Dock,
    /// the menu bar, a Focus holding notifications.
    public func resume() {
        if state.data.active && settings.values.startOnLogin && system.problem() == nil {
            system.later(600) { [weak self] in self?.desktop.enter() }
            return
        }
        var changed = false
        if let was = state.data.chrome {
            system.log("giving back the Dock and the menu bar, which the last run left put away")
            system.restoreChrome(was)
            state.data.chrome = nil
            changed = true
        }
        if state.data.held {
            _ = system.holdNotifications(false)
            state.data.held = false
            changed = true
        }
        if state.data.active {
            state.data.active = false
            changed = true
        }
        if changed { state.flush() }
    }

    // ----- home screen apps -----

    /// The favorites: the setting if it is filled in (the home screen fills it in the
    /// first time a favorite is added, removed or moved); otherwise the apps kept in the
    /// Dock. Working that out reads files, and the home screen asks on every key, so the
    /// answer is kept until forgetHomeApps().
    public func homeAppIds() -> [String] {
        if let homeIDs { return homeIDs }
        let chosen = settings.values.homeApps.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var ids: [String]
        if chosen.count == 1 && chosen[0].lowercased() == "none" {
            ids = []
        } else if !chosen.isEmpty {
            ids = chosen
        } else {
            ids = system.defaultFavorites()
        }
        var seen = Set<String>()
        ids = ids.filter { seen.insert($0).inserted }
        homeIDs = ids
        return ids
    }

    public func forgetHomeApps() {
        homeIDs = nil
    }

    /// An empty setting means "work it out", so having no favorites at all is written
    /// as the word none.
    public func setHomeApps(_ ids: [String]) {
        settings.update { $0.homeApps = ids.isEmpty ? "none" : ids.joined(separator: ", ") }
        forgetHomeApps()
    }

    public func gridColumnCount() -> Int {
        max(4, min(12, settings.values.gridColumns))
    }

    public func setGridColumns(_ n: Int) {
        let columns = max(4, min(12, n))
        if columns == gridColumnCount() { return }
        settings.update { $0.gridColumns = columns }
    }

    /// What an app's name or identifier has to contain for its windows to be kept in
    /// the system's full screen.
    public func fullscreenAppNames() -> [String] {
        if let fullscreenNames { return fullscreenNames }
        let names = settings.values.fullscreenApps.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }.filter { !$0.isEmpty }
        fullscreenNames = names
        return names
    }

    // ----- for `wholescreen status` and the tests -----

    public func status() -> [String: Any] {
        let d = desktop!, v = view!
        func name(_ w: Win?) -> Any { w.map { d.title($0) } ?? NSNull() }
        var out: [String: Any] = [
            "active": d.active,
            "mode": d.mode.rawValue,
            "overlay": v.overlay?.rawValue ?? NSNull(),
            "split": d.active && d.isSplit,
            "focus": d.focus.rawValue,
            "left": name(d.left),
            "right": name(d.right),
            "prev": name(d.prev),
            "windows": d.active ? d.mru().map { d.title($0) } : [],
            "groups": state.data.groups.map { ["name": $0.name, "windows": $0.windows.count] as [String: Any] },
            "thoughts": state.data.thoughts.count,
            "ownFullscreen": d.active ? d.ownFullscreen().map { d.title($0) } : [],
            "bars": d.active ? d.windows().filter { d.barsShown($0) }.map { d.title($0) } : [],
            "problem": system.problem() ?? NSNull(),
        ]
        if v.overlay == .center {
            out["zone"] = v.ui.cc.zone.rawValue
            out["center"] = v.centerStatus()
        } else if v.overlay == .scratch {
            out["zone"] = v.ui.scratch.zone.rawValue
        } else if v.overlay == .ask {
            out["ask"] = v.askStatus()
        }
        if d.active { out["home"] = v.homeStatus() }
        return out
    }
}
