import ApplicationServices
import Foundation

// The few things there is no public way to do: learn a window's number from its
// accessibility element, and bring one particular window of another application to the
// front. They are what every window switcher for the Mac uses. They are looked up by
// name when the app starts rather than linked against, so that a macOS which has taken
// one away leaves this app running, with the public second best in its place.

enum Private {
    private typealias GetWindow = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private typealias GetProcess = @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus
    private typealias SetFront = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, CGWindowID, UInt32) -> CGError
    private typealias PostEvent = @convention(c) (UnsafeMutablePointer<ProcessSerialNumber>, UnsafeMutablePointer<UInt8>) -> CGError
    private typealias WindowImage = @convention(c) (CGRect, UInt32, CGWindowID, UInt32) -> Unmanaged<CGImage>?

    private static func symbol<T>(_ name: String, _ type: T.Type) -> T? {
        _ = skyLight
        guard let address = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
        return unsafeBitCast(address, to: type)
    }

    private static let skyLight = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY)
    private static let getWindow = symbol("_AXUIElementGetWindow", GetWindow.self)
    private static let getProcess = symbol("GetProcessForPID", GetProcess.self)
    private static let setFront = symbol("_SLPSSetFrontProcessWithOptions", SetFront.self)
    private static let postEvent = symbol("SLPSPostEventRecordTo", PostEvent.self)
    private static let windowImage = symbol("CGWindowListCreateImage", WindowImage.self)

    /// The window server's number for the window behind an accessibility element.
    static func windowID(_ element: AXUIElement) -> CGWindowID? {
        guard let getWindow else { return nil }
        var id: CGWindowID = 0
        return getWindow(element, &id) == .success && id != 0 ? id : nil
    }

    /// Bring one window of another application to the front and give it the keyboard,
    /// without bringing the application's other windows with it. False if that cannot
    /// be done this way.
    static func front(pid: pid_t, window: CGWindowID) -> Bool {
        guard let getProcess, let setFront, let postEvent else { return false }
        var psn = ProcessSerialNumber()
        guard getProcess(pid, &psn) == noErr else { return false }
        // 0x200: as if the user had asked for it.
        guard setFront(&psn, window, 0x200) == .success else { return false }
        // And tell the application which of its windows is the key one: a pair of
        // records in the form the window server itself sends.
        var bytes = [UInt8](repeating: 0, count: 0xf8)
        bytes[0x04] = 0xf8
        bytes[0x3a] = 0x10
        withUnsafeBytes(of: window) { id in
            for i in 0..<4 { bytes[0x3c + i] = id[i] }
        }
        for i in 0x20..<0x30 { bytes[i] = 0xff }
        bytes[0x08] = 0x01
        _ = postEvent(&psn, &bytes)
        bytes[0x08] = 0x02
        _ = postEvent(&psn, &bytes)
        return true
    }

    /// A picture of one of this app's own windows as it is on screen. (The call is
    /// gone from the headers, in favour of one that needs the user's permission even
    /// for that.)
    static func picture(ofOwnWindow id: CGWindowID) -> CGImage? {
        // .optionIncludingWindow, and .boundsIgnoreFraming | .bestResolution
        windowImage?(.null, 1 << 3, id, 1 << 0 | 1 << 3)?.takeRetainedValue()
    }
}
