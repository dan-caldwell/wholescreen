import Foundation

// A Mac that is only pretend: windows that are rows in a list, a clock that moves when
// it is told to. The tests drive the model and the keys with it, and `wholescreen
// demo` shows the layers over it, so that they can be tried (and looked at) without
// handing the real desktop over.

public final class FakeWin: Win {
    unowned let system: FakeSystem
    public var name: String
    public var owner: AppInfo
    public var fullscreen = false
    public var minimized = false
    public var resizable = true
    public var rect: Rect
    /// Asks about unsaved work instead of closing.
    public var asksBeforeClosing = false

    init(system: FakeSystem, id: UInt32, title: String, app: AppInfo, rect: Rect) {
        self.system = system
        name = title
        owner = app
        self.rect = rect
        super.init(id: id)
    }

    override public var title: String { name }
    override public var app: AppInfo { owner }
    override public var isFullscreen: Bool { fullscreen }
    override public var isMinimized: Bool { minimized }
    override public var isResizable: Bool { resizable }
    override public var frame: Rect? { rect }

    override public func setFrame(_ rect: Rect) {
        system.did("frame \(name) \(Int(rect.x)),\(Int(rect.y)) \(Int(rect.w))x\(Int(rect.h))")
        self.rect = rect
    }

    override public func setFullscreen(_ on: Bool) {
        system.did("fullscreen \(name) \(on)")
        // The real thing takes a moment, and says so when it is done.
        system.later(100) { [weak self] in
            guard let self, self.fullscreen != on else { return }
            self.fullscreen = on
            self.system.delegate?.fullscreenChanged(self)
        }
    }

    override public func setMinimized(_ on: Bool) {
        system.did("minimize \(name) \(on)")
        minimized = on
    }

    override public func close() {
        system.did("close \(name)")
        system.later(50) { [weak self] in
            guard let self else { return }
            if self.asksBeforeClosing { self.system.delegate?.sheetAppeared(on: self) } else { self.system.remove(self) }
        }
    }
}

public final class FakeSystem: System {
    public weak var delegate: SystemDelegate?
    public var sessionID = "fake-session"

    // ----- time -----

    /// With this set, time is the real clock's and `later` really waits (the demo).
    public var realTime: ((Double, @escaping () -> Void) -> Void)?
    public var time = 1_780_000_000_000.0
    private var timers: [(at: Double, seq: Int, cancel: Cancel, fn: () -> Void)] = []
    private var seq = 0

    public func now() -> Double {
        realTime != nil ? Date().timeIntervalSince1970 * 1000 : time
    }

    @discardableResult
    public func later(_ ms: Double, _ fn: @escaping () -> Void) -> Cancel {
        let cancel = Cancel()
        if let realTime {
            realTime(ms) { if !cancel.cancelled { fn() } }
            return cancel
        }
        seq += 1
        timers.append((time + ms, seq, cancel, fn))
        return cancel
    }

    /// Let this much time pass, running everything that falls due on the way.
    public func advance(_ ms: Double = 0) {
        let until = time + ms
        while let next = timers.filter({ $0.at <= until }).min(by: { ($0.at, $0.seq) < ($1.at, $1.seq) }) {
            timers.removeAll { $0.seq == next.seq }
            time = max(time, next.at)
            if !next.cancel.cancelled { next.fn() }
        }
        time = until
    }

    // ----- what was asked of it -----

    public private(set) var done: [String] = []
    public var messages: [String] = []

    func did(_ what: String) {
        done.append(what)
    }

    /// Everything asked of it since the last time this was called.
    public func take() -> [String] {
        defer { done = [] }
        return done
    }

    public func log(_ text: String) {}

    public func notify(_ text: String) {
        messages.append(text)
    }

    public var trouble: String?

    public func problem() -> String? {
        trouble
    }

    // ----- windows -----

    public private(set) var all: [FakeWin] = []     // the one in front first
    public var focused: FakeWin?
    public var area = Rect(x: 0, y: 0, w: 1440, h: 900)
    public private(set) var watching = false
    public private(set) var backdrop: Win?
    public private(set) var dimmed: Win?
    private var nextID: UInt32 = 100

    public init() {}

    /// A new window, in front and with the keyboard, as one is when an app opens it.
    @discardableResult
    public func open(_ title: String, app: AppInfo, announce: Bool = true) -> FakeWin {
        nextID += 1
        let w = FakeWin(system: self, id: nextID, title: title, app: app, rect: Rect(x: 120, y: 80, w: 900, h: 600))
        all.insert(w, at: 0)
        focused = w
        if announce && watching {
            delegate?.windowCreated(w)
            later(10) { [weak self] in self?.delegate?.focusChanged() }
        }
        return w
    }

    public func remove(_ w: FakeWin) {
        all.removeAll { $0 === w }
        if focused === w { focused = all.first { !$0.minimized } }
        if watching { delegate?.windowGone(w) }
    }

    /// The user going to a window by some means of their own (a click, Cmd+Tab).
    public func userFocus(_ w: FakeWin) {
        all.removeAll { $0 === w }
        all.insert(w, at: 0)
        focused = w
        if watching { delegate?.focusChanged() }
    }

    public func watch(_ on: Bool) {
        watching = on
    }

    public func windows() -> [Win] {
        all
    }

    public func focusedWindow() -> Win? {
        focused
    }

    public func workArea(of w: Win) -> Rect {
        area
    }

    public func front(_ wins: [Win]) {
        did("front " + wins.map { $0.title }.joined(separator: " > "))
        for w in wins {
            guard let w = w as? FakeWin else { continue }
            all.removeAll { $0 === w }
            all.insert(w, at: 0)
            focused = w
        }
        later(10) { [weak self] in
            if self?.watching ?? false { self?.delegate?.focusChanged() }
        }
    }

    public func setBackdrop(under w: Win?) {
        backdrop = w
    }

    public func setDim(_ w: Win?) {
        dimmed = w
    }

    public var chrome = Chrome(dock: false, menuBar: false)

    public func hideChrome() -> Chrome? {
        did("hide dock and menu bar")
        let was = chrome
        chrome = Chrome(dock: true, menuBar: true)
        return was
    }

    public func restoreChrome(_ was: Chrome) {
        did("restore dock and menu bar")
        chrome = was
    }

    public var canHold = false
    public private(set) var holding = false

    public func holdNotifications(_ on: Bool) -> Bool {
        guard canHold else { return false }
        holding = on
        return true
    }

    // ----- apps -----

    public var apps: [AppInfo] = []
    public var docked: [String] = []
    public var browsers: Set<String> = []
    /// What a launched app's first window is called. Without an entry, nothing opens.
    public var opens: [String: String] = [:]

    public func installedApps() -> [AppInfo] {
        apps
    }

    public func app(_ id: String) -> AppInfo? {
        apps.first { $0.id == id }
    }

    public func defaultFavorites() -> [String] {
        docked
    }

    public func isRunning(_ app: AppInfo) -> Bool {
        all.contains { $0.owner == app }
    }

    public func launch(_ app: AppInfo, newWindow: Bool) -> Bool {
        did("launch \(app.id)\(newWindow ? " new window" : "")")
        if let title = opens[app.id] {
            later(300) { [weak self] in self?.open(title, app: app) }
        }
        return true
    }

    public func isBrowser(_ app: AppInfo) -> Bool {
        browsers.contains(app.id)
    }

    public func open(uri: String, in browser: AppInfo?, newWindow: Bool) {
        did("open \(uri)\(browser.map { " in \($0.name)" } ?? "")\(newWindow ? " new window" : "")")
        if let browser, !newWindow, let w = all.first(where: { $0.owner == browser }) {
            later(200) { [weak self] in
                w.name = uri
                self?.delegate?.titleChanged(w)
            }
        } else if let browser = browser ?? apps.first(where: { browsers.contains($0.id) }) {
            later(300) { [weak self] in self?.open(uri, app: browser) }
        }
    }

    public func iconHue(_ app: AppInfo) -> Int? {
        nil
    }

    // ----- what a window is showing -----

    /// Page title -> address, for the browsers' windows.
    public var pages: [String: String] = [:]
    public var answer = "It is a window."
    public var answerProblem: String?
    public private(set) var asked: [Question] = []
    public private(set) var clipboard = ""

    public func pageAddress(appID: String, title: String, done: @escaping (String?) -> Void) {
        later(20) { [weak self] in done(self?.pages[title]) }
    }

    public func pageText(uri: String, title: String, done: @escaping (String?) -> Void) {
        later(20) { done("The text of \(title).") }
    }

    public func picture(of w: Win, longest: Int, done: @escaping (String?) -> Void) {
        later(5) { done("cGljdHVyZQ==") }
    }

    public func selectAll(_ w: Win, done: @escaping (String?) -> Void) {
        did("select all \(w.title)")
        later(400) { done("Everything on \(w.title).") }
    }

    public func ask(_ about: Question, model: String, command: String, heard: @escaping (String) -> Void,
                    done: @escaping (String, String?) -> Void) -> () -> Void {
        asked.append(about)
        var stopped = false
        let words = answer.split(separator: " ").map(String.init)
        var said = ""
        for (i, word) in words.enumerated() {
            later(Double(i + 1) * 60) {
                guard !stopped else { return }
                said += (said.isEmpty ? "" : " ") + word
                heard(said)
            }
        }
        later(Double(words.count + 1) * 60) { [weak self] in
            guard !stopped else { return }
            let problem = self?.answerProblem
            done(problem == nil ? said : "", problem)
        }
        return { stopped = true }
    }

    public func copy(_ text: String) {
        clipboard = text
    }

    // ----- the rest -----

    public func playPause() -> Bool {
        did("play/pause")
        return true
    }

    public func power() {
        did("power")
    }

    public var charge = ""

    public func battery() -> String {
        charge
    }
}

extension FakeSystem {
    /// A handful of apps and windows to look at.
    public static func demo() -> FakeSystem {
        let system = FakeSystem()
        func app(_ id: String, _ name: String, _ path: String) -> AppInfo { AppInfo(id: id, name: name, path: path) }
        let safari = app("com.apple.Safari", "Safari", "/Applications/Safari.app")
        let mail = app("com.apple.mail", "Mail", "/System/Applications/Mail.app")
        let notes = app("com.apple.Notes", "Notes", "/System/Applications/Notes.app")
        let terminal = app("com.apple.Terminal", "Terminal", "/System/Applications/Utilities/Terminal.app")
        let music = app("com.apple.Music", "Music", "/System/Applications/Music.app")
        let calendar = app("com.apple.iCal", "Calendar", "/System/Applications/Calendar.app")
        let maps = app("com.apple.Maps", "Maps", "/System/Applications/Maps.app")
        let photos = app("com.apple.Photos", "Photos", "/System/Applications/Photos.app")
        let finder = app("com.apple.finder", "Finder", "/System/Library/CoreServices/Finder.app")
        let preview = app("com.apple.Preview", "Preview", "/System/Applications/Preview.app")
        let settings = app("com.apple.systempreferences", "System Settings", "/System/Applications/System Settings.app")
        let textEdit = app("com.apple.TextEdit", "TextEdit", "/System/Applications/TextEdit.app")
        let quickTime = app("com.apple.QuickTimePlayerX", "QuickTime Player", "/System/Applications/QuickTime Player.app")
        let monitor = app("com.apple.ActivityMonitor", "Activity Monitor", "/System/Applications/Utilities/Activity Monitor.app")
        system.apps = [safari, mail, notes, terminal, music, calendar, maps, photos, finder, preview, settings, textEdit, quickTime, monitor]
        system.docked = [safari.id, mail.id, notes.id, terminal.id, music.id, calendar.id, quickTime.id, monitor.id, settings.id]
        system.browsers = [safari.id]
        system.opens = Dictionary(uniqueKeysWithValues: system.apps.map { ($0.id, $0.name) })
        system.pages = ["Swift.org": "https://www.swift.org/"]
        system.charge = "82%"
        system.answer = "This is the demo, so nothing was sent anywhere. With a real window in front, a picture of it goes to Claude Code along with your question, and the answer appears here a few words at a time."
        system.open("Downloads", app: finder)
        system.open("Trip to Lisbon", app: notes)
        system.open("Inbox (3)", app: mail)
        system.open("zsh", app: terminal)
        system.open("Swift.org", app: safari)
        return system
    }
}
