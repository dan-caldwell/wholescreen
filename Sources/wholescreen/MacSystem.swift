import AppKit
import ApplicationServices
import Carbon
import IOKit.ps
import WholescreenCore

// The Mac, as Wholescreen's model sees it (WholescreenCore's System): which windows
// there are and which has the keyboard, by way of the Accessibility API, and the means
// to arrange them. What a window is showing (Pages.swift, Capture.swift) and asking
// Claude about it (Claude.swift) are in files of their own.

private struct Watched {
    let app: NSRunningApplication
    let element: AXUIElement
    let info: AppInfo
    var observer: AXObserver?
}

// What an application is asked to say about itself, and about each of its windows.
private let appNotifications = [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification,
                                kAXSheetCreatedNotification, kAXApplicationShownNotification]
private let windowNotifications = [kAXUIElementDestroyedNotification, kAXTitleChangedNotification, kAXWindowMiniaturizedNotification,
                                   kAXWindowDeminiaturizedNotification, kAXWindowResizedNotification]

final class MacSystem: System {
    weak var delegate: SystemDelegate?
    /// The settings, for the few things here that depend on them.
    var settings: () -> Settings = { Settings() }
    /// Something to tell the user, when there is no layer up to say it on.
    var onNotify: ((String) -> Void)?
    /// The layers' own window, which is never one of the windows arranged here.
    var isOverlayKey: () -> Bool = { false }
    /// Called with true when another program has been asked something and has not
    /// answered for a while, and with false once it has. The first time this app
    /// speaks to a program, macOS asks the user whether it may, and waits; the layers
    /// have to get out of the way of that question, or it is asked where nobody can
    /// see it.
    var onAsking: ((Bool) -> Void)?

    let capture = Capture()
    lazy var pages: Pages = {
        let pages = Pages()
        pages.osascript = { [unowned self] source, done in self.osascript(source, done: done) }
        return pages
    }()

    private var watched: [pid_t: Watched] = [:]
    private var wins: [AXWin] = []
    private var watching = false
    private var observers: [NSObjectProtocol] = []
    private var lastFocused: AXWin?
    private var installed: [AppInfo]?
    private var byID: [String: AppInfo] = [:]
    private var browsers: [String: Bool] = [:]
    private var backdrop: NSPanel?
    private var dim: NSPanel?
    private var dimmed: AXWin?
    private var batteryText = ""
    private var batteryAt = 0.0
    private var folders: [DispatchSourceFileSystemObject] = []
    private var foldersChanged: Cancel?
    private var asking = 0

    // ----- the plain things -----

    lazy var sessionID: String = {
        var boot = timeval()
        var size = MemoryLayout<timeval>.size
        var name = [CTL_KERN, KERN_BOOTTIME]
        sysctl(&name, 2, &boot, &size, nil, 0)
        let login = (CGSessionCopyCurrentDictionary() as? [String: Any])?["kCGSSessionIDKey"] as? Int ?? 0
        return "\(boot.tv_sec)/\(login)"
    }()

    func now() -> Double {
        Date().timeIntervalSince1970 * 1000
    }

    @discardableResult
    func later(_ ms: Double, _ fn: @escaping () -> Void) -> Cancel {
        let cancel = Cancel()
        DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000) {
            if !cancel.cancelled { fn() }
        }
        return cancel
    }

    func log(_ text: String) {
        if Journal.isOpen { Journal.write(text) } else { NSLog("wholescreen: %@", text) }
    }

    func notify(_ text: String) {
        log(text)
        onNotify?(text)
    }

    func problem() -> String? {
        AXIsProcessTrusted() ? nil : "Wholescreen arranges other apps' windows, which macOS only lets it do with Accessibility access."
    }

    // ----- following the session -----

    func watch(_ on: Bool) {
        if on == watching { return }
        watching = on
        let center = NSWorkspace.shared.notificationCenter
        if !on {
            for token in observers {
                center.removeObserver(token)
                NotificationCenter.default.removeObserver(token)
            }
            observers = []
            for (_, entry) in watched {
                if let observer = entry.observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
            }
            watched = [:]
            for w in wins { w.forget() }
            wins = []
            lastFocused = nil
            watchFolders(false)
            return
        }
        installed = nil
        watchFolders(true)
        // No application is waited on for longer than this, here or anywhere: one that
        // has stopped answering must not stop the desktop with it.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1)
        // (The windows that are already there are the model's to ask for, in the order
        // they are stacked; only the ones that come later are announced.)
        for app in NSWorkspace.shared.runningApplications { add(app, announce: false) }
        observers.append(center.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.add(app, announce: true)
        })
        observers.append(center.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            self?.remove(app.processIdentifier)
        })
        observers.append(center.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
            self?.delegate?.focusChanged()
        })
        // Going to another space is how windows there are first seen: an application
        // only lists the windows on the space in front.
        observers.append(center.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.later(300) { self?.sweep() }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            self?.delegate?.screensChanged()
        })
    }

    /// An app put into one of the Applications folders, or taken out of one, while the
    /// desktop is on: the home screen and the search should know of it without the
    /// desktop being left and entered again.
    private func watchFolders(_ on: Bool) {
        folders.forEach { $0.cancel() }
        folders = []
        foldersChanged?.cancel()
        guard on else { return }
        for path in ["/Applications", FileManager.default.homeDirectoryForCurrentUser.path + "/Applications"] {
            let folder = Darwin.open(path, O_EVTONLY)
            guard folder >= 0 else { continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: folder, eventMask: [.write, .rename, .delete], queue: .main)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                // An install is many changes; look once they have stopped coming.
                self.foldersChanged?.cancel()
                self.foldersChanged = self.later(2000) { [weak self] in
                    guard let self, self.watching else { return }
                    self.installed = nil
                    self.byID = [:]
                    self.browsers = [:]
                    self.delegate?.appsChanged()
                }
            }
            source.setCancelHandler { Darwin.close(folder) }
            source.resume()
            folders.append(source)
        }
    }

    /// Start listening to an application. One that has only just started may not be
    /// ready to be listened to, so this tries again for a while.
    private func add(_ app: NSRunningApplication, announce: Bool, _ tries: Int = 0) {
        let pid = app.processIdentifier
        guard watching, pid > 0, pid != getpid(), watched[pid] == nil, !app.isTerminated else { return }
        if app.activationPolicy != .regular {
            // (An app is "prohibited" for a moment while it starts.)
            if tries < 8 && app.activationPolicy == .prohibited && !app.isFinishedLaunching { later(500) { [weak self] in self?.add(app, announce: true, tries + 1) } }
            return
        }
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 1)
        var observer: AXObserver?
        let created = AXObserverCreate(pid, { _, element, notification, context in
            guard let context else { return }
            Unmanaged<MacSystem>.fromOpaque(context).takeUnretainedValue().heard(notification as String, from: element)
        }, &observer)
        guard created == .success, let observer else {
            if tries < 8 { later(500) { [weak self] in self?.add(app, announce: true, tries + 1) } }
            return
        }
        let context = Unmanaged.passUnretained(self).toOpaque()
        var listening = false
        for name in appNotifications {
            let result = AXObserverAddNotification(observer, element, name as CFString, context)
            if result == .success || result == .notificationAlreadyRegistered { listening = true }
        }
        guard listening else {
            if tries < 8 { later(500) { [weak self] in self?.add(app, announce: true, tries + 1) } }
            return
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        watched[pid] = Watched(app: app, element: element, info: info(for: app), observer: observer)
        for found in element.elements(kAXWindowsAttribute) { adopt(found, pid: pid, announce: announce) }
    }

    private func remove(_ pid: pid_t) {
        guard let entry = watched.removeValue(forKey: pid) else { return }
        if let observer = entry.observer { CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes) }
        for w in wins where w.pid == pid { gone(w) }
    }

    /// Whatever the applications list now that has not been seen before: all of them,
    /// or the one that has just said something.
    private func sweep(_ only: pid_t? = nil, announce: Bool = true) {
        guard watching else { return }
        for (pid, entry) in watched where only == nil || only == pid {
            for found in entry.element.elements(kAXWindowsAttribute) { adopt(found, pid: pid, announce: announce) }
        }
    }

    private func known(_ element: AXUIElement) -> AXWin? {
        wins.first { CFEqual($0.element, element) }
    }

    /// Take a window on if it is one this desktop arranges. Returns it either way.
    @discardableResult
    private func adopt(_ element: AXUIElement, pid: pid_t, announce: Bool) -> AXWin? {
        if let w = known(element) { return w }
        guard let entry = watched[pid], element.isStandardWindow, let id = Private.windowID(element) else { return nil }
        if let w = wins.first(where: { $0.id == id }) { return w }
        let w = AXWin(id: id, element: element, pid: pid, appElement: entry.element, info: entry.info, system: self)
        wins.append(w)
        if let observer = entry.observer {
            let context = Unmanaged.passUnretained(self).toOpaque()
            for name in windowNotifications { AXObserverAddNotification(observer, element, name as CFString, context) }
        }
        if announce { delegate?.windowCreated(w) }
        return w
    }

    private func gone(_ w: AXWin) {
        guard let at = wins.firstIndex(of: w) else { return }
        wins.remove(at: at)
        w.forget()
        if lastFocused === w { lastFocused = nil }
        if dimmed === w { setDim(nil) }
        delegate?.windowGone(w)
    }

    /// Something an application said about itself or one of its windows.
    private func heard(_ notification: String, from element: AXUIElement) {
        guard watching else { return }
        var pid: pid_t = 0
        AXUIElementGetPid(element, &pid)
        switch notification {
        case kAXWindowCreatedNotification:
            // What kind of window it is has not always been settled the moment it exists.
            later(120) { [weak self] in
                guard let self, self.watching else { return }
                if self.adopt(element, pid: pid, announce: true) == nil {
                    self.later(600) { [weak self] in self?.adopt(element, pid: pid, announce: true) }
                }
            }
        case kAXUIElementDestroyedNotification:
            if let w = known(element) { gone(w) }
        case kAXTitleChangedNotification:
            if let w = known(element) {
                w.refresh()
                delegate?.titleChanged(w)
            }
        case kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification:
            known(element)?.refresh()
        case kAXWindowResizedNotification:
            // Going into full screen, and coming out of it, is a change of size.
            known(element)?.watchFullscreen()
        case kAXSheetCreatedNotification:
            var parent = element.element(kAXParentAttribute)
            if parent == nil { parent = element.element(kAXWindowAttribute) }
            if let parent, let w = known(parent) { delegate?.sheetAppeared(on: w) }
        default:
            // The focused or main window changed, or a hidden application was shown.
            sweep(pid)
            delegate?.focusChanged()
        }
    }

    // ----- windows -----

    /// The window numbers on screen, the one in front first.
    private func onScreen() -> [CGWindowID] {
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value }
    }

    func windows() -> [Win] {
        sweep(announce: false)
        let order = Dictionary(onScreen().enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return wins.enumerated().sorted { a, b in
            let pa = order[a.element.id] ?? Int.max, pb = order[b.element.id] ?? Int.max
            return pa != pb ? pa < pb : a.offset < b.offset
        }.map { $0.element }
    }

    func focusedWindow() -> Win? {
        guard let front = NSWorkspace.shared.frontmostApplication, let entry = watched[front.processIdentifier],
              let element = entry.element.element(kAXFocusedWindowAttribute) ?? entry.element.element(kAXMainWindowAttribute),
              let w = adopt(element, pid: front.processIdentifier, announce: false) else {
            // This app's own layer has the keyboard, or a dialog does: what had it
            // before still stands.
            return lastFocused.flatMap { wins.contains($0) ? $0 : nil }
        }
        lastFocused = w
        return w
    }

    /// The screen a window is mostly on.
    private func screen(of w: Win) -> NSScreen? {
        let screens = NSScreen.screens
        guard let main = screens.first else { return nil }
        guard let frame = w.frame else { return main }
        let middle = CGPoint(x: frame.x + frame.w / 2, y: main.frame.height - (frame.y + frame.h / 2))
        return screens.first { $0.frame.contains(middle) } ?? main
    }

    /// A rectangle of AppKit's (from the bottom left of the main display, y upwards) as
    /// the Accessibility API has it (from its top left, y downwards).
    private func flipped(_ rect: CGRect) -> Rect {
        let height = NSScreen.screens.first?.frame.height ?? rect.maxY
        return Rect(x: rect.minX, y: height - rect.maxY, w: rect.width, h: rect.height)
    }

    private func unflipped(_ rect: Rect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? rect.y + rect.h
        return CGRect(x: rect.x, y: height - rect.y - rect.h, width: rect.w, height: rect.h)
    }

    func workArea(of w: Win) -> Rect {
        guard let screen = screen(of: w) else { return Rect(x: 0, y: 0, w: 1440, h: 900) }
        return flipped(screen.visibleFrame)
    }

    func front(_ wins: [Win]) {
        for (i, w) in wins.compactMap({ $0 as? AXWin }).enumerated() {
            // One after the other: each has to have arrived before the next is sent for.
            if i == 0 { bringForward(w) } else { later(Double(i) * 90) { [weak self] in self?.bringForward(w) } }
        }
    }

    private func bringForward(_ w: AXWin) {
        guard self.wins.contains(w), let entry = watched[w.pid] else { return }
        if entry.app.isHidden { entry.app.unhide() }
        if !Private.front(pid: w.pid, window: w.id) { entry.app.activate() }
        w.raise()
        lastFocused = w
    }

    private func sheet(_ color: NSColor) -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.backgroundColor = color
        panel.isOpaque = color.alphaComponent == 1
        panel.hasShadow = false
        panel.level = .normal
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        return panel
    }

    func setBackdrop(under w: Win?) {
        // A window in full screen has a space to itself, and nothing behind it.
        guard let w = w as? AXWin, !w.isFullscreen, let screen = screen(of: w), onScreen().contains(w.id) else {
            backdrop?.orderOut(nil)
            return
        }
        if backdrop == nil { backdrop = sheet(NSColor(srgbRed: 4 / 255, green: 6 / 255, blue: 10 / 255, alpha: 1)) }
        backdrop?.setFrame(screen.frame, display: true)
        backdrop?.order(.below, relativeTo: Int(w.id))
    }

    func setDim(_ w: Win?) {
        dimmed = w as? AXWin
        placeDim()
        // The window is on its way to its half of the screen when this is asked.
        if dimmed != nil { later(450) { [weak self] in self?.placeDim() } }
    }

    private func placeDim() {
        guard let w = dimmed, wins.contains(w), !w.isFullscreen, let frame = w.frame else {
            dim?.orderOut(nil)
            return
        }
        if dim == nil {
            dim = sheet(NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.24))
            dim?.ignoresMouseEvents = true
        }
        dim?.setFrame(unflipped(frame), display: true)
        dim?.order(.above, relativeTo: Int(w.id))
    }

    // ----- the Dock and the menu bar -----

    // These are lasting settings of the user's, changed by asking System Events, so they
    // outlive this app. Every change goes through one queue, in the order asked, and
    // quitting waits for that queue (`settle`), so that what was asked last is what is
    // left. A Focus turned on and off goes through the same queue.
    private let chromeQueue = DispatchQueue(label: "org.caldwell.Wholescreen.chrome")
    /// How they are being given back as, until that is done. Asked straight after, the
    /// preferences would still say "put away", and that is not how the user had them.
    private var givingBack: Chrome?

    func hideChrome() -> Chrome? {
        let was = givingBack ?? {
            let dock = (CFPreferencesCopyAppValue("autohide" as CFString, "com.apple.dock" as CFString) as? NSNumber)?.boolValue ?? false
            let menuBar = (CFPreferencesCopyValue("_HIHideMenuBar" as CFString, kCFPreferencesAnyApplication, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) as? NSNumber)?.boolValue ?? false
            return Chrome(dock: dock, menuBar: menuBar)
        }()
        givingBack = nil
        setChrome(Chrome(dock: true, menuBar: true))
        // Should the app fall over while they are away, this gives them back.
        Journal.onFallingOver(run: "/usr/bin/osascript", ["-e", Self.chromeScript(was)])
        return was
    }

    func restoreChrome(_ was: Chrome) {
        givingBack = was
        Journal.onFallingOver(run: nil, [])
        setChrome(was) { [weak self] ok in
            guard let self else { return }
            if self.givingBack == was { self.givingBack = nil }
            if !ok {
                self.notify("Could not give back the Dock and the menu bar. To have them back: System Settings → Desktop & Dock, and turn off \"Automatically hide and show the Dock\" and \"Automatically hide and show the menu bar\".")
            }
        }
    }

    private static func chromeScript(_ to: Chrome) -> String {
        """
        tell application "System Events" to tell dock preferences
            set autohide to \(to.dock)
            set autohide menu bar to \(to.menuBar)
        end tell
        """
    }

    private func setChrome(_ to: Chrome, done: ((Bool) -> Void)? = nil) {
        osascript(Self.chromeScript(to), on: chromeQueue) { [weak self] out in
            done?(out != nil)
            // The space the windows may fill has changed, a moment after the answer.
            self?.later(700) { self?.delegate?.screensChanged() }
        }
    }

    /// Call `then` once every change to the Dock, the menu bar and the Focus asked for
    /// so far has been made, or after `seconds`, whichever is first.
    ///
    /// `then` comes by way of the main run loop, not the main queue. Quitting is often
    /// asked for from a block on the main queue (a signal, the `wholescreen` command), and
    /// AppKit waits for the answer inside that block, where the main queue is not served
    /// again until the block is done: an answer sent there would never arrive. The run
    /// loop is served, in the mode AppKit waits in (modal panel), which is named here as
    /// well as the common modes rather than trusted to be one of them.
    func settle(within seconds: Double, then: @escaping () -> Void) {
        var called = false
        func once() {
            if called { return }
            called = true
            then()
        }
        let main = CFRunLoopGetMain()
        let modes = [CFRunLoopMode.commonModes.rawValue, RunLoop.Mode.modalPanel.rawValue as CFString] as CFArray
        chromeQueue.async {
            CFRunLoopPerformBlock(main, modes, once)
            CFRunLoopWakeUp(main)
        }
        let timer = Timer(timeInterval: seconds, repeats: false) { _ in once() }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
    }

    func holdNotifications(_ on: Bool) -> Bool {
        let values = settings()
        let shortcut = (on ? values.focusOnShortcut : values.focusOffShortcut).trimmingCharacters(in: .whitespaces)
        guard !values.focusOnShortcut.trimmingCharacters(in: .whitespaces).isEmpty, !shortcut.isEmpty else { return false }
        run("/usr/bin/shortcuts", ["run", shortcut], on: chromeQueue) { _ in }
        return true
    }

    // ----- apps -----

    private func name(ofAppAt url: URL) -> String {
        let shown = FileManager.default.displayName(atPath: url.path)
        return shown.hasSuffix(".app") ? String(shown.dropLast(4)) : shown
    }

    private func info(for app: NSRunningApplication) -> AppInfo {
        let name = app.localizedName ?? app.bundleURL.map { self.name(ofAppAt: $0) } ?? "Window"
        guard let id = app.bundleIdentifier else { return AppInfo(id: "window:\(name)", name: name, path: app.bundleURL?.path) }
        if let known = self.app(id) { return known }
        return AppInfo(id: id, name: name, path: app.bundleURL?.path)
    }

    func installedApps() -> [AppInfo] {
        if let installed { return installed }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var found: [AppInfo] = []
        var seen = Set<String>()
        func look(_ directory: String, depth: Int) {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory) else { return }
            for entry in names.sorted() where !entry.hasPrefix(".") {
                let path = "\(directory)/\(entry)"
                if entry.hasSuffix(".app") {
                    guard let bundle = Bundle(path: path), let id = bundle.bundleIdentifier, seen.insert(id).inserted else { continue }
                    // Something that has no place in a list of apps says so.
                    if bundle.object(forInfoDictionaryKey: "LSUIElement") as? Bool == true || bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool == true { continue }
                    found.append(AppInfo(id: id, name: name(ofAppAt: URL(fileURLWithPath: path)), path: path))
                } else if depth > 0 {
                    var isDirectory: ObjCBool = false
                    if FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue { look(path, depth: depth - 1) }
                }
            }
        }
        for directory in ["/Applications", "\(home)/Applications", "/System/Applications", "/System/Library/CoreServices/Finder.app/..", "/System/Library/CoreServices/Applications"] {
            if directory.hasSuffix("/..") {
                let path = String(directory.dropLast(3))
                if let bundle = Bundle(path: path), let id = bundle.bundleIdentifier, seen.insert(id).inserted {
                    found.append(AppInfo(id: id, name: name(ofAppAt: URL(fileURLWithPath: path)), path: path))
                }
            } else {
                look(directory, depth: 1)
            }
        }
        installed = found
        byID = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        return found
    }

    func app(_ id: String) -> AppInfo? {
        _ = installedApps()
        if let known = byID[id] { return known }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) else { return nil }
        let found = AppInfo(id: id, name: name(ofAppAt: url), path: url.path)
        byID[id] = found
        return found
    }

    func defaultFavorites() -> [String] {
        let tiles = UserDefaults(suiteName: "com.apple.dock")?.array(forKey: "persistent-apps") as? [[String: Any]] ?? []
        return tiles.compactMap { ($0["tile-data"] as? [String: Any])?["bundle-identifier"] as? String }
    }

    func isRunning(_ app: AppInfo) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: app.id).isEmpty
    }

    func launch(_ app: AppInfo, newWindow: Bool) -> Bool {
        guard let path = app.path else { return false }
        if newWindow, let running = NSRunningApplication.runningApplications(withBundleIdentifier: app.id).first {
            // What nearly every application does for Cmd+N. It has to be in front to
            // be given the key.
            if running.isHidden { running.unhide() }
            running.activate()
            later(250) { Keys.press(Keys.code(for: "n") ?? 45, command: true, to: running.processIdentifier) }
            return true
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: path), configuration: configuration) { [weak self] _, error in
            if let error { self?.log("could not start \(app.id): \(error.localizedDescription)") }
        }
        return true
    }

    /// A web browser: something that opens web addresses and web pages both. (Plenty
    /// of apps take an https address without being one: a video player, say.)
    func isBrowser(_ app: AppInfo) -> Bool {
        if let known = browsers[app.id] { return known }
        var opens = false
        if let path = app.path, let bundle = Bundle(path: path) {
            let schemes = (bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") as? [[String: Any]] ?? [])
                .flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.map { $0.lowercased() }
            let documents = bundle.object(forInfoDictionaryKey: "CFBundleDocumentTypes") as? [[String: Any]] ?? []
            let pages = documents.contains { kind in
                (kind["LSItemContentTypes"] as? [String] ?? []).contains("public.html")
                    || (kind["CFBundleTypeExtensions"] as? [String] ?? []).contains { $0.lowercased() == "html" }
            }
            opens = schemes.contains("https") && schemes.contains("http") && pages
        }
        browsers[app.id] = opens
        return opens
    }

    func open(uri: String, in browser: AppInfo?, newWindow: Bool) {
        guard let url = URL(string: uri) ?? uri.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed).flatMap({ URL(string: $0) }) else {
            log("not an address: \(uri)")
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        let web = ["http", "https"].contains(url.scheme?.lowercased() ?? "")
        if let browser, let path = browser.path, !newWindow {
            NSWorkspace.shared.open([url], withApplicationAt: URL(fileURLWithPath: path), configuration: configuration)
            return
        }
        guard web, let target = browser?.path.map({ URL(fileURLWithPath: $0) }) ?? NSWorkspace.shared.urlForApplication(toOpen: url) else {
            NSWorkspace.shared.open(url, configuration: configuration)
            return
        }
        // A window of its own takes asking each kind of browser in its own way.
        let id = (Bundle(url: target)?.bundleIdentifier ?? "").lowercased()
        if id == "com.apple.safari" {
            let quoted = url.absoluteString.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            osascript("tell application \"Safari\"\nmake new document with properties {URL:\"\(quoted)\"}\nactivate\nend tell") { out in
                // (Not allowed to ask it, perhaps: then the address at least opens.)
                if out == nil { NSWorkspace.shared.open([url], withApplicationAt: target, configuration: configuration) }
            }
        } else if Pages.takesNewWindowFlag(id) {
            // Started again with an address, a browser that is running hands it to
            // the one that is and goes away.
            configuration.arguments = ["--new-window", url.absoluteString]
            configuration.createsNewApplicationInstance = true
            NSWorkspace.shared.openApplication(at: target, configuration: configuration)
        } else {
            NSWorkspace.shared.open([url], withApplicationAt: target, configuration: configuration)
        }
    }

    /// The hue an application's icon is mostly made of, so the home screen can take on
    /// the colour of the selected app. Nil when the icon is grey.
    func iconHue(_ app: AppInfo) -> Int? {
        guard let path = app.path else { return nil }
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(data: &pixels, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let icon = NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: path).resolvingSymlinksInPath().path)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()

        var bins = [Double](repeating: 0, count: 36)
        var total = 0.0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[i + 3]) / 255
            if alpha < 0.5 { continue }
            let r = Double(pixels[i]) / 255 / alpha, g = Double(pixels[i + 1]) / 255 / alpha, b = Double(pixels[i + 2]) / 255 / alpha
            let most = max(r, g, b), least = min(r, g, b), d = most - least
            if d < 0.18 || most < 0.2 { continue }
            var hue = most == r ? ((g - b) / d).truncatingRemainder(dividingBy: 6) : most == g ? (b - r) / d + 2 : (r - g) / d + 4
            hue = (hue * 60 + 360).truncatingRemainder(dividingBy: 360)
            bins[Int(hue / 10) % 36] += d
            total += d
        }
        if total < 8 { return nil }
        // The strongest bin together with its neighbours, so a colour that straddles
        // two bins is not beaten by a smaller one that sits in the middle of its own.
        var best = 0, bestScore = -1.0
        for i in 0..<36 {
            let score = bins[i] + 0.6 * (bins[(i + 35) % 36] + bins[(i + 1) % 36])
            if score > bestScore {
                bestScore = score
                best = i
            }
        }
        return best * 10 + 5
    }

    // ----- what a window is showing -----

    func pageAddress(appID: String, title: String, done: @escaping (String?) -> Void) {
        pages.address(appID: appID, title: title, done: done)
    }

    func pageText(uri: String, title: String, done: @escaping (String?) -> Void) {
        pages.text(uri: uri, title: title, done: done)
    }

    func picture(of w: Win, longest: Int, done: @escaping (String?) -> Void) {
        capture.picture(w.id, longest: longest, done: done)
    }

    /// The text of everything in a window, by the one means every application has:
    /// select all, and copy. That is the page as it is in the browser, behind whatever
    /// login, and it leaves the page selected. What was on the clipboard is put back.
    func selectAll(_ w: Win, done: @escaping (String?) -> Void) {
        let board = NSPasteboard.general
        var waited = 0
        func step() {
            guard watching, let w = w as? AXWin, wins.contains(w) else {
                done(nil)
                return
            }
            // It needs the keyboard, which it has not got while one of the layers has
            // or while the user is holding a modifier of their own.
            let held = !NSEvent.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier == w.pid && focusedWindow() === w
            if isOverlayKey() || held || !front {
                waited += 1
                if waited > 20 { done(nil) } else { later(100, step) }
                return
            }
            let kept = board.pasteboardItems?.map { item -> NSPasteboardItem in
                let copy = NSPasteboardItem()
                for type in item.types {
                    if let data = item.data(forType: type) { copy.setData(data, forType: type) }
                }
                return copy
            } ?? []
            board.clearContents()
            let before = board.changeCount
            // The keys that type a and c on this keyboard: on another layout than the US
            // one, the keys in those places are other letters (on a French keyboard, the
            // first is Q, and Cmd+Q would quit the browser).
            guard let selectAll = Keys.code(for: "a"), let copy = Keys.code(for: "c") else {
                done(nil)
                return
            }
            Keys.press(selectAll, command: true)
            later(120) { Keys.press(copy, command: true) }
            later(550) {
                let text = board.changeCount != before ? board.string(forType: .string) : nil
                board.clearContents()
                if !kept.isEmpty { board.writeObjects(kept) }
                done(text.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).count > 40 ? $0 : nil })
            }
        }
        step()
    }

    func ask(_ about: Question, model: String, command: String, heard: @escaping (String) -> Void,
             done: @escaping (String, String?) -> Void) -> () -> Void {
        Claude.ask(about, model: model, command: command, heard: heard, done: done)
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // ----- the rest of the control center -----

    func playPause() -> Bool {
        Keys.media(16)      // NX_KEYTYPE_PLAY
        return true
    }

    func power() {
        // The system's own "Are you sure you want to shut down your computer now?",
        // with Restart, Sleep, Cancel and Shut Down.
        osascript("tell application \"loginwindow\" to «event aevtrsdn»") { _ in }
    }

    func battery() -> String {
        let now = self.now()
        if now - batteryAt < 30000 { return batteryText }
        batteryAt = now
        batteryText = ""
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return "" }
        for source in sources {
            guard let about = IOPSGetPowerSourceDescription(blob, source)?.takeUnretainedValue() as? [String: Any],
                  about[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let level = about[kIOPSCurrentCapacityKey] as? Int, let most = about[kIOPSMaxCapacityKey] as? Int, most > 0 else { continue }
            let charging = about[kIOPSIsChargingKey] as? Bool ?? false
            batteryText = "\(Int((Double(level) / Double(most) * 100).rounded()))%\(charging ? " charging" : "")"
            break
        }
        return batteryText
    }

    // ----- running other programs -----

    /// Run a program; `done` gets what it printed, or nil if it failed. On `queue` if
    /// given: one that runs a thing at a time keeps them in order.
    func run(_ path: String, _ arguments: [String], on queue: DispatchQueue? = nil, done: @escaping (String?) -> Void) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        (queue ?? DispatchQueue.global(qos: .userInitiated)).async {
            var text: String?
            do {
                try process.run()
                let data = out.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if process.terminationStatus == 0 { text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            } catch {
                text = nil
            }
            DispatchQueue.main.async { done(text) }
        }
    }

    func osascript(_ source: String, on queue: DispatchQueue? = nil, done: @escaping (String?) -> Void) {
        // An answer comes in a fraction of a second. One that has not come by now is
        // most likely waiting on the user (see `onAsking`).
        var answered = false, waiting = false
        later(1200) { [weak self] in
            guard let self, !answered else { return }
            waiting = true
            self.asking += 1
            if self.asking == 1 { self.onAsking?(true) }
        }
        run("/usr/bin/osascript", ["-e", source], on: queue) { [weak self] out in
            answered = true
            if waiting, let self {
                self.asking -= 1
                if self.asking == 0 { self.onAsking?(false) }
            }
            done(out)
        }
    }
}

/// Keys pressed on the user's behalf.
enum Keys {
    /// The keyboard layout shortcuts go by: the one in use, or for one that does not
    /// type Latin letters, the one macOS falls back to for Command shortcuts.
    private static func layout() -> TISInputSource? {
        TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
    }

    /// Its identifier, such as com.apple.keylayout.US.
    static func layoutID() -> String? {
        guard let source = layout(), let id = TISGetInputSourceProperty(source, kTISPropertyInputSourceID) else { return nil }
        return Unmanaged<CFString>.fromOpaque(id).takeUnretainedValue() as String
    }

    /// The key that types `character` on that layout, with no modifiers held. A key is
    /// a place on the keyboard, and which letter is in which place differs from one
    /// layout to another. Nil if no key types it.
    static func code(for character: Character) -> CGKeyCode? {
        guard let source = layout(), let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        let wanted = String(character).lowercased()
        return data.withUnsafeBytes { raw -> CGKeyCode? in
            guard let keyboard = raw.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            for code in UInt16(0)..<128 {
                var dead: UInt32 = 0
                var length = 0
                var typed = [UniChar](repeating: 0, count: 4)
                let status = UCKeyTranslate(keyboard, code, UInt16(kUCKeyActionDown), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit),
                                            &dead, typed.count, &length, &typed)
                if status == noErr, length > 0, String(utf16CodeUnits: typed, count: length).lowercased() == wanted { return CGKeyCode(code) }
            }
            return nil
        }
    }

    /// A key by its number on the keyboard, to whatever has the keyboard or to one
    /// application.
    static func press(_ code: CGKeyCode, command: Bool = false, to pid: pid_t? = nil) {
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { continue }
            event.flags = command ? .maskCommand : []
            if let pid { event.postToPid(pid) } else { event.post(tap: .cghidEventTap) }
        }
    }

    /// One of the keys along the top of the keyboard that work whatever is in front.
    static func media(_ key: Int) {
        for down in [true, false] {
            let flags = NSEvent.ModifierFlags(rawValue: down ? 0xa00 : 0xb00)
            let event = NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                                           subtype: 8, data1: (key << 16) | ((down ? 0xa : 0xb) << 8), data2: -1)
            event?.cgEvent?.post(tap: .cghidEventTap)
        }
    }
}
