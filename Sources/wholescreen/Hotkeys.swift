import AppKit
import Carbon.HIToolbox

// The two keys that work from anywhere: the tap that raises the control center, and the
// one that enters and leaves.

/// A modifier key tapped by itself: pressed and let go with nothing else in between.
///
/// It listens to every key and click in the session, which is the only way to know
/// that nothing else was pressed: Cmd+Tab never reaches an application as a key, so
/// anything that only watched what applications are sent would take every quick Cmd+Tab
/// for a tap. It only listens; no key passes through here on its way to anything, so
/// nothing waits on this app.
final class SummonKey {
    var onTap: (() -> Void)?
    /// Whether the session is being listened to. Without it (no Accessibility access,
    /// or the demo) the layers' own window still hears taps while it has the keyboard.
    private(set) var listening = false

    private var codes: Set<Int64> = []
    private var mask: CGEventFlags = []
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var armedAt = 0.0
    private var armedCode: Int64 = -1

    private static let modifiers: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift, .maskSecondaryFn]
    // Longer than this and it was held, not tapped.
    private static let longest = 0.6

    /// cmd, left-cmd, right-cmd, option, left-option, right-option, control, fn; or
    /// nothing, for no key at all.
    func set(_ spec: String) {
        let name = spec.lowercased().replacingOccurrences(of: "_", with: "-").trimmingCharacters(in: .whitespaces)
        let left = name.hasPrefix("left-"), right = name.hasPrefix("right-")
        func pick(_ l: Int64, _ r: Int64) -> Set<Int64> { left ? [l] : right ? [r] : [l, r] }
        if name.contains("cmd") || name.contains("command") {
            codes = pick(55, 54)
            mask = .maskCommand
        } else if name.contains("opt") || name.contains("alt") {
            codes = pick(58, 61)
            mask = .maskAlternate
        } else if name.contains("control") || name.contains("ctrl") {
            codes = pick(59, 62)
            mask = .maskControl
        } else if name.contains("fn") || name.contains("globe") {
            codes = [63]
            mask = .maskSecondaryFn
        } else {
            codes = []
            mask = []
        }
        armedCode = -1
    }

    func start() {
        // Without Accessibility access macOS would hand over a listener that hears
        // nothing, and ask the user about Input Monitoring besides.
        guard tap == nil, AXIsProcessTrusted() else { return }
        let events: [CGEventType] = [.flagsChanged, .keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        let wanted = events.reduce(CGEventMask(0)) { $0 | (1 << CGEventMask($1.rawValue)) }
        let context = Unmanaged.passUnretained(self).toOpaque()
        tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly, eventsOfInterest: wanted, callback: { _, type, event, context in
            if let context { Unmanaged<SummonKey>.fromOpaque(context).takeUnretainedValue().heard(type, event) }
            return Unmanaged.passUnretained(event)
        }, userInfo: context)
        guard let tap else { return }
        source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        listening = true
    }

    func stop() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        tap = nil
        source = nil
        listening = false
    }

    private func heard(_ type: CGEventType, _ event: CGEvent) {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            // macOS stops telling a listener that was slow to take what it was told.
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            armedCode = -1
            return
        }
        if type == .flagsChanged {
            modifier(event.getIntegerValueField(.keyboardEventKeycode), event.flags)
        } else {
            armedCode = -1
        }
    }

    /// A modifier key went down or came up.
    func modifier(_ code: Int64, _ flags: CGEventFlags) {
        let held = flags.intersection(Self.modifiers)
        let now = ProcessInfo.processInfo.systemUptime
        if codes.contains(code) && held == mask {
            armedAt = now
            armedCode = code
        } else if codes.contains(code) && held.isEmpty && armedCode == code {
            armedCode = -1
            if now - armedAt < Self.longest { onTap?() }
        } else {
            armedCode = -1
        }
    }

    /// Anything else was pressed: whatever is being held is not a tap.
    func other() {
        armedCode = -1
    }
}

/// A key with modifiers that works whatever application is in front, such as
/// "cmd+shift+escape". No permission is needed for it: the system delivers it, and no
/// other application sees it.
final class HotKey {
    var onPress: (() -> Void)?
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?

    private static let keys: [String: Int] = {
        var keys: [String: Int] = [
            "escape": kVK_Escape, "esc": kVK_Escape, "space": kVK_Space, "return": kVK_Return, "enter": kVK_Return, "tab": kVK_Tab,
            "delete": kVK_Delete, "backspace": kVK_Delete, "home": kVK_Home, "end": kVK_End, "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
            "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow, "`": kVK_ANSI_Grave, "grave": kVK_ANSI_Grave,
            "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket, "\\": kVK_ANSI_Backslash,
            ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period, "/": kVK_ANSI_Slash,
            "f1": kVK_F1, "f2": kVK_F2, "f3": kVK_F3, "f4": kVK_F4, "f5": kVK_F5, "f6": kVK_F6, "f7": kVK_F7, "f8": kVK_F8, "f9": kVK_F9,
            "f10": kVK_F10, "f11": kVK_F11, "f12": kVK_F12,
        ]
        let letters = [kVK_ANSI_A, kVK_ANSI_B, kVK_ANSI_C, kVK_ANSI_D, kVK_ANSI_E, kVK_ANSI_F, kVK_ANSI_G, kVK_ANSI_H, kVK_ANSI_I, kVK_ANSI_J, kVK_ANSI_K,
                       kVK_ANSI_L, kVK_ANSI_M, kVK_ANSI_N, kVK_ANSI_O, kVK_ANSI_P, kVK_ANSI_Q, kVK_ANSI_R, kVK_ANSI_S, kVK_ANSI_T, kVK_ANSI_U, kVK_ANSI_V,
                       kVK_ANSI_W, kVK_ANSI_X, kVK_ANSI_Y, kVK_ANSI_Z]
        for (i, code) in letters.enumerated() { keys[String(UnicodeScalar(UInt8(97 + i)))] = code }
        let digits = [kVK_ANSI_0, kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5, kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]
        for (i, code) in digits.enumerated() { keys[String(i)] = code }
        return keys
    }()

    /// Bind it. False if the words do not name a key, or the system would not have it
    /// (something else has it already).
    @discardableResult
    func set(_ spec: String) -> Bool {
        clear()
        var modifiers = 0
        var key: Int?
        for part in spec.lowercased().split(whereSeparator: { $0 == "+" || $0 == " " }).map(String.init) {
            switch part {
            case "cmd", "command", "super": modifiers |= cmdKey
            case "shift": modifiers |= shiftKey
            case "opt", "option", "alt": modifiers |= optionKey
            case "ctrl", "control": modifiers |= controlKey
            default:
                // A letter or a sign is the key that types it on this keyboard, which on
                // another layout than the US one is in another place.
                if part.count == 1, let character = part.first, !"0123456789".contains(character), let code = Keys.code(for: character) {
                    key = Int(code)
                } else {
                    key = Self.keys[part]
                }
            }
        }
        guard let key, modifiers != 0 else { return false }

        if handler == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
                if let context { Unmanaged<HotKey>.fromOpaque(context).takeUnretainedValue().onPress?() }
                return noErr
            }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        let id = EventHotKeyID(signature: OSType(0x57485343), id: 1)     // 'WHSC'
        return RegisterEventHotKey(UInt32(key), UInt32(modifiers), id, GetApplicationEventTarget(), 0, &ref) == noErr
    }

    func clear() {
        if let ref { UnregisterEventHotKey(ref) }
        ref = nil
    }
}
