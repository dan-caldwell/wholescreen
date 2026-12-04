import XCTest
@testable import WholescreenCore

// Wholescreen driven the way a person drives it: with keys, over a Mac that is
// only pretend (FakeSystem). Each test is a walk through one part of it.

final class Rig {
    let sys = FakeSystem()
    let session: Session
    var d: Desktop { session.desktop }
    var v: Controller { session.view }

    let safari = AppInfo(id: "com.apple.Safari", name: "Safari", path: "/Applications/Safari.app")
    let chrome = AppInfo(id: "com.google.Chrome", name: "Google Chrome", path: "/Applications/Google Chrome.app")
    let notes = AppInfo(id: "com.apple.Notes", name: "Notes", path: "/System/Applications/Notes.app")
    let mail = AppInfo(id: "com.apple.mail", name: "Mail", path: "/System/Applications/Mail.app")
    let terminal = AppInfo(id: "com.apple.Terminal", name: "Terminal", path: "/System/Applications/Utilities/Terminal.app")
    let maps = AppInfo(id: "com.apple.Maps", name: "Maps", path: "/System/Applications/Maps.app")

    var page: FakeWin!, shell: FakeWin!, inbox: FakeWin!, trip: FakeWin!

    init(statePath: String? = nil, settingsPath: String? = nil, windows: Bool = true) {
        sys.apps = [safari, chrome, notes, mail, terminal, maps]
        sys.docked = [safari.id, mail.id, notes.id]
        sys.browsers = [safari.id, chrome.id]
        sys.opens = [maps.id: "Maps", notes.id: "New note"]
        sys.pages = ["Swift.org": "https://www.swift.org/"]
        if windows {
            trip = sys.open("Trip to Lisbon", app: notes)
            inbox = sys.open("Inbox (3)", app: mail)
            shell = sys.open("zsh", app: terminal)
            page = sys.open("Swift.org", app: safari)
        }
        session = Session(system: sys, settingsPath: settingsPath, statePath: statePath)
        session.view.screen = (1440, 900)
    }

    func enter() {
        session.enter()
        sys.advance(50)
        _ = sys.take()
    }

    /// Press keys, letting things settle after each.
    func keys(_ keys: String...) {
        for key in keys {
            v.key(key)
            sys.advance(60)
        }
    }

    func type(_ text: String) {
        switch v.scene?.field {
        case .search: v.setQuery(v.ui.cc.query + text)
        case .name: v.setName(text)
        case .scratch: v.setScratchText(v.ui.scratch.text + text)
        default: XCTFail("no field has the keyboard")
        }
        sys.advance(60)
    }

    func summon() {
        v.summon()
        sys.advance(500)
    }

    /// The user goes to a window by some means of their own (a click, Cmd+Tab). Focus
    /// changes in the moment after this desktop has switched windows are taken to be
    /// the tail of that switch, so this waits for it to be over first.
    func focus(_ w: FakeWin) {
        sys.advance(500)
        sys.userFocus(w)
        sys.advance(50)
    }

    var home: [String: Any] { v.homeStatus() }
    var index: Int { home["index"] as! Int }
    var selected: String? { home["selected"] as? String }
}

final class DesktopTests: XCTestCase {
    func testEnterAndLeave() {
        let r = Rig()
        let before = r.sys.all.map { $0.rect }
        r.session.enter()
        r.sys.advance(50)
        XCTAssertTrue(r.d.active)
        XCTAssertEqual(r.d.mode, .home)
        XCTAssertEqual(r.v.scene?.wanted, true)
        XCTAssertNotNil(r.v.scene?.home)
        XCTAssertTrue(r.d.left === r.page, "the window that was in front is the one to go back to")
        XCTAssertEqual(r.sys.chrome, Chrome(dock: true, menuBar: true))
        XCTAssertTrue(r.sys.all.allSatisfy { $0.rect == r.sys.area }, "every window fills the screen")
        XCTAssertEqual(r.d.mru().map { $0.title }, ["Swift.org", "zsh", "Inbox (3)", "Trip to Lisbon"])

        r.session.exit()
        XCTAssertFalse(r.d.active)
        XCTAssertEqual(r.v.scene?.wanted, false)
        XCTAssertEqual(r.sys.chrome, Chrome(dock: false, menuBar: false))
        XCTAssertEqual(r.sys.all.map { $0.rect }, before, "windows are back where they were")
        XCTAssertFalse(r.session.state.data.active)
        XCTAssertTrue(r.session.state.data.restore.isEmpty)
    }

    func testCannotEnterWithoutPermission() {
        let r = Rig()
        r.sys.trouble = "Accessibility is off"
        r.session.enter()
        XCTAssertFalse(r.d.active)
        XCTAssertEqual(r.sys.messages, ["Accessibility is off"])
    }

    func testHomeGrid() {
        let r = Rig()
        r.enter()
        let cols = r.home["columns"] as! Int
        XCTAssertEqual(cols, 8)
        // Three favorites, Terminal because it is running, and the scratchpad.
        XCTAssertEqual(r.home["tiles"] as? Int, 5)
        XCTAssertEqual(r.selected, "Safari")
        r.keys("ArrowRight")
        XCTAssertEqual(r.index, 1)
        r.keys("ArrowLeft", "ArrowLeft")
        XCTAssertEqual(r.index, 0, "Left stops at the first")
        r.keys("End")
        XCTAssertEqual(r.selected, "Scratchpad")
        r.keys("Home", "Tab")
        XCTAssertEqual(r.home["tab"] as? String, "all")
        XCTAssertEqual(r.home["tiles"] as? Int, 6)
        XCTAssertEqual(r.selected, "Google Chrome", "all the apps are in order of name")
        r.keys("-")
        XCTAssertEqual(r.home["columns"] as? Int, cols + 1)
        r.keys("+")
        XCTAssertEqual(r.home["columns"] as? Int, cols)
        r.keys("Tab")
        XCTAssertEqual(r.home["tab"] as? String, "groups")
        XCTAssertEqual(r.v.scene?.home?.title, "No groups")
        r.v.key("Tab", shift: true)
        XCTAssertEqual(r.home["tab"] as? String, "all")
    }

    func testGridRowsFollowTheSelection() {
        let r = Rig()
        r.sys.apps += (0..<60).map { AppInfo(id: "test.app\($0)", name: String(format: "App %02d", $0), path: "/Applications/App\($0).app") }
        r.enter()
        r.keys("Tab")
        let cols = r.home["columns"] as! Int, rows = r.home["rows"] as! Int, tiles = r.home["tiles"] as! Int
        XCTAssertGreaterThan(tiles, cols * rows)
        r.keys("ArrowDown", "ArrowRight")
        XCTAssertEqual(r.index, cols + 1)
        r.keys("PageDown")
        XCTAssertEqual(r.index, cols + 1 + cols * rows)
        XCTAssertGreaterThan(r.v.scene!.home!.firstRow, 0, "the rows slid to keep the selected tile on screen")
        r.keys("End", "ArrowUp", "ArrowDown")
        XCTAssertEqual(r.index, tiles - 1, "the last row can be reached, and left again")
        // Only the rows on screen and one either side are ever handed over to be drawn.
        XCTAssertLessThanOrEqual(r.v.scene!.home!.tiles.count, (rows + 2) * cols)
    }

    func testFavorites() {
        let r = Rig()
        r.enter()
        XCTAssertEqual(r.d.favorites().map { $0.app.name }, ["Safari", "Mail", "Notes"])
        // Terminal is on the first page because it is running; F keeps it there.
        r.keys("ArrowRight", "ArrowRight", "ArrowRight")
        XCTAssertEqual(r.selected, "Terminal")
        XCTAssertEqual(r.home["favorite"] as? Bool, false)
        r.keys("f")
        XCTAssertEqual(r.d.favorites().map { $0.app.name }, ["Safari", "Mail", "Notes", "Terminal"])
        XCTAssertEqual(r.session.settings.values.homeApps, "com.apple.Safari, com.apple.mail, com.apple.Notes, com.apple.Terminal")

        // Carry it to the front, then think better of it.
        r.keys("m")
        XCTAssertEqual(r.home["moving"] as? Bool, true)
        r.keys("Home")
        XCTAssertEqual(r.d.favorites().map { $0.app.name }, ["Terminal", "Safari", "Mail", "Notes"])
        XCTAssertEqual(r.selected, "Terminal")
        r.keys("Escape")
        XCTAssertEqual(r.d.favorites().map { $0.app.name }, ["Safari", "Mail", "Notes", "Terminal"])
        XCTAssertEqual(r.index, 3)

        // And this time leave it one to the left.
        r.keys("m", "ArrowLeft", "Enter")
        XCTAssertEqual(r.d.favorites().map { $0.app.name }, ["Safari", "Mail", "Terminal", "Notes"])
        XCTAssertEqual(r.home["moving"] as? Bool, false)
        r.keys("f")
        XCTAssertEqual(r.d.favorites().map { $0.app.name }, ["Safari", "Mail", "Notes"])
    }

    func testOpeningFromHome() {
        let r = Rig()
        r.enter()
        // Mail is running: Enter goes to its window.
        r.keys("ArrowRight", "Enter")
        XCTAssertEqual(r.d.mode, .focus)
        XCTAssertTrue(r.d.current === r.inbox)
        XCTAssertTrue(r.d.prev === r.page)
        XCTAssertEqual(r.v.scene?.wanted, false)
        XCTAssertTrue(r.sys.take().contains("front Inbox (3)"))
        XCTAssertTrue(r.sys.focused === r.inbox)

        // Maps is not: it is started, and its window comes to the front when it appears.
        r.summon()
        r.keys("h", "Tab")
        while r.selected != "Maps" { r.keys("ArrowRight") }
        r.keys("Enter")
        XCTAssertTrue(r.sys.take().contains("launch com.apple.Maps"))
        XCTAssertEqual(r.v.scene?.home?.status, "Opening Maps…")
        r.sys.advance(600)
        XCTAssertEqual(r.d.mode, .focus)
        XCTAssertEqual(r.d.current?.title, "Maps")

        // N on a running app asks it for another window.
        r.summon()
        r.keys("h")
        while r.selected != "Notes" { r.keys("ArrowRight") }
        r.keys("n")
        XCTAssertTrue(r.sys.take().contains("launch com.apple.Notes new window"))
        r.sys.advance(600)
        XCTAssertEqual(r.d.current?.title, "New note")
        XCTAssertEqual(r.d.windowsOf(r.notes.id).count, 2)
    }

    func testHomeShelf() {
        let r = Rig()
        r.sys.open("Second page", app: r.safari)
        r.enter()
        XCTAssertEqual(r.v.scene?.home?.shelfLabel, "OPEN WINDOWS")
        XCTAssertEqual(r.v.scene?.home?.cards.map { $0.title }, ["Second page", "Swift.org"])
        r.keys("w", "ArrowRight")
        XCTAssertEqual(r.home["row"] as? String, "cards")
        XCTAssertEqual(r.v.scene?.home?.cards.map { $0.on }, [false, true])
        r.keys("Enter")
        XCTAssertTrue(r.d.current === r.page)
        XCTAssertEqual(r.d.mode, .focus)
    }

    func testEscapeOnHomeGoesBackToTheWindow() {
        let r = Rig()
        r.enter()
        r.keys("Escape")
        XCTAssertEqual(r.d.mode, .focus)
        XCTAssertTrue(r.d.current === r.page)
        XCTAssertEqual(r.v.scene?.wanted, false)
    }

    func testControlCenter() {
        let r = Rig()
        r.enter()
        r.keys("Escape")
        r.summon()
        XCTAssertEqual(r.v.overlay, .center)
        let center = r.v.scene!.center!
        XCTAssertEqual(center.status, "4 windows")
        XCTAssertEqual(center.cards.map { $0.title }, ["Swift.org", "zsh", "Inbox (3)", "Trip to Lisbon"])
        XCTAssertEqual(center.cards[0].badge, "Now")
        XCTAssertEqual(center.layout.cols, 4)
        r.keys("ArrowRight", "ArrowRight", "Enter")
        XCTAssertNil(r.v.overlay)
        XCTAssertTrue(r.d.current === r.inbox)
        XCTAssertTrue(r.d.prev === r.page)

        // Tab in the control center, and two taps of the summon key, are the same flip.
        r.summon()
        r.keys("Tab")
        XCTAssertTrue(r.d.current === r.page)
        r.v.summon()
        r.sys.advance(150)
        r.v.summon()
        r.sys.advance(500)
        XCTAssertNil(r.v.overlay)
        XCTAssertTrue(r.d.current === r.inbox)

        // Summon, then summon again later, is open and close.
        r.summon()
        XCTAssertEqual(r.v.overlay, .center)
        r.summon()
        XCTAssertNil(r.v.overlay)
        XCTAssertTrue(r.d.current === r.inbox)

        // Down from the cards is the dock, and its keys work from anywhere.
        r.summon()
        r.keys("ArrowDown")
        XCTAssertEqual(r.v.ui.cc.zone, .dock)
        r.keys("ArrowUp")
        XCTAssertEqual(r.v.ui.cc.zone, .cards)
        r.keys("h")
        XCTAssertEqual(r.d.mode, .home)
        XCTAssertNil(r.v.overlay)
    }

    func testManyWindowsMakeRows() {
        let r = Rig()
        for i in 0..<9 { r.sys.open("Note \(i)", app: r.notes) }
        r.enter()
        r.summon()
        let layout = r.v.scene!.center!.layout
        XCTAssertEqual(r.v.scene!.center!.tone, "over", "more windows than the limit in the settings")
        XCTAssertGreaterThan(layout.rows, 1)
        XCTAssertEqual(layout.rows * layout.cols >= 13, true)
        let cols = layout.cols
        r.keys("ArrowDown")
        XCTAssertEqual(r.v.ui.cc.card, cols)
        r.keys("ArrowUp")
        XCTAssertEqual(r.v.ui.cc.card, 0)
    }

    func testSplit() {
        let r = Rig()
        r.enter()
        r.keys("Escape")
        r.summon()
        r.keys("s")
        XCTAssertEqual(r.v.scene?.center?.status, "Choose another window")
        r.keys("ArrowRight", "s")
        XCTAssertTrue(r.d.isSplit)
        XCTAssertTrue(r.d.left === r.page && r.d.right === r.shell)
        XCTAssertEqual(r.d.focus, .right)
        XCTAssertEqual(r.page.rect, Rect(x: 0, y: 0, w: 720, h: 900))
        XCTAssertEqual(r.shell.rect, Rect(x: 720, y: 0, w: 720, h: 900))
        XCTAssertTrue(r.sys.dimmed === r.page, "the pane without the keyboard is dimmed")
        XCTAssertTrue(r.sys.take().contains("front Swift.org > zsh"))

        // A click in the other pane moves the focus there.
        r.focus(r.page)
        XCTAssertEqual(r.d.focus, .left)
        XCTAssertTrue(r.sys.dimmed === r.shell)

        r.summon()
        XCTAssertEqual(r.v.scene?.center?.cards.prefix(2).map { $0.badge }, ["Left", "Right"])
        r.keys("Tab")
        XCTAssertEqual(r.d.focus, .right)

        // A third window goes beside the one that has the keyboard, in place of the other.
        r.summon()
        r.keys("ArrowRight", "ArrowRight", "s")
        XCTAssertTrue(r.d.left === r.inbox && r.d.right === r.shell)
        XCTAssertEqual(r.d.focus, .left)

        // S on a pane makes it the whole screen again.
        r.summon()
        r.keys("s")
        XCTAssertFalse(r.d.isSplit)
        XCTAssertTrue(r.d.current === r.inbox)
        XCTAssertEqual(r.inbox.rect, r.sys.area)
        XCTAssertNil(r.sys.dimmed)
    }

    func testSplitNeedsWindowsThatResize() {
        let r = Rig()
        r.shell.resizable = false
        r.enter()
        r.keys("Escape")
        r.summon()
        r.keys("ArrowRight", "s")
        XCTAssertFalse(r.d.isSplit)
        XCTAssertEqual(r.v.scene?.center?.status, "That window cannot be resized")
        XCTAssertEqual(r.v.scene?.center?.tone, "note")
    }

    func testAWindowThatCannotFillTheScreenSitsInTheMiddle() {
        let r = Rig()
        r.shell.resizable = false
        r.shell.rect = Rect(x: 10, y: 10, w: 640, h: 400)
        r.enter()
        XCTAssertEqual(r.shell.rect, Rect(x: 400, y: 250, w: 640, h: 400))
    }

    func testGroups() {
        let r = Rig()
        r.enter()
        r.keys("Escape")
        r.summon()
        r.keys("ArrowRight", " ", "ArrowRight", " ", "g")
        XCTAssertEqual(r.v.ui.cc.zone, .name)
        XCTAssertEqual(r.v.scene?.field, .name)
        XCTAssertNotNil(r.v.scene?.center?.naming)
        r.type("Errands")
        r.keys("Enter")
        XCTAssertEqual(r.session.state.data.groups.map { $0.name }, ["Errands"])
        XCTAssertTrue(r.shell.minimized && r.inbox.minimized)
        XCTAssertEqual(r.d.windows().map { $0.title }, ["Swift.org", "Trip to Lisbon"])
        XCTAssertEqual(r.v.scene?.center?.status, "2 windows")

        // They are on the home screen's third page, and come back from there.
        r.keys("h", "Tab", "Tab")
        XCTAssertEqual(r.selected, "Errands")
        XCTAssertEqual(r.v.scene?.home?.cards.map { $0.title }, ["zsh", "Inbox (3)"])
        r.keys("x")
        XCTAssertEqual(r.v.scene?.home?.actions.last?.label, "Press X again")
        r.keys("ArrowLeft")
        XCTAssertEqual(r.v.scene?.home?.actions.last?.label, "Forget group")
        r.keys("Enter")
        XCTAssertEqual(r.d.mode, .focus)
        XCTAssertTrue(r.d.current === r.shell)
        XCTAssertFalse(r.shell.minimized || r.inbox.minimized)
        XCTAssertTrue(r.session.state.data.groups.isEmpty)
        XCTAssertEqual(r.d.windows().count, 4)
    }

    func testSaveGroupWithNothingMarkedTakesTheIdleOnes() {
        let r = Rig()
        r.enter()
        r.keys("Escape")
        r.sys.advance(31 * 60000)
        r.focus(r.inbox)
        r.focus(r.page)
        r.summon()
        XCTAssertEqual(r.v.scene?.center?.cards.map { $0.stale }, [false, false, true, true])
        r.keys("g")
        XCTAssertEqual(Set(r.v.ui.cc.marks.map { $0.title }), ["zsh", "Trip to Lisbon"])
        r.keys("Escape")
        XCTAssertEqual(r.v.ui.cc.zone, .cards)
    }

    func testClosing() {
        let r = Rig()
        r.enter()
        r.keys("Escape")
        r.summon()
        r.keys("ArrowRight", "x")
        XCTAssertEqual(r.d.windows().count, 3)
        XCTAssertEqual(r.v.overlay, .center, "closing from the control center stays in it")

        // Closing the window on screen goes to the one before it.
        r.keys("Escape")
        r.focus(r.inbox)
        XCTAssertTrue(r.d.current === r.inbox && r.d.prev === r.page)
        r.sys.remove(r.inbox)
        r.sys.advance(500)
        XCTAssertTrue(r.d.current === r.page)

        // A window that asks about unsaved work is brought forward to ask it.
        r.trip.asksBeforeClosing = true
        r.summon()
        r.keys("ArrowRight", "x")
        XCTAssertNil(r.v.overlay)
        XCTAssertTrue(r.d.current === r.trip)

        // With the last window gone there is only home.
        r.sys.remove(r.trip)
        r.sys.remove(r.page)
        r.sys.advance(500)
        XCTAssertEqual(r.d.mode, .home)
        XCTAssertNil(r.d.left)
        r.summon()
        XCTAssertEqual(r.v.scene?.center?.status, "No windows")
        XCTAssertEqual(r.v.ui.cc.zone, .dock)
    }

    func testFollowingFocus() {
        let r = Rig()
        r.enter()
        r.keys("Escape")
        // Cmd+Tab to something else: the model follows.
        r.focus(r.trip)
        XCTAssertTrue(r.d.current === r.trip && r.d.prev === r.page)
        // A window that opens by itself comes to the front, filled.
        let w = r.sys.open("New message", app: r.mail)
        r.sys.advance(50)
        XCTAssertTrue(r.d.current === w)
        XCTAssertEqual(w.rect, r.sys.area)
        // But not over the home screen.
        r.summon()
        r.keys("h")
        let other = r.sys.open("Another", app: r.mail)
        r.sys.advance(50)
        XCTAssertEqual(r.d.mode, .home)
        XCTAssertFalse(r.d.current === other)
        XCTAssertEqual(r.d.windows().count, 6)
    }

    func testScratchpad() {
        let r = Rig()
        r.enter()
        r.keys("Escape")
        r.summon()
        r.keys("n")
        XCTAssertEqual(r.v.overlay, .scratch)
        XCTAssertEqual(r.v.scene?.field, .scratch)
        XCTAssertEqual(r.v.scene?.scratch?.heading, "Swift.org")
        r.type("Read the concurrency chapter")
        r.keys("Enter")
        XCTAssertNil(r.v.overlay, "a quick jot puts you straight back")
        let thought = r.session.state.data.thoughts[0]
        XCTAssertEqual(thought.text, "Read the concurrency chapter")
        XCTAssertEqual(thought.from?.title, "Swift.org")
        XCTAssertEqual(thought.from?.uri, "https://www.swift.org/", "the page's address is kept with it")

        // The page moves on; the thought goes back to it.
        r.page.name = "Download"
        r.focus(r.inbox)
        r.summon()
        r.keys("n", "Tab")
        XCTAssertEqual(r.v.ui.scratch.zone, .list)
        XCTAssertEqual(r.v.scene?.scratch?.list?.first?.meta.hasPrefix("Safari · Swift.org"), true)
        r.keys("Enter")
        XCTAssertTrue(r.d.current === r.page)
        r.sys.advance(400)
        XCTAssertTrue(r.sys.take().contains("open https://www.swift.org/ in Safari"))

        // With the window closed, the address opens wherever addresses open.
        r.sys.remove(r.page)
        r.sys.advance(500)
        r.summon()
        r.keys("n", "Tab")
        XCTAssertEqual(r.v.scene?.scratch?.list?.first?.meta.contains("closed"), true)
        r.keys("Enter")
        XCTAssertTrue(r.sys.take().contains("open https://www.swift.org/ new window"))

        // Space ticks it off, X deletes it.
        r.sys.advance(600)
        r.summon()
        r.keys("n", "Tab", " ")
        XCTAssertTrue(thought.done)
        XCTAssertTrue(r.d.openThoughts().isEmpty)
        r.keys("x")
        XCTAssertTrue(r.session.state.data.thoughts.isEmpty)
        XCTAssertEqual(r.v.ui.scratch.zone, .input)
    }

    func testScratchpadFromHome() {
        let r = Rig()
        r.enter()
        r.keys("End", "n")
        XCTAssertEqual(r.v.overlay, .scratch)
        XCTAssertEqual(r.v.scene?.scratch?.heading, "Scratchpad")
        r.type("No window for this one")
        r.keys("Enter")
        XCTAssertNil(r.v.overlay)
        XCTAssertEqual(r.d.mode, .home)
        XCTAssertNil(r.session.state.data.thoughts[0].from)
        XCTAssertEqual(r.v.scene?.home?.cards.map { $0.note }, ["No window for this one"])
        r.keys("Enter")
        XCTAssertEqual(r.v.ui.scratch.zone, .list)
        r.keys("Enter")
        XCTAssertEqual(r.v.scene?.scratch?.heading, "No window")
    }

    func testSearch() {
        let r = Rig()
        r.enter()
        r.keys("Escape")
        r.summon()
        r.keys("/")
        XCTAssertEqual(r.v.scene?.field, .search)
        XCTAssertFalse(r.v.key("m"), "letters belong to the field while it has the keyboard")
        r.type("ma")
        var labels = r.v.scene!.center!.results.map { $0.label }
        // Mail's window is found by its app's name too.
        XCTAssertEqual(labels, ["Inbox (3)", "New Mail window", "Maps", "Search the web for “ma”"])
        r.keys("ArrowDown", "ArrowDown", "Enter")
        XCTAssertTrue(r.sys.take().contains("launch com.apple.Maps"))
        r.sys.advance(600)
        XCTAssertEqual(r.d.current?.title, "Maps")

        r.summon()
        r.keys("/")
        r.type("lisbon")
        labels = r.v.scene!.center!.results.map { $0.label }
        XCTAssertEqual(labels.first, "Trip to Lisbon")
        r.keys("Enter")
        XCTAssertTrue(r.d.current === r.trip)

        r.summon()
        r.keys("/")
        r.type("x")
        r.keys("Escape")
        XCTAssertEqual(r.v.ui.cc.zone, .cards)
        XCTAssertEqual(r.v.ui.cc.query, "")
    }

    func testAddressField() {
        let r = Rig()
        r.enter()
        r.keys("Escape")
        r.summon()
        r.keys("l")
        XCTAssertEqual(r.v.scene?.center?.hint, "Address or search")
        r.type("example.com/a b")
        XCTAssertEqual(r.v.scene?.center?.results.map { $0.hint }, ["This window", "New window"])
        r.v.setQuery("example.com")
        XCTAssertEqual(r.v.scene?.center?.results.map { $0.label }, ["Go to example.com", "Go to example.com", "Search the web for “example.com”"])
        XCTAssertEqual(r.v.scene?.center?.results.map { $0.hint }, ["This window", "New window", "This window"])
        r.keys("Enter")
        XCTAssertTrue(r.sys.take().contains("open https://example.com in Safari"))

        // From a window that is not a browser, an address gets a browser window of its own.
        r.focus(r.shell)
        r.summon()
        r.keys("l")
        r.type("swift concurrency")
        XCTAssertEqual(r.v.scene?.center?.results.map { $0.hint }, ["Browser"])
        r.keys("Enter")
        XCTAssertTrue(r.sys.take().contains("open https://duckduckgo.com/?q=swift%20concurrency new window"))
    }

    func testAskingClaude() {
        let r = Rig()
        r.enter()
        r.keys("Escape")
        r.summon()
        r.keys("a")
        XCTAssertEqual(r.v.scene?.center?.hint, "Ask Claude")
        XCTAssertEqual(r.v.scene?.center?.results.map { $0.hint }, ["This screen", "Whole page · selects it"])
        r.type("What is this?")
        r.v.key("Enter")
        XCTAssertEqual(r.v.overlay, .ask)
        XCTAssertEqual(r.v.scene?.ask?.answer, "Reading…")
        r.sys.advance(100)
        XCTAssertEqual(r.v.ui.ask.state, "asking")
        r.sys.advance(1000)
        XCTAssertEqual(r.v.ui.ask.state, "done")
        XCTAssertEqual(r.v.scene?.ask?.answer, "It is a window.")
        let about = r.sys.asked[0]
        XCTAssertEqual(about.question, "What is this?")
        XCTAssertEqual(about.title, "Swift.org")
        XCTAssertEqual(about.uri, "https://www.swift.org/")
        XCTAssertEqual(about.text, "The text of Swift.org.")
        XCTAssertFalse(about.whole)
        XCTAssertNotNil(about.picture)
        r.keys("c")
        XCTAssertEqual(r.sys.clipboard, "It is a window.")
        r.keys("Escape")
        XCTAssertNil(r.v.overlay)

        // The whole page: the layer steps aside while the page is selected.
        r.summon()
        r.keys("a", "ArrowDown")
        r.v.key("Enter")
        r.sys.advance(100)
        XCTAssertNil(r.v.overlay)
        XCTAssertTrue(r.sys.take().contains("select all Swift.org"))
        r.sys.advance(2000)
        XCTAssertEqual(r.v.overlay, .ask)
        XCTAssertEqual(r.sys.asked[1].question, "Summarize this.")
        XCTAssertEqual(r.sys.asked[1].text, "Everything on Swift.org.")
        XCTAssertTrue(r.sys.asked[1].whole)

        // Not logged in.
        r.keys("Escape")
        r.sys.answerProblem = "login"
        r.summon()
        r.keys("a", "Enter")
        r.sys.advance(2000)
        XCTAssertEqual(r.v.scene?.ask?.note, true)
        XCTAssertEqual(r.v.scene?.ask?.answer.hasPrefix("Not logged in"), true)
    }

    func testAppsKeptInFullScreen() {
        let r = Rig()
        r.session.settings.values.fullscreenApps = "Google Chrome, Chromium"
        let tabs = r.sys.open("Docs - Google Chrome", app: r.chrome)
        r.enter()
        XCTAssertFalse(tabs.fullscreen, "not until it is in front")
        r.keys("Escape")
        r.sys.advance(300)
        XCTAssertTrue(tabs.fullscreen)
        XCTAssertEqual(r.d.ownFullscreen().map { $0.title }, ["Docs - Google Chrome"])

        // T brings its toolbar back, and puts it away again.
        r.summon()
        XCTAssertTrue(r.v.scene!.center!.legend.contains { $0.text == "Show toolbar" })
        r.keys("t")
        r.sys.advance(300)
        XCTAssertFalse(tabs.fullscreen)
        XCTAssertTrue(r.d.barsShown(tabs))
        XCTAssertEqual(tabs.rect, r.sys.area)
        r.summon()
        XCTAssertTrue(r.v.scene!.center!.legend.contains { $0.text == "Hide toolbar" })
        r.keys("t")
        r.sys.advance(300)
        XCTAssertTrue(tabs.fullscreen)

        // Half a split cannot be full screen; it goes back when the split ends.
        r.summon()
        r.keys("ArrowRight", "s")
        r.sys.advance(300)
        XCTAssertTrue(r.d.isSplit)
        XCTAssertFalse(tabs.fullscreen)
        XCTAssertEqual(tabs.rect.w, 720)
        r.summon()
        r.keys("ArrowRight", "s")
        r.sys.advance(300)
        XCTAssertFalse(r.d.isSplit)
        XCTAssertTrue(r.d.current === tabs)
        XCTAssertTrue(tabs.fullscreen)

        // Leaving full screen by hand is taken as wanting the toolbar.
        tabs.fullscreen = false
        r.d.fullscreenChanged(tabs)
        r.sys.advance(300)
        XCTAssertTrue(r.d.barsShown(tabs))
        XCTAssertFalse(tabs.fullscreen)

        // Leaving the desktop takes it out of full screen again.
        r.summon()
        r.keys("t")
        r.sys.advance(300)
        XCTAssertTrue(tabs.fullscreen)
        r.session.exit()
        r.sys.advance(300)
        XCTAssertFalse(tabs.fullscreen)
        XCTAssertTrue(r.session.state.data.fullscreened.isEmpty)
    }

    func testExitTakesTwoPresses() {
        let r = Rig()
        r.enter()
        r.summon()
        r.keys("q")
        XCTAssertTrue(r.d.active)
        XCTAssertEqual(r.v.scene?.center?.dock.last?.label, "Press Q again")
        r.keys("ArrowLeft")
        XCTAssertEqual(r.v.scene?.center?.dock.last?.label, "Exit")
        r.keys("q", "q")
        XCTAssertFalse(r.d.active)
    }

    func testDockKeys() {
        let r = Rig()
        r.enter()
        r.keys("Escape")
        r.summon()
        XCTAssertFalse(r.v.scene!.center!.dock.contains { $0.id == "notices" }, "no bell without a Focus to turn on")
        r.keys("p")
        XCTAssertTrue(r.sys.take().contains("play/pause"))
        r.keys("o")
        XCTAssertTrue(r.sys.take().contains("power"))
        XCTAssertNil(r.v.overlay)
    }

    func testHoldingNotifications() {
        let r = Rig()
        r.sys.canHold = true
        r.session.settings.values.focusOnShortcut = "Hold on"
        r.enter()
        XCTAssertTrue(r.sys.holding)
        r.summon()
        XCTAssertEqual(r.v.scene!.center!.dock.first { $0.id == "notices" }?.label, "Held")
        r.keys("b")
        XCTAssertFalse(r.sys.holding)
        XCTAssertEqual(r.v.scene?.center?.status, "Notifications are on")
        r.keys("b")
        r.session.exit()
        XCTAssertFalse(r.sys.holding)
    }

    func testStateSurvivesARestart() throws {
        let dir = NSTemporaryDirectory() + "kd-test-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/state.json"
        let first = Rig(statePath: path)
        first.enter()
        first.keys("End", "n")
        first.type("Remember this")
        first.keys("Enter")
        first.session.desktop.exit(keepFlag: true)
        XCTAssertEqual(first.sys.chrome, Chrome(dock: false, menuBar: false), "given back even though it is to come back on")

        // The same login session: it was on, so it comes back on.
        let second = Rig(statePath: path)
        XCTAssertTrue(second.session.state.data.active)
        XCTAssertEqual(second.session.state.data.thoughts.map { $0.text }, ["Remember this"])
        second.session.resume()
        second.sys.advance(700)
        XCTAssertTrue(second.d.active)
        second.session.exit()

        let third = Rig(statePath: path)
        XCTAssertFalse(third.session.state.data.active)
        third.session.resume()
        third.sys.advance(700)
        XCTAssertFalse(third.d.active)
    }

    func testARunThatEndedBadlyGivesTheDockBack() throws {
        let dir = NSTemporaryDirectory() + "ws-test-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = dir + "/state.json"

        // On, with the Dock and the menu bar put away, and then it falls over: nothing
        // is given back, and the record says it was on.
        func crashed() {
            let run = Rig(statePath: path)
            run.sys.canHold = true
            run.session.settings.values.focusOnShortcut = "Hold on"
            run.session.settings.values.focusOffShortcut = "Hold off"
            run.enter()
            XCTAssertEqual(run.sys.chrome, Chrome(dock: true, menuBar: true))
            run.session.state.flush()
        }

        // Started again with start-on-login off: it stays off, and gives them back.
        crashed()
        let off = Rig(statePath: path)
        off.sys.chrome = Chrome(dock: true, menuBar: true)
        off.session.settings.values.startOnLogin = false
        off.session.settings.values.focusOffShortcut = "Hold off"
        off.sys.canHold = true
        off.session.resume()
        off.sys.advance(700)
        XCTAssertFalse(off.d.active)
        XCTAssertEqual(off.sys.chrome, Chrome(dock: false, menuBar: false))
        XCTAssertNil(off.session.state.data.chrome)
        XCTAssertFalse(off.session.state.data.held)

        // Started again without Accessibility: it cannot go back in, so the same.
        crashed()
        let locked = Rig(statePath: path)
        locked.sys.chrome = Chrome(dock: true, menuBar: true)
        locked.sys.trouble = "Accessibility"
        locked.session.resume()
        locked.sys.advance(700)
        XCTAssertFalse(locked.d.active)
        XCTAssertEqual(locked.sys.chrome, Chrome(dock: false, menuBar: false))

        // Started again normally: back in, and leaving gives back how they were before
        // the run that fell over, not how that run left them.
        crashed()
        let again = Rig(statePath: path)
        again.sys.chrome = Chrome(dock: true, menuBar: true)
        again.session.resume()
        again.sys.advance(700)
        XCTAssertTrue(again.d.active)
        again.session.exit()
        XCTAssertEqual(again.sys.chrome, Chrome(dock: false, menuBar: false))
    }

    func testLeavingWithoutAccessibilityKeepsTheWindowsRecord() {
        let r = Rig()
        r.enter()
        XCTAssertFalse(r.session.state.data.restore.isEmpty)
        r.sys.trouble = "Accessibility"
        r.session.exit()
        XCTAssertFalse(r.session.state.data.restore.isEmpty, "nothing could be put back, so the record stays")
        r.sys.trouble = nil
        r.enter()
        r.session.exit()
        XCTAssertTrue(r.session.state.data.restore.isEmpty)
    }

    func testSettingsFile() throws {
        let dir = NSTemporaryDirectory() + "kd-test-\(UUID().uuidString)"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let path = dir + "/settings.json"
        try #"{"grid-columns": 6, "home-apps": "com.apple.Notes", "summon-key": "right-option"}"#.write(toFile: path, atomically: true, encoding: .utf8)
        let r = Rig(settingsPath: path)
        r.enter()
        XCTAssertEqual(r.home["columns"] as? Int, 6)
        XCTAssertEqual(r.d.favorites().map { $0.app.name }, ["Notes"])
        XCTAssertTrue(r.v.scene!.home!.legend.contains { $0.keys == ["⌥"] })
        r.keys("-")
        let saved = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as! [String: Any]
        XCTAssertEqual(saved["grid-columns"] as? Int, 7)
        XCTAssertEqual(saved["summon-key"] as? String, "right-option")
    }

    func testDefaults() {
        let r = Rig()
        r.enter()
        XCTAssertEqual(r.session.settings.values.summonKey, "option")
        XCTAssertTrue(r.v.scene!.home!.legend.contains { $0.keys == ["⌥"] && $0.text == "Control center" })
        XCTAssertEqual(r.v.scene?.pace, 0.5, "animations take half as long as they were drawn to")
        r.session.settings.update { $0.animationTime = 0 }
        r.sys.advance(50)
        XCTAssertEqual(r.v.scene?.pace, 0)
        XCTAssertEqual(Settings(json: ["animation-time": 9]).animationTime, 3)
        XCTAssertEqual(Settings(json: ["animation-time": 0.25]).json["animation-time"] as? Double, 0.25)
        XCTAssertEqual(Settings(json: ["summon-key": "cmd"]).summonKey, "cmd")
    }

    func testWords() {
        XCTAssertEqual(ago(0, 60_000), "just now")
        XCTAssertEqual(ago(0, 5 * 60_000), "5 min ago")
        XCTAssertEqual(ago(0, 3 * 3_600_000), "3 h ago")
        XCTAssertEqual(ago(0, 49 * 3_600_000), "2 d ago")
        XCTAssertEqual(plural(1, "window"), "1 window")
        XCTAssertEqual(plural(3, "window"), "3 windows")
        XCTAssertTrue(samePage("Inbox (3) - Google Chrome", "Inbox (12)"))
        XCTAssertFalse(samePage("Inbox", "Sent"))
        XCTAssertEqual(pageTitle("Docs — Mozilla Firefox"), "Docs")
        let red = hslRGB(0, 100, 50)
        XCTAssertEqual([red.r, red.g, red.b], [1, 0, 0])
        XCTAssertEqual(hashHue("com.apple.Safari"), hashHue("com.apple.Safari"))
        XCTAssertTrue((0..<360).contains(hashHue("anything")))
    }

    func testMetrics() {
        let m = Metrics(width: 1440, height: 900)
        XCTAssertEqual(m.em, 15.3, accuracy: 0.001)
        let g = m.grid(columns: 8)
        XCTAssertEqual(g.cols, 8)
        XCTAssertGreaterThanOrEqual(g.rows, 3)
        XCTAssertLessThanOrEqual(Double(g.cols) * g.cell, m.gridW)
        let layout = CardLayout(m, count: 13, selected: 12, top: 100, bottom: 700, wasFirst: 0)
        XCTAssertEqual(layout.rows, 3)
        XCTAssertEqual(layout.cols, 5)
        XCTAssertGreaterThanOrEqual(layout.origin(0).x, m.padX)
        // A screen as small as they come still has an em to work in.
        XCTAssertEqual(Metrics(width: 640, height: 400).em, 9)
    }
}
