import WholescreenCore
import XCTest
@testable import wholescreen

// The parts of the app that can be tried without a screen or anyone's permission.

final class AppTests: XCTestCase {
    func testReadingAPage() {
        let html = """
        <!doctype html><html><head><title>Fish &amp; Chips (3)</title>
        <style>p { color: red; } /* a < b */</style>
        <script>if (a < b && c > d) { document.write("<p>not this</p>"); }</script></head>
        <body><nav><a href="/">Home</a></nav>
        <!-- <p>nor this</p> -->
        <h1>Fish &amp; Chips</h1>
        <p>Best eaten   with <b>salt</b>,
           and&nbsp;vinegar.</p>
        <ul><li>Cod</li><li>Haddock &#8212; when there is any</li></ul>
        <img alt="a > b" src="x.png"><footer>Copyright</footer></body></html>
        """
        let page = Pages.read(html)
        XCTAssertEqual(page.title, "Fish & Chips (3)")
        XCTAssertEqual(page.text, "Fish & Chips\nBest eaten with salt, and vinegar.\nCod\nHaddock — when there is any")
    }

    func testAPageThatIsNotClosedProperly() {
        let page = Pages.read("<title>Half</title><p>One<p>Two<script>var x = '</p>'")
        XCTAssertEqual(page.title, "Half")
        XCTAssertEqual(page.text, "One\nTwo")
        XCTAssertEqual(Pages.read("").text, "")
        XCTAssertEqual(Pages.read("no tags at all, 1 < 2").text, "no tags at all, 1")
    }

    func testAskingABrowserWhereItIs() throws {
        let chrome = try XCTUnwrap(Pages.script(for: "com.google.Chrome"))
        let safari = try XCTUnwrap(Pages.script(for: "com.apple.Safari"))
        XCTAssertNil(Pages.script(for: "org.mozilla.firefox"), "Firefox cannot be asked")
        XCTAssertTrue(chrome.contains("tell application id \"com.google.Chrome\""))
        XCTAssertTrue(chrome.contains("URL of active tab of w"))
        XCTAssertTrue(safari.contains("URL of current tab of w"))
        for script in [chrome, safari] {
            // Inside the tell, `tab` is the browser's word for one of its tabs, and
            // joined to text it is the letters t, a, b: every line came back as
            // "https://…tabTitle", which is no address at all. So the separator is
            // made before the browser is spoken to, and that word is never used bare.
            let spoken = script.components(separatedBy: "tell application id")[1]
            XCTAssertFalse(spoken.contains("& tab &"))
            XCTAssertTrue(script.hasPrefix("set sep to character id 9"))
        }
        // With WHOLESCREEN_SCRIPT_DIR set, the scripts are left there to be tried by hand.
        if let directory = ProcessInfo.processInfo.environment["WHOLESCREEN_SCRIPT_DIR"] {
            try chrome.write(toFile: directory + "/chrome.applescript", atomically: true, encoding: .utf8)
            try safari.write(toFile: directory + "/safari.applescript", atomically: true, encoding: .utf8)
        }
    }

    func testAddressesThatAreNotAskedForAgain() {
        func may(_ address: String) -> Bool { Pages.mayAskAgain(URL(string: address)!) }
        XCTAssertTrue(may("https://www.swift.org/documentation/"))
        XCTAssertTrue(may("https://en.wikipedia.org/wiki/Sewing?oldid=12"))
        XCTAssertTrue(may("https://duckduckgo.com/?q=linen+weights"))
        XCTAssertTrue(may("https://example.com/design/author/united-states-passage"), "words that only contain the secret ones")
        XCTAssertFalse(may("https://example.com/welcome?token=abc"))
        XCTAssertFalse(may("https://example.com/files/a.pdf?X-Amz-Signature=abc&X-Amz-Expires=60"))
        XCTAssertFalse(may("https://example.com/account/password-reset/abc"))
        XCTAssertFalse(may("https://example.com/auth/callback?code=abc&state=xyz"))
        XCTAssertFalse(may("https://user:secret@example.com/"))
        XCTAssertFalse(may("file:///etc/hosts"))
        XCTAssertFalse(may("ftp://example.com/"))
    }

    func testOnlyIdentifiersGoIntoAScript() {
        XCTAssertNil(Pages.script(for: "com.google.Chrome\" to do shell script \"x"))
        XCTAssertNil(Pages.script(for: ""))
        XCTAssertNotNil(Pages.script(for: "com.google.Chrome.canary"))
    }

    func testFindingTheKeyThatTypesALetter() throws {
        // Whatever the layout, every letter of the alphabet a shortcut uses is somewhere.
        for letter in "acn" { XCTAssertNotNil(Keys.code(for: letter), "\(letter)") }
        // On the US layout (the CI machines', and the one the fallbacks are from) they
        // are where the fallbacks say.
        if Keys.layoutID() == "com.apple.keylayout.US" {
            XCTAssertEqual(Keys.code(for: "a"), 0)
            XCTAssertEqual(Keys.code(for: "c"), 8)
            XCTAssertEqual(Keys.code(for: "N"), 45)
        }
    }

    func testPickingAWindowsPageFromTheAnswer() {
        let answer = "https://mail.example/inbox\tInbox (12) - Mail\nhttps://www.swift.org/\tSwift.org\nabout:blank\t\n"
        XCTAssertEqual(Pages.pick(answer, title: "Swift.org"), "https://www.swift.org/")
        XCTAssertEqual(Pages.pick(answer, title: "Inbox (3) - Mail"), "https://mail.example/inbox", "a count in brackets comes and goes")
        XCTAssertNil(Pages.pick(answer, title: "Somewhere else"))
        XCTAssertNil(Pages.pick("", title: "Swift.org"))
        // What the first version of the script sent back.
        XCTAssertNil(Pages.pick("https://www.swift.org/tabSwift.org\n", title: "Swift.org"))
    }

    func testBrowsersThatTakeANewWindow() {
        XCTAssertTrue(Pages.takesNewWindowFlag("com.google.chrome"))
        XCTAssertTrue(Pages.takesNewWindowFlag("com.google.chrome.beta"))
        XCTAssertTrue(Pages.takesNewWindowFlag("org.mozilla.firefox"))
        XCTAssertFalse(Pages.takesNewWindowFlag("com.apple.safari"))
        XCTAssertFalse(Pages.takesNewWindowFlag("com.google.chromecast"))
    }

    // Key codes: 55 and 54 are the Command keys, 58 the left Option, 56 Shift.
    func testATapOfTheSummonKey() {
        let key = SummonKey()
        var taps = 0
        key.onTap = { taps += 1 }
        key.set("cmd")

        key.modifier(55, .maskCommand)
        key.modifier(55, [])
        XCTAssertEqual(taps, 1, "pressed and let go")

        key.modifier(54, .maskCommand)
        key.modifier(54, [])
        XCTAssertEqual(taps, 2, "either Command key")

        key.modifier(55, .maskCommand)
        key.other()
        key.modifier(55, [])
        XCTAssertEqual(taps, 2, "Cmd+something is not a tap")

        key.modifier(55, .maskCommand)
        key.modifier(56, [.maskCommand, .maskShift])
        key.modifier(56, .maskCommand)
        key.modifier(55, [])
        XCTAssertEqual(taps, 2, "nor is Cmd with another modifier")

        key.modifier(56, .maskShift)
        key.modifier(55, [.maskShift, .maskCommand])
        key.modifier(55, .maskShift)
        XCTAssertEqual(taps, 2, "nor Command pressed while Shift is held")

        key.modifier(58, .maskAlternate)
        key.modifier(58, [])
        XCTAssertEqual(taps, 2, "and Option is a different key")
    }

    func testOneSideOfTheKeyboard() {
        let key = SummonKey()
        var taps = 0
        key.onTap = { taps += 1 }
        key.set("right-option")
        key.modifier(58, .maskAlternate)
        key.modifier(58, [])
        XCTAssertEqual(taps, 0)
        key.modifier(61, .maskAlternate)
        key.modifier(61, [])
        XCTAssertEqual(taps, 1)
        key.set("")
        key.modifier(61, .maskAlternate)
        key.modifier(61, [])
        XCTAssertEqual(taps, 1, "no key at all")
    }

    func testFindingClaudeCode() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["WHOLESCREEN_CLAUDE"] != nil, "WHOLESCREEN_CLAUDE is set, and wins over the settings")
        // Whatever is named in the settings is taken at its word.
        XCTAssertEqual(Claude.command("/somewhere/claude"), "/somewhere/claude")
        XCTAssertEqual(Claude.command("~/bin/claude"), NSHomeDirectory() + "/bin/claude")
    }

    func testBringingOverWhatKeyboardDesktopKept() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wholescreen-migration-\(UUID().uuidString)").path
        defer { try? FileManager.default.removeItem(atPath: root) }
        let old = root + "/keyboard-desktop", new = root + "/Wholescreen"
        try FileManager.default.createDirectory(atPath: old, withIntermediateDirectories: true)

        // The old app was on when it stopped, with a window resized and the Dock away.
        let state = """
        {"active": true, "session": "s1", "seq": 2, "held": true, "fullscreened": [7],
         "thoughts": [{"id": "t1", "text": "buy thread", "at": 1, "done": false}],
         "groups": [{"id": "g1", "name": "Sewing", "at": 1, "windows": []}],
         "restore": {"42": {"rect": {"x": 0, "y": 0, "w": 10, "h": 10}, "full": false}},
         "chrome": {"dock": true, "menuBar": true}}
        """
        try Data(state.utf8).write(to: URL(fileURLWithPath: old + "/state.json"))
        try Data(#"{"grid-columns": 6}"#.utf8).write(to: URL(fileURLWithPath: old + "/settings.json"))

        XCTAssertTrue(Migration.run(from: old, into: new))
        let settings = SettingsStore(path: new + "/settings.json").values
        XCTAssertEqual(settings.gridColumns, 6)
        let moved = try JSONDecoder().decode(StateData.self, from: Data(contentsOf: URL(fileURLWithPath: new + "/state.json")))
        XCTAssertEqual(moved.thoughts.map(\.text), ["buy thread"])
        XCTAssertEqual(moved.groups.map(\.name), ["Sewing"])
        XCTAssertFalse(moved.active, "it starts off")
        XCTAssertTrue(moved.restore.isEmpty, "windows are known by numbers only the old app knew")
        XCTAssertTrue(moved.fullscreened.isEmpty)
        XCTAssertEqual(moved.chrome, Chrome(dock: true, menuBar: true), "so that starting gives back what the old app left away")
        XCTAssertTrue(moved.held)

        // Once there is a directory of its own, nothing is brought over again.
        try Data(#"{"grid-columns": 9}"#.utf8).write(to: URL(fileURLWithPath: old + "/settings.json"))
        XCTAssertFalse(Migration.run(from: old, into: new))
        XCTAssertEqual(SettingsStore(path: new + "/settings.json").values.gridColumns, 6)
        // And with nothing to bring over, nothing is made.
        XCTAssertFalse(Migration.run(from: root + "/nowhere", into: root + "/other"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root + "/other"))
    }

    /// `wholescreen stop` and a SIGTERM ask the app to quit from a block on the main
    /// queue, and AppKit waits for the app's answer inside that block, in the modal panel
    /// run loop mode. The main queue is not served again there, so an answer sent by way
    /// of it never came, and the app never quit (1.0.0).
    func testQuittingFromABlockOnTheMainQueueIsAnswered() {
        let mac = MacSystem()
        var answered = false, answeredInside = false
        let done = expectation(description: "the block ran")
        DispatchQueue.main.async {
            mac.settle(within: 5) { answered = true }
            let until = Date().addingTimeInterval(1.5)
            while !answered && Date() < until {
                RunLoop.main.run(mode: .modalPanel, before: Date().addingTimeInterval(0.02))
            }
            answeredInside = answered
            done.fulfill()
        }
        wait(for: [done], timeout: 4)
        XCTAssertTrue(answeredInside, "answered while still inside the block")
    }
}
