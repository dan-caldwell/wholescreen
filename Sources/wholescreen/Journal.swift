import Foundation

// A log of this app's own: ~/Library/Logs/Wholescreen.log.
//
// When it started, when the desktop was entered and left, how it stopped, and anything
// it had to say in between. An agent started from the Finder has nowhere else to say
// things, and on a Mac that keeps no crash reports there is otherwise no telling a run
// that was stopped from one that fell over. So this also catches falling over: the
// signal and where it happened are written here on the way down, and so is whatever
// Swift printed about it, since the app's standard error is pointed at this file.

enum Journal {
    static let path = FileManager.default.homeDirectoryForCurrentUser.path + "/Library/Logs/Wholescreen.log"

    private static let stamp: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return format
    }()

    static var isOpen: Bool { journalFile >= 0 }

    /// A program to run should the app fall over, such as one that gives the Dock and
    /// the menu bar back; nil for none. Everything it needs is made ready now, since
    /// nothing can be made from inside a signal: there it is only handed over.
    static func onFallingOver(run path: String?, _ arguments: [String]) {
        if let old = rescue {
            rescue = nil
            for list in [old.pointee.argv, old.pointee.envp] {
                var i = 0
                while let word = list[i] {
                    free(word)
                    i += 1
                }
                list.deallocate()
            }
            posix_spawnattr_destroy(old.pointee.attributes)
            old.pointee.attributes.deallocate()
            old.deallocate()
        }
        guard let path else { return }

        func list(_ words: [String]) -> UnsafeMutablePointer<UnsafeMutablePointer<CChar>?> {
            let list = UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>.allocate(capacity: words.count + 1)
            for (i, word) in words.enumerated() { list[i] = strdup(word) }
            list[words.count] = nil
            return list
        }
        let environment = ProcessInfo.processInfo.environment
        let kept = ["HOME", "USER", "LOGNAME", "PATH", "LANG", "TMPDIR"].compactMap { key in environment[key].map { "\(key)=\($0)" } }
        let attributes = UnsafeMutablePointer<posix_spawnattr_t?>.allocate(capacity: 1)
        posix_spawnattr_init(attributes)
        // A session of its own, so that it outlives this one (launchd takes away what is
        // left of a job when the job ends).
        posix_spawnattr_setflags(attributes, Int16(POSIX_SPAWN_SETSID))
        let made = UnsafeMutablePointer<Rescue>.allocate(capacity: 1)
        made.initialize(to: Rescue(argv: list([path] + arguments), envp: list(kept), attributes: attributes))
        rescue = made
    }

    static func start(at path: String = Journal.path) {
        // Past a megabyte it starts again, keeping the one before.
        if let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int, size > 1 << 20 {
            try? FileManager.default.removeItem(atPath: path + ".1")
            try? FileManager.default.moveItem(atPath: path, toPath: path + ".1")
        }
        journalFile = open(path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        // (Read once now, so that reading it from inside a signal finds it made.)
        _ = rescue
        _ = frames
        for number in [SIGSEGV, SIGBUS, SIGILL, SIGTRAP, SIGABRT, SIGFPE] { signal(number, fellOver) }
        guard journalFile >= 0 else { return }
        dup2(journalFile, STDERR_FILENO)
        NSSetUncaughtExceptionHandler { exception in
            Journal.write("uncaught exception \(exception.name.rawValue): \(exception.reason ?? "")\n" + exception.callStackSymbols.joined(separator: "\n"))
        }
    }

    static func write(_ text: String) {
        guard journalFile >= 0 else { return }
        let line = "\(stamp.string(from: Date())) \(text)\n"
        line.withCString { _ = Darwin.write(journalFile, $0, strlen($0)) }
    }
}

private struct Rescue {
    let argv: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
    let envp: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
    let attributes: UnsafeMutablePointer<posix_spawnattr_t?>
}

private var journalFile: Int32 = -1
private var rescue: UnsafeMutablePointer<Rescue>? = nil
// Room for where it was, set aside now: there is no asking for memory from inside a signal.
private let frames = UnsafeMutablePointer<UnsafeMutableRawPointer?>.allocate(capacity: 64)

/// A signal that ends the program. Only what may be done from inside one is done here:
/// nothing that asks for memory or takes a lock.
private func fellOver(_ number: Int32) {
    // First what puts things back, as a program of its own that outlives this one.
    if let made = rescue, let path = made.pointee.argv[0] {
        var child: pid_t = 0
        _ = posix_spawn(&child, path, nil, made.pointee.attributes, made.pointee.argv, made.pointee.envp)
    }
    if journalFile >= 0 {
        let said: StaticString = "fell over; the signal's number, then where it was:\n"
        _ = write(journalFile, said.utf8Start, said.utf8CodeUnitCount)
        var digits: (UInt8, UInt8, UInt8) = (UInt8(48 + number / 10 % 10), UInt8(48 + number % 10), 10)
        withUnsafeBytes(of: &digits) { _ = write(journalFile, $0.baseAddress, 3) }
        backtrace_symbols_fd(frames, backtrace(frames, 64), journalFile)
    }
    // And then fall over as it would have.
    signal(number, SIG_DFL)
    raise(number)
}
