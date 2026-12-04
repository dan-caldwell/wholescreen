import AppKit
import ApplicationServices
import WholescreenCore

// Other applications' windows, by way of the Accessibility API: the only way a Mac
// lets one program move, size, raise and close the windows of another.

extension AXUIElement {
    func value(_ attribute: String) -> CFTypeRef? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(self, attribute as CFString, &out) == .success ? out : nil
    }

    func string(_ attribute: String) -> String? {
        value(attribute) as? String
    }

    func bool(_ attribute: String) -> Bool? {
        (value(attribute) as? NSNumber)?.boolValue
    }

    func element(_ attribute: String) -> AXUIElement? {
        guard let found = value(attribute), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        return (found as! AXUIElement)
    }

    func elements(_ attribute: String) -> [AXUIElement] {
        (value(attribute) as? [AXUIElement]) ?? []
    }

    @discardableResult
    func set(_ attribute: String, _ value: CFTypeRef) -> Bool {
        AXUIElementSetAttributeValue(self, attribute as CFString, value) == .success
    }

    func settable(_ attribute: String) -> Bool {
        var out: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(self, attribute as CFString, &out) == .success && out.boolValue
    }

    var position: CGPoint? {
        get {
            guard let found = value(kAXPositionAttribute), CFGetTypeID(found) == AXValueGetTypeID() else { return nil }
            var point = CGPoint.zero
            return AXValueGetValue(found as! AXValue, .cgPoint, &point) ? point : nil
        }
        set {
            guard var point = newValue, let boxed = AXValueCreate(.cgPoint, &point) else { return }
            set(kAXPositionAttribute, boxed)
        }
    }

    var size: CGSize? {
        get {
            guard let found = value(kAXSizeAttribute), CFGetTypeID(found) == AXValueGetTypeID() else { return nil }
            var size = CGSize.zero
            return AXValueGetValue(found as! AXValue, .cgSize, &size) ? size : nil
        }
        set {
            guard var size = newValue, let boxed = AXValueCreate(.cgSize, &size) else { return }
            set(kAXSizeAttribute, boxed)
        }
    }

    /// An application's own top-level window: not a dialog, a sheet, a panel or a palette.
    var isStandardWindow: Bool {
        string(kAXRoleAttribute) == kAXWindowRole && string(kAXSubroleAttribute) == kAXStandardWindowSubrole
    }
}

private let fullScreenAttribute = "AXFullScreen"
// An application that has this on animates its windows to where they are sent, slowly,
// and reports where they are on the way.
private let enhancedAttribute = "AXEnhancedUserInterface"

final class AXWin: Win {
    let element: AXUIElement
    let pid: pid_t
    private let appElement: AXUIElement
    private let info: AppInfo
    private unowned let system: MacSystem

    // What the application has last said about the window. Asking it every time
    // something is drawn would make the layers wait on every application in turn, and
    // on one that has stopped answering for as long as it took to give up.
    var known = ""
    var minimized = false
    var fullscreen = false
    private var wanted: Rect?           // where it is to go once it has left full screen
    private var waiting: Cancel?
    private var watching: Cancel?

    init(id: CGWindowID, element: AXUIElement, pid: pid_t, appElement: AXUIElement, info: AppInfo, system: MacSystem) {
        self.element = element
        self.pid = pid
        self.appElement = appElement
        self.info = info
        self.system = system
        super.init(id: id)
        refresh()
    }

    func refresh() {
        known = element.string(kAXTitleAttribute) ?? known
        minimized = element.bool(kAXMinimizedAttribute) ?? false
        fullscreen = element.bool(fullScreenAttribute) ?? false
    }

    override var title: String { known }
    override var app: AppInfo { info }
    override var isFullscreen: Bool { fullscreen }
    override var isMinimized: Bool { minimized }

    override var isResizable: Bool {
        element.settable(kAXSizeAttribute)
    }

    override var frame: Rect? {
        guard let at = element.position, let size = element.size else { return nil }
        return Rect(x: at.x, y: at.y, w: size.width, h: size.height)
    }

    override func setFrame(_ rect: Rect) {
        wanted = rect
        settle()
    }

    /// Put the window where it is wanted, once it is a window that can be put somewhere:
    /// one that is in full screen, or on its way in or out, is on a space of its own
    /// and takes no notice.
    private func settle(_ tries: Int = 0) {
        waiting?.cancel()
        waiting = nil
        guard let rect = wanted else { return }
        let full = element.bool(fullScreenAttribute) ?? false
        if full != fullscreen { noteFullscreen(full) }
        if full {
            if tries < 40 { waiting = system.later(100) { [weak self] in self?.settle(tries + 1) } }
            return
        }
        apply(rect)
        // Leaving full screen is an animation, and where a window is sent during it is
        // forgotten at the end of it; so is the first size given to some windows that
        // have a smallest size they have not worked out yet. Look again, once.
        waiting = system.later(tries > 0 ? 700 : 250) { [weak self] in
            guard let self, let rect = self.wanted, !(self.element.bool(fullScreenAttribute) ?? false) else { return }
            self.apply(rect)
            self.wanted = nil
        }
    }

    private func apply(_ rect: Rect) {
        if let now = frame, abs(now.x - rect.x) < 1, abs(now.y - rect.y) < 1, abs(now.w - rect.w) < 1, abs(now.h - rect.h) < 1 { return }
        let enhanced = appElement.bool(enhancedAttribute) ?? false
        if enhanced { appElement.set(enhancedAttribute, kCFBooleanFalse) }
        let resizable = isResizable
        let size = CGSize(width: rect.w, height: rect.h)
        // The size first, so that a window growing towards the edge of the screen is
        // not stopped by it; then where; then the size again, for one that was kept
        // from growing by where it was.
        if resizable { element.size = size }
        element.position = CGPoint(x: rect.x, y: rect.y)
        if resizable { element.size = size }
        if enhanced { appElement.set(enhancedAttribute, kCFBooleanTrue) }
    }

    override func setFullscreen(_ on: Bool) {
        if on {
            wanted = nil
            waiting?.cancel()
            waiting = nil
        }
        element.set(fullScreenAttribute, on ? kCFBooleanTrue : kCFBooleanFalse)
        watchFullscreen()
    }

    /// Nothing announces that a window has gone into full screen or come out of it, so
    /// after asking (and after any change of size, see MacSystem) it is looked at for
    /// a while.
    func watchFullscreen(_ tries: Int = 0) {
        watching?.cancel()
        watching = nil
        let full = element.bool(fullScreenAttribute) ?? fullscreen
        if full != fullscreen {
            noteFullscreen(full)
            return
        }
        if tries < 20 { watching = system.later(150) { [weak self] in self?.watchFullscreen(tries + 1) } }
    }

    private func noteFullscreen(_ full: Bool) {
        fullscreen = full
        system.delegate?.fullscreenChanged(self)
    }

    override func setMinimized(_ on: Bool) {
        element.set(kAXMinimizedAttribute, on ? kCFBooleanTrue : kCFBooleanFalse)
        minimized = on
    }

    override func close() {
        guard let button = element.element(kAXCloseButtonAttribute) else { return }
        AXUIElementPerformAction(button, kAXPressAction as CFString)
    }

    /// To the front of its application's windows, and that application's main one.
    func raise() {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        element.set(kAXMainAttribute, kCFBooleanTrue)
    }

    func forget() {
        waiting?.cancel()
        watching?.cancel()
        wanted = nil
    }
}
