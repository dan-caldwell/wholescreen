import Foundation

// How the `wholescreen` command talks to the app that is running: a message port
// with a name, a list of words one way and a line of text the other.

// The demo answers on a name of its own, so that it can be run (and looked at, and
// driven) while the real thing is running, without either hearing the other's commands.
private func portName(demo: Bool) -> String {
    "org.caldwell.Wholescreen.control" + (demo ? ".demo" : "")
}

final class CommandServer {
    /// Given the words of a command, returns what to print.
    var handler: (([String]) -> String)?
    private var port: CFMessagePort?

    /// False if another copy of the app already has the name.
    func start(demo: Bool) -> Bool {
        var context = CFMessagePortContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        port = CFMessagePortCreateLocal(nil, portName(demo: demo) as CFString, { _, _, data, info in
            guard let info, let data = data as Data?, let words = try? JSONDecoder().decode([String].self, from: data) else { return nil }
            let reply = Unmanaged<CommandServer>.fromOpaque(info).takeUnretainedValue().handler?(words) ?? ""
            return Unmanaged.passRetained(Data(reply.utf8) as CFData)
        }, &context, nil)
        guard let port else { return false }
        CFRunLoopAddSource(CFRunLoopGetMain(), CFMessagePortCreateRunLoopSource(nil, port, 0), .commonModes)
        return true
    }
}

/// Whether the app (or the demo) is running: whether anything has its name.
func isRunning(demo: Bool = false) -> Bool {
    CFMessagePortCreateRemote(nil, portName(demo: demo) as CFString) != nil
}

/// Send a command to the running app, or to the demo. Nil if it is not running.
func sendCommand(_ words: [String], demo: Bool = false) -> String? {
    guard let remote = CFMessagePortCreateRemote(nil, portName(demo: demo) as CFString), let data = try? JSONEncoder().encode(words) else { return nil }
    var reply: Unmanaged<CFData>?
    let status = CFMessagePortSendRequest(remote, 0, data as CFData, 5, 15, CFRunLoopMode.defaultMode.rawValue, &reply)
    guard status == kCFMessagePortSuccess else { return nil }
    return reply.map { String(decoding: $0.takeRetainedValue() as Data, as: UTF8.self) } ?? ""
}
