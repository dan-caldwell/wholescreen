import Foundation

// Everything Wholescreen asks of the Mac, and everything the Mac tells it. The
// app implements this with the Accessibility API and friends; the tests and the demo
// with windows that are only pretend.

/// A rectangle on the screen as the Accessibility API has it: points, from the top left
/// of the main display, y downwards.
public struct Rect: Codable, Equatable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x
        self.y = y
        self.w = w
        self.h = h
    }
}

public struct AppInfo: Hashable {
    /// The bundle identifier, or "window:<name>" for a window of nothing that is installed.
    public let id: String
    public let name: String
    /// The .app, for anything that can be started.
    public let path: String?

    public init(id: String, name: String, path: String?) {
        self.id = id
        self.name = name
        self.path = path
    }

    public static func == (a: AppInfo, b: AppInfo) -> Bool { a.id == b.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

public enum Side: String {
    case left, right
}

/// A window this desktop arranges: an application's own top-level window. Dialogs,
/// sheets, panels and the desktop itself are never one of these.
open class Win: Hashable {
    /// The window server's number for it, good until you log out.
    public let id: UInt32

    public init(id: UInt32) {
        self.id = id
    }

    public static func == (a: Win, b: Win) -> Bool { a === b }
    public func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

    open var title: String { "" }
    open var app: AppInfo { AppInfo(id: "window:unknown", name: "Window", path: nil) }
    /// In the system's full screen, on a space of its own.
    open var isFullscreen: Bool { false }
    open var isMinimized: Bool { false }
    open var isResizable: Bool { true }
    open var frame: Rect? { nil }

    /// Move and size it. A window that is in full screen leaves it first.
    open func setFrame(_ rect: Rect) {}
    open func setFullscreen(_ on: Bool) {}
    open func setMinimized(_ on: Bool) {}
    /// Ask it to close; it may ask about unsaved work instead.
    open func close() {}
}

/// What is put to Claude about a window.
public final class Question {
    public var question: String
    public var title: String?
    public var app: String?
    public var uri: String?
    public var text: String?
    /// Whether `text` is the whole page as the browser has it.
    public var whole = false
    /// A picture of the window: base64 PNG.
    public var picture: String?

    public init(question: String) {
        self.question = question
    }
}

public protocol SystemDelegate: AnyObject {
    func windowCreated(_ w: Win)
    func windowGone(_ w: Win)
    /// The window with the keyboard may have changed.
    func focusChanged()
    func titleChanged(_ w: Win)
    func fullscreenChanged(_ w: Win)
    /// A window is asking something ("Save changes?").
    func sheetAppeared(on w: Win)
    func screensChanged()
    func appsChanged()
}

public protocol System: AnyObject {
    var delegate: SystemDelegate? { get set }
    /// Changes when window numbers stop meaning what they did.
    var sessionID: String { get }
    /// Milliseconds since the epoch.
    func now() -> Double
    @discardableResult func later(_ ms: Double, _ fn: @escaping () -> Void) -> Cancel
    func log(_ text: String)
    /// Tell the user something when there is no layer up to say it on.
    func notify(_ text: String)
    /// Nil when the desktop can be entered; otherwise why not.
    func problem() -> String?

    // ----- windows -----

    /// Start or stop following the session: windows coming and going, focus moving.
    func watch(_ on: Bool)
    /// Every application's own top-level windows, the one in front first.
    func windows() -> [Win]
    func focusedWindow() -> Win?
    /// The screen the window is on, less what the system keeps for itself.
    func workArea(of w: Win) -> Rect
    /// Bring windows to the front in this order. The last gets the keyboard.
    func front(_ wins: [Win])
    /// A black sheet directly under this window, so that one that cannot fill the
    /// screen has nothing showing around it. Nil takes it away.
    func setBackdrop(under w: Win?)
    /// Dim one window: the pane of a split that does not have the keyboard.
    func setDim(_ w: Win?)
    /// Put the Dock and the menu bar away. Returns how they were set, to give back later.
    func hideChrome() -> Chrome?
    func restoreChrome(_ was: Chrome)
    /// Turn the Focus that holds notifications on or off. False if there is none.
    func holdNotifications(_ on: Bool) -> Bool

    // ----- apps -----

    func installedApps() -> [AppInfo]
    func app(_ id: String) -> AppInfo?
    /// What the home screen starts with: the apps kept in the Dock.
    func defaultFavorites() -> [String]
    func isRunning(_ app: AppInfo) -> Bool
    /// Start the app, or ask one that is running for another window.
    func launch(_ app: AppInfo, newWindow: Bool) -> Bool
    /// Whether the app is something that opens web addresses.
    func isBrowser(_ app: AppInfo) -> Bool
    /// Open an address: in that browser, or else in the default one, in a window of its
    /// own if asked.
    func open(uri: String, in browser: AppInfo?, newWindow: Bool)
    /// The hue an app's icon is mostly made of. Nil if it is grey.
    func iconHue(_ app: AppInfo) -> Int?

    // ----- what a window is showing -----

    /// The address of the page a browser's window with this title is on.
    func pageAddress(appID: String, title: String, done: @escaping (String?) -> Void)
    /// The text of the page at an address, fetched again from here, if it is `title`.
    func pageText(uri: String, title: String, done: @escaping (String?) -> Void)
    /// A picture of the window as it is drawn: base64 PNG.
    func picture(of w: Win, longest: Int, done: @escaping (String?) -> Void)
    /// The text of everything in a window, by selecting all of it and copying.
    func selectAll(_ w: Win, done: @escaping (String?) -> Void)
    /// Put a question to Claude. `heard` gets the answer so far each time it grows;
    /// `done` gets (answer, problem) once, where problem is nil, "login", "missing" or a
    /// sentence. Returns something that gives up.
    func ask(_ about: Question, model: String, command: String, heard: @escaping (String) -> Void,
             done: @escaping (String, String?) -> Void) -> () -> Void
    func copy(_ text: String)

    // ----- the rest of the control center -----

    func playPause() -> Bool
    /// The system's own sleep, restart and shut down.
    func power()
    /// "82%" or "82% charging"; empty on a Mac without a battery.
    func battery() -> String
}
