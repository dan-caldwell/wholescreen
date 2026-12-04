import AppKit
import WholescreenCore

// One program, two uses. Started with nothing (which is how it is started as an app) it
// is Wholescreen. Started with a word, it is the command that talks to the one
// that is running.

private let usage = """
wholescreen \(appVersion): control Wholescreen from a terminal.

  wholescreen start      start the app (it does nothing until you enter)
  wholescreen on         enter it
  wholescreen off        leave it: the Dock, the menu bar and your windows' sizes come back
  wholescreen toggle
  wholescreen status     whether it is on, and what it thinks is on screen (--json for all of it)
  wholescreen quit       leave it and stop the app
  wholescreen stop       stop the app without leaving, so that it comes back on when started again
  wholescreen restart    stop the app without leaving and start it again: it comes back in the state it was in
  wholescreen permissions   what macOS has to be asked for, and whether it has said yes
  wholescreen settings   where the settings file is
  wholescreen doctor     what it can see of this Mac: permissions, Claude Code, your apps
  wholescreen login      log Claude Code in, which asking Claude from the control center needs
  wholescreen demo       the layers over pretend windows, to look at without handing your desktop over
  wholescreen version

If it ever stops answering the keyboard, `wholescreen off` from a terminal (or over ssh)
puts everything back.

For trying things out (see the README): summon, key NAME [shift], type TEXT, shot FILE.png
With --demo, any of these goes to the demo and not to the real thing.
"""

private func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(1)
}

private func send(_ words: [String]) -> String {
    guard let reply = sendCommand(words, demo: toDemo) else {
        fail(toDemo ? "The demo is not running. Start it with: wholescreen demo" : "Wholescreen is not running. Start it with: wholescreen start")
    }
    if reply.hasPrefix("error: ") { fail(String(reply.dropFirst(7))) }
    return reply
}

/// The app this program is inside, when it is run from one: it is, by way of the link
/// install.sh makes. (Asked of the file itself, since the link is somewhere else.)
private func appBundle() -> URL? {
    var size: UInt32 = 0
    _NSGetExecutablePath(nil, &size)
    var buffer = [CChar](repeating: 0, count: Int(size) + 1)
    guard _NSGetExecutablePath(&buffer, &size) == 0 else { return nil }
    var url = URL(fileURLWithPath: String(cString: buffer)).resolvingSymlinksInPath()
    for _ in 0..<3 { url.deleteLastPathComponent() }   // Contents/MacOS/wholescreen
    return url.pathExtension == "app" ? url : nil
}

/// Start the app the way the Finder would, and not as a child of this terminal: what
/// macOS allows it is then its own, and not whatever the terminal has been allowed.
private func startApp() {
    guard let app = appBundle() else {
        fail("This wholescreen is not inside Wholescreen.app, so there is no app to start. Open the app itself, or install it with install.sh.")
    }
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.activates = false
    configuration.addsToRecentItems = false
    let done = DispatchSemaphore(value: 0)
    var problem: Error?
    NSWorkspace.shared.openApplication(at: app, configuration: configuration) { _, error in
        problem = error
        done.signal()
    }
    done.wait()
    if let problem { fail("Could not start \(app.path): \(problem.localizedDescription)") }
    // It takes its name a moment after it starts; wait for that, so that a command
    // straight after this one finds it.
    for _ in 0..<50 where !isRunning() { usleep(100_000) }
}

// With --demo a command goes to the demo, not to the real thing.
private let toDemo = CommandLine.arguments.dropFirst().first != "demo" && CommandLine.arguments.contains("--demo")
private let arguments = CommandLine.arguments.dropFirst().filter { !toDemo || $0 != "--demo" }

switch arguments.first ?? "run" {
case "run", "demo":
    let delegate = AppDelegate(demo: arguments.first == "demo", hidden: arguments.contains("--hidden"))
    let app = NSApplication.shared
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }

case "status":
    let reply = send(["status"])
    if arguments.contains("--json") {
        print(reply)
        break
    }
    guard let status = (try? JSONSerialization.jsonObject(with: Data(reply.utf8))) as? [String: Any] else { fail("It gave no answer.") }
    if let problem = status["problem"] as? String { print("cannot be entered yet: \(problem)") }
    guard status["active"] as? Bool == true else {
        print("off")
        break
    }
    var place = "home screen"
    if status["mode"] as? String != "home" {
        place = status["left"] as? String ?? "nothing"
        if let right = status["right"] as? String { place += " | \(right)" }
    }
    if let overlay = status["overlay"] as? String {
        place += " (under \(["center": "the control center", "scratch": "the scratchpad", "ask": "an answer from Claude"][overlay] ?? overlay))"
    }
    print("on: \(place)\(status["demo"] as? Bool == true ? "  [demo]" : "")")
    print("windows: \((status["windows"] as? [Any])?.count ?? 0)  groups: \((status["groups"] as? [Any])?.count ?? 0)  thoughts: \(status["thoughts"] as? Int ?? 0)")
    if status["screenRecording"] as? Bool == false && status["demo"] as? Bool != true {
        print("no Screen Recording access: cards show icons, and Claude is asked without a picture")
    }

case "start":
    if isRunning() {
        print("Wholescreen is already running.")
    } else {
        startApp()
        print("Started Wholescreen.")
    }
    print("Enter with Cmd+Shift+Escape, or: wholescreen on")

case "stop" where !toDemo:
    // Stopping without leaving: the windows' sizes, the Dock and the menu bar come back
    // now, and it walks straight back in when it is next started. (install.sh uses this
    // to put a new build in place.)
    guard isRunning() else { break }
    _ = sendCommand(["restart"])
    for _ in 0..<50 where isRunning() { usleep(100_000) }
    if isRunning() { fail("Wholescreen did not stop.") }

case "restart" where !toDemo:
    // (If it is not running this is a start: macOS quits an app itself when it is given
    // Screen Recording, and does not always bring it back.)
    if isRunning() {
        _ = sendCommand(["restart"])
        for _ in 0..<50 where isRunning() { usleep(100_000) }
        if isRunning() { fail("Wholescreen did not stop. `wholescreen quit` leaves it and stops it; failing that, see the README.") }
    }
    startApp()

case "on", "off", "toggle", "quit", "restart", "permissions", "summon", "key", "type", "shot":
    let reply = send(arguments)
    if !reply.isEmpty { print(reply) }

case "version", "--version", "-v":
    print(appVersion)

case "settings":
    print(settingsPath)

case "doctor":
    // What the app has been allowed is the app's to say: asked from here, macOS would
    // answer for the terminal this was typed in.
    if let reply = sendCommand(["status"]), let status = (try? JSONSerialization.jsonObject(with: Data(reply.utf8))) as? [String: Any] {
        func allowed(_ key: String) -> String { status[key] as? Bool == true ? "allowed" : "not allowed" }
        print("app: running\(status["demo"] as? Bool == true ? " (the demo)" : "")")
        print("accessibility: \(allowed("accessibility"))")
        print("screen recording: \(allowed("screenRecording"))")
        print("summon key: \(status["listening"] as? Bool == true ? "listening" : "not listening (it does while the desktop is on)")")
    } else {
        print("app: not running, so what it has been allowed is not known. Start it with: wholescreen start")
    }
    print("version: \(appVersion)")
    print("installed at: \(appBundle()?.path ?? "not inside an app (a build from the package, perhaps)")")
    let mac = MacSystem()
    let settings = SettingsStore(path: settingsPath).values
    print("settings: \(settingsPath)\(FileManager.default.fileExists(atPath: settingsPath) ? "" : " (not written yet)")")
    print("log: \(Journal.path)")
    print("claude: \(Claude.command(settings.claudeCommand) ?? "not found")")
    let apps = mac.installedApps()
    print("apps: \(apps.count) installed")
    let favorites = mac.defaultFavorites().compactMap { mac.app($0)?.name }
    print("in the Dock: \(favorites.isEmpty ? "nothing" : favorites.joined(separator: ", "))")
    print("browsers: \(apps.filter { mac.isBrowser($0) }.map { $0.name }.joined(separator: ", "))")
    let battery = mac.battery()
    print("battery: \(battery.isEmpty ? "none" : battery)")
    if let screen = NSScreen.screens.first {
        let m = Metrics(width: screen.frame.width, height: screen.frame.height)
        let grid = m.grid(columns: settings.gridColumns)
        print("screen: \(Int(m.W)) x \(Int(m.H)) points, 1 em = \(String(format: "%.1f", m.em)), home grid \(grid.cols) x \(grid.rows)")
    }

case "login":
    // The same program the app runs (Claude.swift): the one named in the settings,
    // claude if it is installed, or else the newest copy that comes with the Claude
    // desktop app.
    guard let claude = Claude.command(SettingsStore(path: settingsPath).values.claudeCommand) else {
        fail("Claude Code was not found. It comes with the Claude desktop app, or see https://code.claude.com for installing it on its own.")
    }
    let words = [claude, "auth", "login"]
    var argv = words.map { strdup($0) } + [nil]
    execv(claude, &argv)
    fail("Could not run \(claude).")

case "help", "-h", "--help":
    print(usage)

default:
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(2)
}
