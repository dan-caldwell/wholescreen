import AppKit
import Combine
import WholescreenCore
import SwiftUI

// The window the layers are drawn in, and the keys that reach it.
//
// It is a panel that takes the keyboard without making this app the active one, the way
// Spotlight's does: the application you were in stays the application in front, and has
// the keyboard back the moment the panel goes.

/// What the layers are drawn from.
final class Store: ObservableObject {
    @Published var scene: WholescreenCore.Scene
    /// Pictures of windows, by window number.
    @Published var thumbs: [UInt32: CGImage] = [:]
    let askScroll = PassthroughSubject<AskScroll, Never>()

    var click: (Click) -> Void = { _ in }
    var setQuery: (String) -> Void = { _ in }
    var setName: (String) -> Void = { _ in }
    var setScratchText: (String) -> Void = { _ in }

    private var icons: [String: NSImage] = [:]

    init(scene: WholescreenCore.Scene) {
        self.scene = scene
    }

    func icon(_ app: AppInfo) -> NSImage {
        if let icon = icons[app.id] { return icon }
        // (The file itself, not a link to it: a link's icon has an arrow on it, and
        // Safari is one.)
        let icon = app.path.map { NSWorkspace.shared.icon(forFile: URL(fileURLWithPath: $0).resolvingSymlinksInPath().path) } ?? NSWorkspace.shared.icon(for: .application)
        icons[app.id] = icon
        return icon
    }
}

final class OverlayPanel: NSPanel {
    /// A key by the name a browser would give it, and whether Shift is held. True if it
    /// was one of the desktop's.
    var onKey: ((String, Bool) -> Bool)?
    /// Told about modifiers and other keys while this window has the keyboard, for the
    /// summon key when the session is not being listened to.
    weak var summon: SummonKey?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    private static let names: [UInt16: String] = [
        53: "Escape", 48: "Tab", 123: "ArrowLeft", 124: "ArrowRight", 126: "ArrowUp", 125: "ArrowDown", 36: "Enter", 76: "Enter",
        117: "Delete", 51: "Backspace", 116: "PageUp", 121: "PageDown", 115: "Home", 119: "End", 49: " ",
    ]

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .flagsChanged:
            if let summon, !summon.listening { summon.modifier(Int64(event.keyCode), CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))) }
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            if let summon, !summon.listening { summon.other() }
        case .keyDown:
            if let summon, !summon.listening { summon.other() }
            if key(event) { return }
        default:
            break
        }
        super.sendEvent(event)
    }

    /// True if the key has been dealt with; false if it is the text field's.
    private func key(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let editor = firstResponder as? NSTextView
        if flags.contains(.command) {
            // The editing keys, which an app with no menu bar has to do for itself.
            if let editor {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "v": editor.pasteAsPlainText(nil)
                case "c": editor.copy(nil)
                case "x": editor.cut(nil)
                case "a": editor.selectAll(nil)
                case "z": if flags.contains(.shift) { editor.undoManager?.redo() } else { editor.undoManager?.undo() }
                default: break
                }
            }
            return true
        }
        // With Ctrl or Option held it is the text field's own business (or nobody's).
        if flags.contains(.control) || flags.contains(.option) { return editor == nil }
        // Something is being put together by an input method: every key is part of it.
        if let editor, editor.hasMarkedText() { return false }
        var name = Self.names[event.keyCode]
        if name == nil, let typed = event.characters, typed.count == 1, let scalar = typed.unicodeScalars.first,
           scalar.value >= 32, !(0xF700...0xF8FF).contains(scalar.value) {
            name = typed
        }
        guard let name else { return editor == nil }
        if onKey?(name, flags.contains(.shift)) ?? false { return true }
        return editor == nil
    }
}

final class Overlay {
    let store: Store
    let panel: OverlayPanel
    private let session: Session
    private let capture: Capture?
    private let hidden: Bool
    private var timer: Timer?

    /// Over everything an application can put on screen: its windows, the palettes
    /// that float over them, its menus and its tooltips.
    private var level: NSWindow.Level {
        hidden ? NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1) : .screenSaver
    }

    /// `hidden` is for looking at the layers without showing them: the panel sits
    /// behind the desktop picture and never takes the keyboard, and `shoot` still gets
    /// a picture of it.
    init(session: Session, capture: Capture?, summon: SummonKey, hidden: Bool = false) {
        self.session = session
        self.capture = capture
        self.hidden = hidden
        let size = Self.screenSize()
        session.view.screen = size
        store = Store(scene: WholescreenCore.Scene(metrics: Metrics(width: size.width, height: size.height)))

        panel = OverlayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.summon = summon
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = hidden
        panel.hidesOnDeactivate = false
        // (Before the level: making a panel a floating one puts it on the floating
        // level, among every other app's palettes.)
        panel.isFloatingPanel = true
        panel.level = level
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.isMovable = false
        // On every space, over an app that has a space to itself too.
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = NSHostingView(rootView: RootView(store: store))

        let view = session.view!
        panel.onKey = { key, shift in view.key(key, shift: shift) }
        store.click = { view.click($0) }
        store.setQuery = { view.setQuery($0) }
        store.setName = { view.setName($0) }
        store.setScratchText = { view.setScratchText($0) }
        view.onScene = { [weak self] in self?.show($0) }
        view.onAskScroll = { [weak self] in self?.store.askScroll.send($0) }
        capture?.onPicture = { [weak self] id, image in self?.store.thumbs[id] = image }
    }

    /// The display with the menu bar, in points.
    static func screenSize() -> (width: Double, height: Double) {
        let frame = NSScreen.screens.first?.frame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return (Double(frame.width), Double(frame.height))
    }

    /// The display changed. True if it is a different size now.
    func screenChanged() -> Bool {
        let size = Self.screenSize()
        guard size != session.view.screen else { return false }
        session.view.screen = size
        return true
    }

    var isKey: Bool { panel.isKeyWindow }

    /// Drop down among ordinary windows while macOS has a question for the user, so
    /// that the question is not asked underneath the layers; and come back up after.
    func stepAside(_ on: Bool) {
        guard !hidden else { return }
        panel.level = on ? .floating : level
    }

    private func show(_ scene: WholescreenCore.Scene) {
        store.scene = scene
        guard scene.wanted else {
            timer?.invalidate()
            timer = nil
            if panel.isVisible { panel.orderOut(nil) }
            if !session.desktop.active { store.thumbs = [:] }
            return
        }
        if let frame = NSScreen.screens.first?.frame, panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
        if !panel.isKeyWindow && !hidden {
            panel.makeKey()
            // A panel like this one takes the keyboard without its app being the one in
            // front. Should macOS ever refuse it that, being in front is the way.
            if !panel.isKeyWindow {
                NSApp.activate(ignoringOtherApps: true)
                panel.makeKeyAndOrderFront(nil)
            }
        }
        pictures()
        if timer == nil {
            // What the windows look like goes on changing while they are being looked at.
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.pictures() }
        }
    }

    /// New pictures of the windows whose cards are showing.
    private func pictures() {
        guard let capture else { return }
        // Not while nobody can see them: the display asleep, or the screen locked.
        if CGDisplayIsAsleep(CGMainDisplayID()) != 0 { return }
        if (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true { return }
        let scene = store.scene
        var ids: [UInt32] = []
        if let center = scene.center, center.showCards { ids += center.cards.compactMap { $0.win } }
        if let home = scene.home { ids += home.cards.compactMap { $0.win } }
        let scale = NSScreen.screens.first?.backingScaleFactor ?? 2
        capture.refresh(ids, width: scene.metrics.thumbW * scale)
    }

    /// A picture of the layers as they are on screen now, as a PNG file.
    func shoot(to path: String) -> Bool {
        guard panel.isVisible, let content = panel.contentView else { return false }
        var png: Data?
        if let image = Private.picture(ofOwnWindow: CGWindowID(panel.windowNumber)) {
            png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
        } else if let rep = content.bitmapImageRepForCachingDisplay(in: content.bounds) {
            content.cacheDisplay(in: content.bounds, to: rep)
            png = rep.representation(using: .png, properties: [:])
        }
        guard let png else { return false }
        return (try? png.write(to: URL(fileURLWithPath: path))) != nil
    }
}
