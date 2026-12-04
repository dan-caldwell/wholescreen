import Foundation

// Wholescreen's model of the session, and the code that makes the real windows
// match it.
//
// The model is the prototype's: one window on screen (`left`), or two side by side
// (`left` and `right`), the window before this one (`prev`), and a home screen. The
// windows are real, so the Mac stays the source of truth: when focus moves or a window
// appears or closes by any other means, the model follows.
//
// Nothing here draws anything. Controller reads this and calls back into it.

// After asking for a window, focus events for any other window are ignored for this
// long: they are the tail of the switch we just made, not the user.
private let settleMs = 400.0
// A window that appears this soon after launching something from the home screen or
// the search is the thing that was launched.
private let launchMs = 15000.0
// A sheet that appears this soon after closing a window is that window asking whether
// to save.
private let closingMs = 4000.0
// How long after entering before records of windows that are gone are forgotten.
private let pruneMs = 5000.0

/// An app on the home screen's first page.
public struct HomeApp {
    public let app: AppInfo
    public let favorite: Bool
}

/// Where the window a thought was jotted in is now.
public enum ThoughtSource {
    case none
    case gone
    case open(Win)
    case group(Group, Win)
}

/// What became of going back to where a thought was jotted.
public enum Followed {
    case there
    case note(String)
    case launched
    case pending
}

public final class Desktop: SystemDelegate {
    public enum Mode: String {
        case home, focus
    }

    unowned let session: Session
    var state: State { session.state }
    var system: System { session.system }
    var settings: Settings { session.settings.values }
    public var view: Controller!       // set by the session once both exist

    public private(set) var active = false
    public internal(set) var left: Win?         // the window on screen
    public internal(set) var right: Win?        // only set while split
    public internal(set) var focus: Side = .left
    public internal(set) var prev: Win?
    public internal(set) var mode: Mode = .home

    private var lastUsed: [Win: Double] = [:]
    public private(set) var parked: Set<Win> = []       // windows put away in a group
    private var wins: [Win] = []                        // adopted, in the order they were
    private var closing: [Win: Double] = [:]            // window -> when the user asked to close it
    private var hues: [String: Int] = [:]
    private var launchAt = 0.0
    private var expect: Win?
    private var expectUntil = 0.0
    private var settleTimer: Cancel?
    private var pruneTimer: Cancel?
    private var pageTimer: Cancel?
    var dirty = false
    private var apps: [AppInfo]?                        // every installed app, by name
    private var unfulled: Set<Win> = []                 // windows taken out of full screen to share a split
    private var bars: Set<Win> = []                     // windows that were asked to show their app's own bars
    private var wmWant: [Win: Bool] = [:]               // window -> the full screen state this desktop just asked for

    init(_ session: Session) {
        self.session = session
    }

    // ----- reading -----

    func has(_ w: Win?) -> Bool {
        guard let w else { return false }
        return wins.contains(w)
    }

    public var isSplit: Bool { left != nil && right != nil }

    public var current: Win? { focus == .right && right != nil ? right : left }

    public var visible: [Win] { [left, right].compactMap { $0 } }

    /// Open windows that are not put away, in the order they were opened.
    public func windows() -> [Win] {
        wins.filter { !parked.contains($0) }
    }

    public func used(_ w: Win) -> Double {
        lastUsed[w] ?? 0
    }

    /// Open windows, the one in front first, then most recently used.
    public func mru() -> [Win] {
        let cur = current, vis = visible
        func rank(_ w: Win) -> Int { w === cur ? 2 : vis.contains(w) ? 1 : 0 }
        return windows().enumerated().sorted { a, b in
            let ra = rank(a.element), rb = rank(b.element)
            if ra != rb { return ra > rb }
            let ua = used(a.element), ub = used(b.element)
            if ua != ub { return ua > ub }
            return a.offset < b.offset
        }.map { $0.element }
    }

    public func isIdle(_ w: Win, _ now: Double) -> Bool {
        now - used(w) > Double(settings.idleMinutes) * 60000
    }

    public func byID(_ id: UInt32) -> Win? {
        wins.first { $0.id == id }
    }

    public func title(_ w: Win) -> String {
        let title = w.title
        return title.isEmpty ? w.app.name : title
    }

    public func hue(_ app: AppInfo) -> Int {
        if let hue = hues[app.id] { return hue }
        let hue = (app.path != nil ? system.iconHue(app) : nil) ?? hashHue(app.id)
        hues[app.id] = hue
        return hue
    }

    public func windowsOf(_ appID: String) -> [Win] {
        mru().filter { $0.app.id == appID }
    }

    /// Every application's open windows, most recently used first.
    public func windowsByApp() -> [String: [Win]] {
        var out: [String: [Win]] = [:]
        for w in mru() { out[w.app.id, default: []].append(w) }
        return out
    }

    // ----- the home screen's apps -----

    /// The favorites that are installed, in the order they were put in.
    public func favorites() -> [HomeApp] {
        var out: [HomeApp] = []
        var seen = Set<String>()
        for id in session.homeAppIds() {
            guard let app = system.app(id), seen.insert(app.id).inserted else { continue }
            out.append(HomeApp(app: app, favorite: true))
        }
        return out
    }

    /// The home screen's first page: the favorites, then anything else that is running.
    public func homeApps() -> [HomeApp] {
        var out = favorites()
        var seen = Set(out.map { $0.app.id })
        for w in mru() where seen.insert(w.app.id).inserted {
            out.append(HomeApp(app: w.app, favorite: false))
        }
        return out
    }

    /// Everything that is installed, by name. Finding it all is too slow to do on every
    /// key, so it is kept until the installed apps change.
    public func allApps() -> [AppInfo] {
        if let apps { return apps }
        var seen = Set<String>()
        let found = system.installedApps().filter { seen.insert($0.id).inserted }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        apps = found
        return found
    }

    /// Favorites that are not installed (any more, or yet) keep their place at the end.
    private func saveFavorites(_ ids: [String]) {
        let missing = session.homeAppIds().filter { system.app($0) == nil }
        session.setHomeApps(ids + missing)
    }

    public func setFavorite(_ id: String, _ on: Bool) {
        var ids = favorites().map { $0.app.id }.filter { $0 != id }
        if on { ids.append(id) }
        saveFavorites(ids)
    }

    public func setFavorites(_ ids: [String]) {
        saveFavorites(ids)
    }

    /// Put a favorite at another place in the grid; the ones in between move up or down.
    public func moveFavorite(_ id: String, to: Int) {
        var ids = favorites().map { $0.app.id }
        guard let from = ids.firstIndex(of: id) else { return }
        ids.remove(at: from)
        ids.insert(id, at: max(0, min(ids.count, to)))
        saveFavorites(ids)
    }

    // ----- entering and leaving -----

    public func enter() {
        if active { return }
        if let problem = system.problem() {
            system.notify(problem)
            return
        }
        active = true
        state.data.active = true
        session.forgetHomeApps()
        apps = nil
        if settings.hideDockAndMenuBar, state.data.chrome == nil {
            // (If it is already on record, they were put away before and never given
            // back: what is there now is not how the user had them.)
            state.data.chrome = system.hideChrome()
        }
        if !state.data.held { state.data.held = system.holdNotifications(true) }
        system.delegate = self
        system.watch(true)
        let now = system.now()
        for (i, w) in system.windows().enumerated() {
            // How far back a window is stands in for how long ago it was used.
            if lastUsed[w] == nil { lastUsed[w] = now - Double(i) * 1000 }
            adopt(w)
        }
        // Records of windows that no longer exist are dropped a little later rather than
        // now: an app that is still starting has not shown all its windows yet, and one
        // that turns up a moment late must find its saved size and its group still there.
        pruneTimer = system.later(pruneMs) { [weak self] in
            guard let self, self.active else { return }
            self.pruneTimer = nil
            self.pruneState()
            self.view.queueSync()
        }

        let focused = system.focusedWindow()
        left = has(focused) && !parked.contains(focused!) ? focused : mru().first
        right = nil
        focus = .left
        prev = nil
        mode = .home
        view.build()
        dirty = true
        commit()
        state.save()
        session.onActive?(true)
    }

    /// Put everything back the way it was. `keepFlag` is for stopping that is not the
    /// user leaving (the app being quit to be started again), so that it comes back on.
    public func exit(keepFlag: Bool = false) {
        if !active { return }
        active = false
        view.destroy()
        system.watch(false)
        for timer in [settleTimer, pruneTimer, pageTimer] { timer?.cancel() }
        settleTimer = nil
        pruneTimer = nil
        pageTimer = nil
        // The Dock, the menu bar and a held Focus are given back whenever it stops, even
        // when it is to come back on: a run that is not followed by another must not
        // leave them put away. The next run puts them away again.
        if state.data.held { _ = system.holdNotifications(false) }
        state.data.held = false
        if let was = state.data.chrome { system.restoreChrome(was) }
        state.data.chrome = nil
        restoreWindows(staying: keepFlag)
        system.setBackdrop(under: nil)
        system.setDim(nil)
        bars.removeAll()
        wmWant.removeAll()
        apps = nil
        left = nil
        right = nil
        prev = nil
        wins.removeAll()
        parked.removeAll()
        lastUsed.removeAll()
        closing.removeAll()
        if !keepFlag { state.data.active = false }
        state.flush()
        session.onActive?(false)
    }

    // ----- notifications -----

    public var holdingNotifications: Bool { state.data.held }

    /// Turn the Focus that holds notifications on or off. Nil if there is none to turn.
    public func toggleHold() -> Bool? {
        let want = !state.data.held
        guard system.holdNotifications(want) else { return nil }
        state.data.held = want
        state.save()
        return want
    }

    // ----- adopting windows -----

    private func adopt(_ w: Win) {
        if wins.contains(w) { return }
        let key = String(w.id)
        if state.data.restore[key] == nil, let rect = w.frame {
            state.data.restore[key] = Saved(rect: rect, full: w.isFullscreen)
        }
        wins.append(w)
        if lastUsed[w] == nil { lastUsed[w] = system.now() }
        if groupOf(w) != nil { parked.insert(w) }
        if !w.isMinimized && !parked.contains(w) { fill(w, inFront: false) }
        state.save()
    }

    /// Whether the window is in full screen, or about to be.
    private func full(_ w: Win) -> Bool {
        wmWant[w] ?? w.isFullscreen
    }

    private func fill(_ w: Win, inFront: Bool) {
        if wantsOwnFullscreen(w) {
            if bars.contains(w) {
                unfulled.remove(w)
                if full(w) && inFront {
                    wmFullscreen(w, false)
                    setOurs(w, false)
                }
            } else if inFront || unfulled.contains(w) || isOurs(w) {
                // The first time it is in front, or back into the full screen that a
                // split took it out of.
                unfulled.remove(w)
                if !full(w) { wmFullscreen(w, true) }
                setOurs(w, true)
            }
        } else if unfulled.remove(w) != nil, !full(w) {
            wmFullscreen(w, true)
        }
        if full(w) { return }
        let area = system.workArea(of: w)
        if w.isResizable {
            w.setFrame(area)
        } else if let now = w.frame {
            // It cannot fill the screen, so it sits in the middle of it, over the backdrop.
            w.setFrame(Rect(x: area.x + ((area.w - now.w) / 2).rounded(), y: area.y + max(0, ((area.h - now.h) / 2).rounded()), w: now.w, h: now.h))
        }
    }

    private func place(_ w: Win, _ side: Side) {
        let area = system.workArea(of: w)
        let half = (area.w / 2).rounded(.down)
        if full(w) {
            unfulled.insert(w)
            wmFullscreen(w, false)
        }
        w.setFrame(Rect(x: side == .left ? area.x : area.x + half, y: area.y, w: side == .left ? half : area.w - half, h: area.h))
    }

    /// Ask for a full screen window, or an ordinary one, and note that it was this
    /// desktop asking: `fullscreenChanged` takes any other change to be the user's.
    private func wmFullscreen(_ w: Win, _ on: Bool) {
        if w.isFullscreen == on {
            wmWant[w] = nil
            return
        }
        wmWant[w] = on
        w.setFullscreen(on)
    }

    // ----- apps that are kept in the system's full screen -----

    // A browser only puts its tabs and toolbar away in full screen (Chrome, with "Always
    // Show Toolbar in Full Screen" unticked in its View menu). So a window of one of the
    // apps in the "full screen apps" setting is put there the first time it is in front.
    // Which windows that was done to is remembered, because leaving has to undo it.
    //
    // The bars are also where such an app keeps its menu, so they can be asked back for
    // one window (`toggleBars`, or leaving full screen by hand) and then stay until
    // they are sent away the same way. Half a split cannot be a full screen window, so
    // a window that shares one has its bars for as long as it does.

    public func wantsOwnFullscreen(_ w: Win) -> Bool {
        let names = session.fullscreenAppNames()
        if names.isEmpty { return false }
        let about = [w.app.name.lowercased(), w.app.id.lowercased()]
        return names.contains { name in about.contains { $0.contains(name) } }
    }

    private func isOurs(_ w: Win) -> Bool {
        state.data.fullscreened.contains(w.id)
    }

    private func setOurs(_ w: Win, _ on: Bool) {
        if state.data.fullscreened.contains(w.id) == on { return }
        if on { state.data.fullscreened.append(w.id) } else { state.data.fullscreened.removeAll { $0 == w.id } }
        state.save()
    }

    /// Windows this desktop put into full screen.
    public func ownFullscreen() -> [Win] {
        wins.filter { isOurs($0) }
    }

    public func barsShown(_ w: Win) -> Bool {
        bars.contains(w)
    }

    /// Show the app's own bars in this window, or put them away again, and go to it.
    public func toggleBars(_ w: Win) {
        guard has(w), wantsOwnFullscreen(w) else { return }
        if bars.remove(w) == nil { bars.insert(w) }
        show(w)
    }

    public func fullscreenChanged(_ w: Win) {
        guard active, has(w) else { return }
        let isFull = w.isFullscreen
        if let want = wmWant[w] {
            // The system doing what this desktop asked.
            if want == isFull { wmWant[w] = nil }
            return
        }
        guard wantsOwnFullscreen(w) else { return }
        // It went into full screen or came out of it by the user's hand (the green
        // button, or the app's own key). That is what they want for this window from
        // now on.
        if isFull { bars.remove(w) } else { bars.insert(w) }
        setOurs(w, isFull)
        if !isFull && visible.contains(w) {
            // The whole of the screen again, with its bars.
            dirty = true
            commit()
        }
    }

    /// Drop records of windows that no longer exist (they closed while this was not
    /// running to see it), and rebuild `parked` from the groups that survived.
    private func pruneState() {
        let alive = Set(wins.map { $0.id })
        state.data.fullscreened.removeAll { !alive.contains($0) }
        for t in state.data.thoughts {
            if let from = t.from, from.session == system.sessionID, !alive.contains(from.win) { from.closed = true }
        }
        state.data.restore = state.data.restore.filter { key, _ in UInt32(key).map(alive.contains) ?? false }
        parked.removeAll()
        for g in state.data.groups {
            g.windows.removeAll { !alive.contains($0.win) }
            for entry in g.windows {
                if let w = byID(entry.win) { parked.insert(w) }
            }
        }
        state.data.groups.removeAll { $0.windows.isEmpty }
        state.save()
    }

    /// `staying` is for stopping that is not the user leaving: the windows that were
    /// put into full screen stay there, on the record, for when the desktop comes back.
    private func restoreWindows(staying: Bool) {
        // Without Accessibility (taken away while it was on) nothing can be put back, and
        // the record is all there is of how the windows were: keep it for when it can.
        if let problem = system.problem() {
            system.log("could not put the windows back: \(problem)")
            return
        }
        let restore = state.data.restore
        let ours = Set(state.data.fullscreened)
        state.data.restore = [:]
        for w in wins {
            let key = String(w.id)
            let was = restore[key]
            if ours.contains(w.id) {
                if staying {
                    if let was { state.data.restore[key] = was }
                    continue
                }
                if !(was?.full ?? false) { w.setFullscreen(false) }
            } else if unfulled.contains(w) || (was?.full ?? false) {
                // Anything a split took out of full screen goes back into it.
                if !w.isFullscreen { w.setFullscreen(true) }
                continue
            }
            if let was, !was.full, !w.isMinimized, !parked.contains(w) { w.setFrame(was.rect) }
        }
        if !staying { state.data.fullscreened = [] }
        unfulled.removeAll()
    }

    // ----- following the real session -----

    public func windowCreated(_ w: Win) {
        guard active, !has(w) else { return }
        adopt(w)
        if parked.contains(w) {
            // One of a group's windows turning up late.
            view.queueSync()
            return
        }
        let launched = system.now() - launchAt < launchMs
        if launched || (mode == .focus && view.overlay == nil) {
            launchAt = 0
            show(w)
        } else {
            view.queueSync()
        }
    }

    /// "Save changes?" from a window that was asked to close from the control center:
    /// go to it, or it would be waiting unseen behind the layer.
    public func sheetAppeared(on w: Win) {
        guard active, has(w), let asked = closing[w], system.now() - asked < closingMs else { return }
        closing[w] = nil
        show(w)
    }

    public func focusChanged() {
        guard active, let w = system.focusedWindow() else { return }
        if !has(w) { adopt(w) }
        let now = system.now()
        if now < expectUntil && w !== expect { return }
        lastUsed[w] = now

        if w === left || w === right {
            let side: Side = w === left ? .left : .right
            if isSplit && side != focus {
                focus = side
                syncDim()
                view.queueSync()
            }
            return
        }
        // Something else took focus: an app raised one of its windows, or Cmd+Tab.
        let launched = now - launchAt < launchMs
        if (mode != .focus || view.overlay != nil) && !launched { return }
        launchAt = 0
        if parked.contains(w) { unpark(w) }
        show(w)
    }

    public func titleChanged(_ w: Win) {
        // Some windows retitle themselves many times a second.
        if active, view.showing { view.queueSync() }
    }

    public func windowGone(_ w: Win) {
        guard active, let at = wins.firstIndex(of: w) else { return }
        wins.remove(at: at)
        lastUsed[w] = nil
        closing[w] = nil
        parked.remove(w)
        unfulled.remove(w)
        bars.remove(w)
        wmWant[w] = nil
        view.forget(w)

        state.data.fullscreened.removeAll { $0 == w.id }
        // A closed window's number may be handed to a later one, so a thought has to be
        // told that its window is gone.
        for t in state.data.thoughts {
            if let from = t.from, from.win == w.id, from.session == system.sessionID { from.closed = true }
        }
        state.data.restore[String(w.id)] = nil
        for g in state.data.groups { g.windows.removeAll { $0.win == w.id } }
        state.data.groups.removeAll { $0.windows.isEmpty }
        state.save()

        leave(w)
        commit()
    }

    /// Take a window out of the picture (it closed, or it was put away) and decide what
    /// is on screen instead.
    private func leave(_ w: Win) {
        if prev === w { prev = nil }
        if right === w {
            right = nil
            focus = .left
            dirty = true
        } else if left === w {
            if right != nil {
                left = right
                right = nil
                focus = .left
            } else {
                let next = has(prev) && !parked.contains(prev!) ? prev : mru().first { $0 !== w }
                left = next
                if next === prev { prev = nil }
                if next == nil { mode = .home }
            }
            dirty = true
        }
    }

    public func screensChanged() {
        guard active else { return }
        view.rebuild()
        dirty = true
        commit()
    }

    public func appsChanged() {
        apps = nil
        session.forgetHomeApps()
        if active { view.queueSync() }
    }

    // ----- making the windows match -----

    /// Called after anything that may have changed the model.
    public func commit() {
        if !active { return }
        view.sync()
        if dirty {
            dirty = false
            arrange()
        }
    }

    private func arrange() {
        let split = isSplit
        for w in visible where w.isMinimized { w.setMinimized(false) }
        // Whether the window on screen is what the user is looking at, with no layer
        // of this desktop's over it.
        let inFront = mode == .focus && view.overlay == nil
        if split {
            place(left!, .left)
            place(right!, .right)
        } else if let left {
            fill(left, inFront: inFront)
        }
        syncDim()

        let cur = current
        let other = split ? (cur === left ? right : left) : nil
        if let cur, inFront {
            expectFocus(cur)
            system.front([other, cur].compactMap { $0 })
        }
        system.setBackdrop(under: other ?? cur)
    }

    private func expectFocus(_ w: Win) {
        expect = w
        expectUntil = system.now() + settleMs
        settleTimer?.cancel()
        // Once things have settled, if focus ended up somewhere else, follow it.
        settleTimer = system.later(settleMs + 50) { [weak self] in
            self?.settleTimer = nil
            self?.focusChanged()
        }
    }

    /// The only focus indicator in a split: the other pane dims.
    private func syncDim() {
        system.setDim(isSplit ? (focus == .left ? right : left) : nil)
    }

    // ----- the prototype's verbs -----

    /// Bring a window to the front, full screen (or just move focus to it when it is
    /// already one of the two panes of a split).
    public func show(_ w: Win) {
        guard has(w) else { return }
        if parked.contains(w) { unpark(w) }
        if isSplit && (w === left || w === right) {
            focus = w === left ? .left : .right
        } else {
            if let cur = current, cur !== w { prev = cur }
            left = w
            right = nil
            focus = .left
        }
        lastUsed[w] = system.now()
        mode = .focus
        view.overlay = nil
        dirty = true
        commit()
    }

    /// Put a window beside the current one. On a window that is already one of the two
    /// panes it does the opposite and makes that pane full screen. Returns a sentence
    /// when there is nothing to do.
    public func splitWith(_ w: Win) -> String? {
        guard has(w) else { return nil }
        guard let cur = current else {
            show(w)
            return nil
        }
        if isSplit {
            if w === left || w === right {
                prev = w === left ? right : left
                left = w
                right = nil
                focus = .left
            } else if focus == .left {
                right = w
                focus = .right
            } else {
                left = w
                focus = .left
            }
        } else {
            if w === cur { return "Choose another window" }
            // (A full screen window says it cannot be resized, whatever it could do once
            // it is taken out of full screen to be given its half.)
            func fits(_ win: Win) -> Bool { win.isResizable || win.isFullscreen }
            if !fits(w) || !fits(cur) { return "That window cannot be resized" }
            left = cur
            right = w
            focus = .right
        }
        lastUsed[w] = system.now()
        mode = .focus
        view.overlay = nil
        dirty = true
        commit()
        return nil
    }

    /// The quick toggle: across the split, or back to the window before this one.
    public func flip() {
        if mode == .home {
            if left != nil {
                mode = .focus
                lastUsed[current!] = system.now()
            }
        } else if isSplit {
            focus = focus == .left ? .right : .left
            lastUsed[current!] = system.now()
        } else if let prev, has(prev), !parked.contains(prev) {
            view.overlay = nil
            show(prev)
            return
        }
        view.overlay = nil
        dirty = true
        commit()
    }

    public func goHome() {
        session.forgetHomeApps()
        mode = .home
        view.overlay = nil
        commit()
    }

    /// Ask the window to close. It is the application's answer (the window going away)
    /// that changes the model, since it may ask about unsaved work instead.
    public func closeWin(_ w: Win) {
        guard has(w) else { return }
        closing[w] = system.now()
        w.close()
    }

    // ----- launching -----

    public func noteLaunch() {
        launchAt = system.now()
    }

    /// Go to the app: its most recent window, or start it.
    public func openApp(_ app: AppInfo) -> Bool {
        if let existing = windowsOf(app.id).first {
            show(existing)
            return true
        }
        guard app.path != nil else { return false }
        noteLaunch()
        return system.launch(app, newWindow: false)
    }

    public func newWindowFor(_ app: AppInfo) -> Bool {
        guard app.path != nil else { return false }
        noteLaunch()
        // An app with no window open is asked to open, which gives it one; asking it
        // for another on top of that would make two.
        return system.launch(app, newWindow: !windowsOf(app.id).isEmpty)
    }

    /// The app if the window belongs to a web browser.
    public func browserOf(_ w: Win?) -> AppInfo? {
        guard let w, w.app.path != nil, system.isBrowser(w.app) else { return nil }
        return w.app
    }

    /// The browser window on screen, if that is what is on screen.
    public func browserHere() -> Win? {
        guard mode == .focus, let w = current, browserOf(w) != nil else { return nil }
        return w
    }

    /// Go to a web address. With a browser on screen it opens there: a running browser
    /// shows an address it is handed in the window that was last in front. Otherwise, or
    /// when asked to, it gets a browser window of its own, rather than turning up in
    /// whichever browser window happened to be used last.
    public func openUri(_ uri: String, newWindow: Bool = false) {
        noteLaunch()
        let here = newWindow ? nil : browserHere()
        system.open(uri: uri, in: here.flatMap { browserOf($0) }, newWindow: here == nil)
    }

    public func searchWeb(_ text: String, newWindow: Bool = false) {
        let template = settings.searchURL.isEmpty ? "https://duckduckgo.com/?q=%s" : settings.searchURL
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.~")
        let query = text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
        openUri(template.replacingOccurrences(of: "%s", with: query), newWindow: newWindow)
    }

    // ----- groups -----

    /// What "save a group" takes when nothing is marked: the windows that are not on
    /// screen and have sat idle. If none are idle, everything not on screen.
    public func suggestMarks() -> [Win] {
        let vis = visible
        let rest = windows().filter { !vis.contains($0) }
        let now = system.now()
        let idle = rest.filter { isIdle($0, now) }
        return idle.isEmpty ? rest : idle
    }

    public func defaultGroupName() -> String {
        let now = Date(timeIntervalSince1970: system.now() / 1000)
        let hour = Calendar.current.component(.hour, from: now)
        let part = hour < 5 ? "night" : hour < 12 ? "morning" : hour < 17 ? "afternoon" : hour < 21 ? "evening" : "night"
        let weekday = DateFormatter()
        weekday.dateFormat = "EEEE"
        let base = "\(weekday.string(from: now)) \(part)"
        let taken = Set(state.data.groups.map { $0.name })
        if !taken.contains(base) { return base }
        var n = 2
        while taken.contains("\(base) \(n)") { n += 1 }
        return "\(base) \(n)"
    }

    /// Real windows cannot be closed and reopened where they were, so a group's windows
    /// stay running: they are minimized and left out of every list until restored.
    @discardableResult
    public func saveGroup(_ name: String, _ members: [Win]) -> Int {
        let members = members.filter { has($0) && !parked.contains($0) }
        if members.isEmpty { return 0 }
        state.data.groups.insert(Group(id: state.nextId("g"), name: name, at: system.now(),
                                       windows: members.map { GroupWindow(win: $0.id, title: title($0), app: $0.app.id) }), at: 0)
        for w in members {
            parked.insert(w)
            leave(w)
            w.setMinimized(true)
        }
        state.save()
        dirty = true
        commit()
        return members.count
    }

    private func unpark(_ w: Win) {
        parked.remove(w)
        for g in state.data.groups { g.windows.removeAll { $0.win == w.id } }
        state.data.groups.removeAll { $0.windows.isEmpty }
        state.save()
    }

    public func groupWindows(_ group: Group) -> [Win] {
        group.windows.compactMap { byID($0.win) }
    }

    /// Bring a group's windows back (or just one of them) and go to the first.
    public func restoreGroup(_ group: Group, only: Win? = nil) {
        let back = groupWindows(group).filter { only == nil || $0 === only }
        guard let first = back.first else { return }
        let now = system.now()
        for (i, w) in back.enumerated() {
            unpark(w)
            lastUsed[w] = now - Double(i)
            if w !== first, w.isMinimized {
                w.setMinimized(false)
                fill(w, inFront: false)
            }
        }
        show(first)
    }

    /// Forgetting a group hands its windows back to the list; nothing is closed.
    public func deleteGroup(_ group: Group) {
        for w in groupWindows(group) { parked.remove(w) }
        state.data.groups.removeAll { $0 === group }
        state.save()
    }

    public func groupOf(_ w: Win) -> Group? {
        state.data.groups.first { $0.windows.contains { $0.win == w.id } }
    }

    // ----- scratchpad -----

    public func sourceNow() -> Source? {
        guard mode == .focus, let w = current else { return nil }
        return describe(w)
    }

    /// What a window is, to find it or its page again later.
    public func describe(_ w: Win) -> Source {
        Source(win: w.id, session: system.sessionID, app: w.app.name, appID: w.app.id, title: title(w), browser: browserOf(w) != nil)
    }

    public func addThought(_ text: String, from: Source?) {
        let thought = Thought(id: state.nextId("t"), text: text, at: system.now(), from: from)
        state.data.thoughts.insert(thought, at: 0)
        state.save()
        // A browser window moves on to other pages, so the page's address is kept too.
        // It arrives a moment later.
        if let from, canFindPage(from) {
            pageAddress(from) { [weak self] uri in
                guard let uri else { return }
                from.uri = uri
                self?.state.save()
            }
        }
    }

    /// Whether the address of the page a thought was jotted on can be asked for.
    func canFindPage(_ from: Source?) -> Bool {
        guard let from, settings.pageAddresses, !privateWindow.matches(from.title) else { return false }
        return from.browser ?? false
    }

    /// The address of the page a browser window is showing, asked of the browser.
    func pageAddress(_ from: Source, _ done: @escaping (String?) -> Void) {
        system.pageAddress(appID: from.appID, title: pageTitle(from.title)) { uri in
            done(uri.flatMap { $0.hasPrefix("http://") || $0.hasPrefix("https://") ? $0 : nil })
        }
    }

    public func removeThought(_ thought: Thought) {
        state.data.thoughts.removeAll { $0 === thought }
        state.save()
    }

    public func toggleThought(_ thought: Thought) {
        thought.done.toggle()
        state.save()
    }

    public func openThoughts() -> [Thought] {
        state.data.thoughts.filter { !$0.done }
    }

    /// Waiting thoughts first, newest on top; ticked ones sink to the bottom.
    public func thoughtsSorted() -> [Thought] {
        state.data.thoughts.enumerated().sorted { a, b in
            if a.element.done != b.element.done { return !a.element.done }
            if a.element.at != b.element.at { return a.element.at > b.element.at }
            return a.offset < b.offset
        }.map { $0.element }
    }

    /// Where the window a thought was jotted in is now.
    public func thoughtSource(_ thought: Thought) -> ThoughtSource {
        guard let from = thought.from else { return .none }
        guard from.session == system.sessionID, !(from.closed ?? false), let w = byID(from.win) else { return .gone }
        if parked.contains(w), let group = groupOf(w) { return .group(group, w) }
        return .open(w)
    }

    /// Go back to where a thought was jotted: to its window while that is still showing
    /// what it showed then, and otherwise, for a browser, to the page. The page opens in
    /// the window if it is still there (it has moved on to something else), or wherever
    /// an address goes if it has been closed.
    ///
    /// When the address has to be asked for first the answer is `.pending`, and `later`
    /// is then called with one of the others.
    public func followThought(_ thought: Thought, later: @escaping (Followed) -> Void) -> Followed {
        guard let from = thought.from else { return .note("No window") }
        var window: Win?
        switch thoughtSource(thought) {
        case .none:
            return .note("No window")
        case let .group(group, w):
            restoreGroup(group, only: w)
            return .there
        case let .open(w):
            window = w
        case .gone:
            window = nil
        }
        let go: (String?) -> Followed = { [weak self] uri in
            guard let self else { return .there }
            let there = window != nil && self.has(window)
            if there { self.show(window!) }
            guard let uri else { return there ? .there : .note("Window closed") }
            if !there {
                self.openUri(uri)
                return .launched
            }
            // An address opens in the browser on screen, which is now this window. A
            // browser with several windows puts it in the one it was last told was in
            // front, so it is given a moment to hear that this is the one.
            self.pageTimer?.cancel()
            self.pageTimer = self.system.later(250) { [weak self] in
                guard let self, self.active else { return }
                self.pageTimer = nil
                if self.current === window && self.mode == .focus { self.openUri(uri) }
            }
            return .there
        }
        if (window != nil && samePage(title(window!), from.title)) || !canFindPage(from) { return go(nil) }
        if let uri = from.uri { return go(uri) }
        // Jotted before the browser could say where it was. It can only say where its
        // windows are now, but one of them may still be on that page.
        pageAddress(from) { [weak self] uri in
            guard let self, self.active, self.state.data.thoughts.contains(where: { $0 === thought }) else { return }
            if let uri {
                from.uri = uri
                self.state.save()
            }
            later(go(uri))
        }
        return .pending
    }
}
