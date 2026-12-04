import AppKit
import WholescreenCore
import SwiftUI

// The app: an agent with no Dock icon and no windows of its own but the layers. It puts
// the pieces together, keeps the two keys bound, and answers the `wholescreen`
// command.

let supportDirectory = FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Application Support/Wholescreen"
let settingsPath = supportDirectory + "/settings.json"

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let demo: Bool
    private let hidden: Bool
    private var mac: MacSystem?
    private var session: Session!
    private var overlay: Overlay!
    private let summon = SummonKey()
    private let toggle = HotKey()
    private let server = CommandServer()
    private var statusItem: NSStatusItem?
    private var permissions: NSWindow?
    private var stage: DemoStage?
    private var settingsStamp: Date?
    private var signals: [DispatchSourceSignal] = []
    private var stopping = false

    /// `demo` is the layers over pretend windows. `hidden` is the demo where nobody
    /// can see it, for taking pictures of the layers and pressing keys from a terminal.
    init(demo: Bool, hidden: Bool = false) {
        self.demo = demo
        self.hidden = demo && hidden
    }

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.setActivationPolicy(.accessory)
        guard server.start(demo: demo) else {
            FileHandle.standardError.write(Data((demo ? "The demo is already running.\n" : "Wholescreen is already running.\n").utf8))
            exit(1)
        }
        server.handler = { [weak self] in self?.command($0) ?? "" }
        if !demo {
            Journal.start()
            Journal.write("started \(appVersion) (process \(getpid()))")
            if Migration.run(into: supportDirectory) {
                Journal.write("brought over the settings, scratchpad and groups from \(Migration.oldDirectory)")
            }
        }

        let system: System
        if demo {
            let fake = FakeSystem.demo()
            fake.realTime = { ms, fn in DispatchQueue.main.asyncAfter(deadline: .now() + ms / 1000, execute: fn) }
            system = fake
        } else {
            let mac = MacSystem()
            self.mac = mac
            system = mac
        }
        // The demo keeps nothing: it has no windows to remember, and must not touch
        // what the real thing remembers.
        session = Session(system: system, settingsPath: demo ? nil : settingsPath, statePath: demo ? nil : supportDirectory + "/state.json")
        if !demo && !FileManager.default.fileExists(atPath: settingsPath) { session.settings.save() }
        settingsStamp = stamp()
        overlay = Overlay(session: session, capture: mac?.capture, summon: summon, hidden: hidden)
        mac?.settings = { [unowned self] in self.session.settings.values }
        mac?.isOverlayKey = { [unowned self] in self.overlay.isKey }
        mac?.onNotify = { [weak self] in self?.say($0) }
        mac?.onAsking = { [weak self] in self?.overlay.stepAside($0) }

        summon.onTap = { [weak self] in self?.session.view.summon() }
        toggle.onPress = { [weak self] in self?.session.toggle() }
        bindKeys()
        session.onSettings = { [weak self] in self?.bindKeys() }
        session.onActive = { [weak self] on in
            guard let self else { return }
            // The session is only listened to while there is something to listen for,
            // and never for the demo: its own windows hear the key while they have
            // the keyboard, which is all a demo needs.
            if on && !self.demo { self.summon.start() } else { self.summon.stop() }
            Journal.write(on ? "entered, with \(self.session.desktop.windows().count) windows" : "left")
            // Leaving the demo is the end of it: there is nothing behind it to go back to.
            if !on && self.demo { DispatchQueue.main.async { NSApp.terminate(nil) } }
        }

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self else { return }
            // (The real desktop hears of this for itself, after this has the new size.)
            if self.overlay.screenChanged() && self.demo { self.session.desktop.screensChanged() }
        }
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.lookAtSettings() }
        for number in [SIGTERM, SIGINT, SIGHUP, SIGQUIT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                Journal.write("told to stop (signal \(number))")
                NSApp.terminate(nil)
            }
            source.resume()
            signals.append(source)
        }
        if !hidden { makeStatusItem() }

        if hidden {
            session.enter()
        } else if demo {
            stage = DemoStage(session: session, summon: summon)
            let showLayers = session.view.onScene
            session.view.onScene = { [weak self] scene in
                showLayers?(scene)
                self?.stage?.show(scene)
            }
            session.enter()
        } else {
            if system.problem() != nil { showPermissions() }
            if session.state.data.active { Journal.write("the desktop was on when it last stopped") }
            session.resume()
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard !stopping, let session else { return .terminateNow }
        stopping = true
        // Windows go back where they were, and the Dock, the menu bar and a held Focus
        // are given back. But it stays "on" on record: this is a logout, or a restart of
        // the app, not the user leaving (who has left by now if they were).
        Journal.write("stopping\(session.desktop.active ? " with the desktop on, to come back to" : "")")
        session.desktop.exit(keepFlag: true)
        guard let mac else { return .terminateNow }
        // Giving the Dock and the menu bar back is a question put to System Events, in
        // a program of its own that would not outlive this one. So wait for the answer,
        // but not for ever.
        mac.settle(within: 3) { NSApp.reply(toApplicationShouldTerminate: true) }
        return .terminateLater
    }

    func applicationWillTerminate(_ note: Notification) {
        // (Done already, unless the app was stopped some way that did not ask first.)
        session?.desktop.exit(keepFlag: true)
    }

    // ----- the keys -----

    private func bindKeys() {
        let values = session.settings.values
        summon.set(values.summonKey)
        // A demo that cannot be seen has no business with a key that works from
        // anywhere, and no demo may take that key from the real thing while it runs.
        if demo && (hidden || sendCommand(["status"]) != nil) {
            toggle.clear()
            return
        }
        if !toggle.set(values.toggleKey) && !values.toggleKey.trimmingCharacters(in: .whitespaces).isEmpty {
            session.system.log("could not bind \(values.toggleKey)")
        }
    }

    private func stamp() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: settingsPath))?[.modificationDate] as? Date
    }

    /// The settings file was saved from somewhere else: read it again.
    private func lookAtSettings() {
        guard !demo else { return }
        let now = stamp()
        guard now != settingsStamp else { return }
        settingsStamp = now
        session.settings.load()
    }

    // ----- saying things -----

    private func say(_ text: String) {
        // On the way out there is nobody to answer an alert; it is in the log.
        if stopping { return }
        if session.system.problem() != nil {
            showPermissions()
            return
        }
        let alert = NSAlert()
        alert.messageText = "Wholescreen"
        alert.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    private func showPermissions() {
        if permissions == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "Wholescreen"
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: PermissionsView(capture: mac?.capture))
            window.center()
            permissions = window
        }
        NSApp.activate(ignoringOtherApps: true)
        permissions?.makeKeyAndOrderFront(nil)
    }

    // ----- the menu bar -----

    private func makeStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "square.grid.2x2.fill", accessibilityDescription: "Wholescreen")
        let menu = NSMenu()
        menu.delegate = self
        menu.addItem(withTitle: "Enter Wholescreen", action: #selector(toggleFromMenu), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Permissions…", action: #selector(permissionsFromMenu), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Show Settings File", action: #selector(settingsFromMenu), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(quitFromMenu), keyEquivalent: "").target = self
        item.menu = menu
        statusItem = item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.items.first?.title = session.desktop.active ? "Leave Wholescreen" : "Enter Wholescreen"
    }

    @objc private func toggleFromMenu() {
        session.toggle()
    }

    @objc private func permissionsFromMenu() {
        showPermissions()
    }

    @objc private func settingsFromMenu() {
        NSWorkspace.shared.selectFile(settingsPath, inFileViewerRootedAtPath: supportDirectory)
    }

    @objc private func quitFromMenu() {
        Journal.write("quit from the menu bar")
        session.exit()
        NSApp.terminate(nil)
    }

    // ----- the `wholescreen` command -----

    private func command(_ words: [String]) -> String {
        let d = session.desktop!, v = session.view!
        switch words.first ?? "" {
        case "on":
            session.enter()
            return d.active ? "" : "error: " + (session.system.problem() ?? "could not enter")
        case "off":
            session.exit()
            return ""
        case "toggle":
            session.toggle()
            return ""
        case "quit":
            Journal.write("told to quit")
            session.exit()
            DispatchQueue.main.async { NSApp.terminate(nil) }
            return ""
        case "restart":
            // Stopping without leaving, so that the next start walks straight back in.
            Journal.write("told to restart")
            DispatchQueue.main.async { NSApp.terminate(nil) }
            return ""
        case "permissions":
            showPermissions()
            return ""
        case "status":
            var status = session.status()
            status["demo"] = demo
            status["listening"] = summon.listening
            status["accessibility"] = AXIsProcessTrusted()
            status["screenRecording"] = CGPreflightScreenCaptureAccess()
            status["field"] = v.scene.map { "\($0.field)" } ?? "none"
            status["layersHaveKeyboard"] = overlay.isKey
            let data = (try? JSONSerialization.data(withJSONObject: status, options: [.sortedKeys])) ?? Data("{}".utf8)
            return String(decoding: data, as: UTF8.self)
        // The rest are for trying it out and testing it: what a key, a tap of the summon
        // key or some typing would do, and a picture of the result.
        case "summon":
            v.summon()
            return ""
        case "key":
            guard words.count > 1 else { return "error: which key?" }
            return v.key(words[1], shift: words.dropFirst(2).contains("shift")) ? "" : "not one of the desktop's keys here"
        case "type":
            let text = words.dropFirst().joined(separator: " ")
            switch v.scene?.field ?? .none {
            case .search: v.setQuery(v.ui.cc.query + text)
            case .name: v.setName(text)
            case .scratch: v.setScratchText(v.ui.scratch.text + text)
            case .none: return "error: no text field has the keyboard"
            }
            return ""
        case "shot":
            guard words.count > 1 else { return "error: where to?" }
            return overlay.shoot(to: words[1]) ? "" : "error: no layer is showing"
        default:
            return "error: unknown command"
        }
    }
}

// ----- permissions -----

/// What macOS has to be asked for, and whether it has said yes.
private struct PermissionsView: View {
    let capture: Capture?
    @SwiftUI.State private var accessibility = AXIsProcessTrusted()
    @SwiftUI.State private var recording = CGPreflightScreenCaptureAccess()
    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Wholescreen needs your say-so for two things.").font(.headline)
            row(granted: accessibility, title: "Accessibility", needed: "Needed",
                why: "Arranging other apps' windows, and hearing a tap of the summon key from anywhere.") {
                AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
            }
            row(granted: recording, title: "Screen & System Audio Recording", needed: "Optional",
                why: "Pictures of your windows on their cards, and one to show Claude when you ask about a window. Without it the cards show icons. It takes effect the next time the app starts.") {
                CGRequestScreenCaptureAccess()
                open("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            }
            Text("The first time it puts the Dock away, asks a browser for an address or shows the shut down dialog, macOS also asks whether it may control System Events, that browser or the login window.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(24)
        .frame(width: 520, alignment: .leading)
        .onReceive(tick) { _ in
            accessibility = AXIsProcessTrusted()
            recording = CGPreflightScreenCaptureAccess()
        }
    }

    private func open(_ address: String) {
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    private func row(granted: Bool, title: String, needed: String, why: String, ask: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: granted ? "checkmark.circle.fill" : "circle").foregroundStyle(granted ? Color.green : Color.secondary).font(.title2)
            VStack(alignment: .leading, spacing: 4) {
                Text("\(title) · \(granted ? "allowed" : needed.lowercased())").fontWeight(.semibold)
                Text(why).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if !granted { Button("Allow…", action: ask) }
        }
    }
}

// ----- the demo -----

/// What stands in for the window in front while the demo runs: a sheet that says which
/// pretend window it is. It has the keyboard when no layer does, so that a tap of the
/// summon key is heard there too.
final class DemoStage {
    private final class Window: NSWindow {
        weak var summon: SummonKey?
        override var canBecomeKey: Bool { true }

        override func sendEvent(_ event: NSEvent) {
            if event.type == .flagsChanged {
                if let summon, !summon.listening { summon.modifier(Int64(event.keyCode), CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))) }
            } else if event.type == .keyDown {
                summon?.other()
                // Nothing here takes keys, and a key nothing takes is a beep.
                return
            }
            super.sendEvent(event)
        }
    }

    private final class Model: ObservableObject {
        @Published var panes: [(title: String, app: String, dim: Bool)] = []
    }

    private struct Stage: View {
        @ObservedObject var model: Model

        var body: some View {
            HStack(spacing: 0) {
                ForEach(Array(model.panes.enumerated()), id: \.offset) { _, pane in
                    VStack(spacing: 14) {
                        Text(pane.title).font(.system(size: 34, weight: .light))
                        Text(pane.app).font(.system(size: 17)).opacity(0.6)
                        Text("A pretend window. Tap the summon key for the control center.").font(.system(size: 14)).opacity(0.4).padding(.top, 30)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(white: pane.dim ? 0.10 : 0.16))
                    .border(Color.black, width: 1)
                }
            }
            .foregroundStyle(.white)
            .background(Color.black)
        }
    }

    private let window: Window
    private let model = Model()
    private let session: Session

    init(session: Session, summon: SummonKey) {
        self.session = session
        let frame = NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        window = Window(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.summon = summon
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.contentView = NSHostingView(rootView: Stage(model: model))
    }

    func show(_ scene: WholescreenCore.Scene) {
        let d = session.desktop!
        guard d.active else {
            window.orderOut(nil)
            return
        }
        model.panes = d.visible.map { (d.title($0), $0.app.name, d.isSplit && $0 !== d.current) }
        if let frame = NSScreen.screens.first?.frame, window.frame != frame { window.setFrame(frame, display: true) }
        if !window.isVisible { window.orderFrontRegardless() }
        if !scene.wanted {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }
}
