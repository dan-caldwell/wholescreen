import Foundation

// Everything Wholescreen shows: the home screen, the control center, the
// scratchpad and Claude's answers, as layers over the windows, and the keys that drive
// them.
//
// While any layer is up, all the keys come here. While none is, this is idle and the
// application in front has the whole keyboard except the summon key.
//
// Nothing here draws. `sync` works out a Scene and hands it to whoever does.

// Two taps of the summon key closer together than this are a flip.
private let doubleTapMs = 400.0
private let scratchHue = 46
private let groupHue = 196
private let thoughtRows = 7

private struct DockEntry {
    let id: String
    let key: String
    let icon: String
    let label: String
}

private let dockEntries = [
    DockEntry(id: "home", key: "h", icon: "house.fill", label: "Home"),
    DockEntry(id: "search", key: "/", icon: "magnifyingglass", label: "Search"),
    DockEntry(id: "address", key: "l", icon: "globe", label: "Address"),
    DockEntry(id: "ask", key: "a", icon: "questionmark.bubble.fill", label: "Ask"),
    DockEntry(id: "scratch", key: "n", icon: "square.and.pencil", label: "Scratchpad"),
    DockEntry(id: "group", key: "g", icon: "folder.fill", label: "Save group"),
    DockEntry(id: "notices", key: "b", icon: "bell.fill", label: "Notifications"),
    DockEntry(id: "music", key: "p", icon: "playpause.fill", label: "Play / pause"),
    DockEntry(id: "power", key: "o", icon: "power", label: "Power"),
    DockEntry(id: "exit", key: "q", icon: "rectangle.portrait.and.arrow.right", label: "Exit"),
]

/// Something on a layer that was clicked.
public enum Click {
    case tab(String)
    case tile(String)
    case homeCard(String)
    case action(String)
    case centerCard(String)
    case dock(String)
    case result(Int)
    case thought(String)
    /// The scrim behind a layer: back to what you were doing.
    case scrim
}

public final class Controller {
    public enum Overlay: String {
        case center, scratch, ask
    }

    /// The home screen's pages.
    public enum Tab: String, CaseIterable {
        case apps, all, groups

        var title: String {
            switch self {
            case .apps: return "Favorites"
            case .all: return "All apps"
            case .groups: return "Groups"
            }
        }
    }

    public enum HomeRow: String {
        case tiles, cards
    }

    public enum Zone: String {
        case cards, dock, search, name
    }

    public enum ScratchZone: String {
        case input, list
    }

    struct Move {
        let key: String
        let from: Int
        let was: [String]
    }

    public struct HomeUI {
        public var tab: Tab = .apps
        /// The selected tile of each page.
        public var at: [Tab: Int] = [.apps: 0, .all: 0, .groups: 0]
        public var row: HomeRow = .tiles
        public var card = 0
        var confirm: String?
        var note = ""
        /// Set while a favorite is being carried to another place.
        var move: Move?
    }

    public struct CenterUI {
        public var zone: Zone = .cards
        public var card = 0
        public var dock = 0
        public var marks: [Win] = []
        public var query = ""
        public var result = 0
        public var name = ""
        var note = ""
        var confirmExit = false
        /// Makes the search an address field: only addresses and web searches.
        public var web = false
        /// Makes it a question for Claude.
        public var ask = false
    }

    public struct ScratchUI {
        public var zone: ScratchZone = .input
        public var list = false
        public var idx = 0
        var note = ""
        var from: Source?
        public var text = ""
    }

    /// A question put to Claude and what has come back: `state` is "reading" (the
    /// window), "asking", "done", or what went wrong.
    public final class AskUI {
        public var question = ""
        public var answer = ""
        public var state = "done"
    }

    public struct UI {
        public var home = HomeUI()
        public var cc = CenterUI()
        public var scratch = ScratchUI()
        public var ask = AskUI()
    }

    private struct TileModel {
        let kind: TileItem.Kind
        let key: String
        let name: String
        let count: Int
        var favorite = false
        var app: AppInfo?
        var group: Group?
    }

    private struct CardModel {
        enum Kind {
            case win, thought, saved
        }

        let kind: Kind
        var w: Win?
        var t: Thought?
        var group: Group?
    }

    private struct HomeModel {
        let tiles: [TileModel]
        let index: Int
        let tile: TileModel?
        let cards: [CardModel]
    }

    private struct Found {
        enum Kind {
            case ask(String, Bool)
            case win(Win)
            case group(Group)
            case app(AppInfo)
            case uri(String, Bool)
            case web(String, Bool)
        }

        let kind: Kind
        let glyph: Glyph
        let label: String
        let hint: String
    }

    unowned let session: Session
    unowned let d: Desktop
    private var system: System { session.system }

    public var overlay: Overlay?
    public internal(set) var ui = UI()
    /// The size of the screen the layers are on, in points.
    public var screen: (width: Double, height: Double) = (1440, 900)
    public private(set) var metrics: Metrics?
    public private(set) var grid = Metrics(width: 1440, height: 900).grid(columns: 8)
    public private(set) var scene: Scene?
    /// Called with what to show every time it may have changed.
    public var onScene: ((Scene) -> Void)?
    public var onAskScroll: ((AskScroll) -> Void)?

    private var lastSummon = 0.0
    private var syncQueued = false
    private var ccCols = 1
    private var ccRows = 0
    private var ccRow = 0
    private var gridRow: [Tab: Int] = [.apps: 0, .all: 0, .groups: 0]
    private var askStop: (() -> Void)?
    private var clockTimer: Cancel?

    private let timeFormat: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()
    private let dateFormat: DateFormatter = {
        let f = DateFormatter()
        f.setLocalizedDateFormatFromTemplate("EEEEMMMMd")
        return f
    }()
    private let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "EEEE"
        return f
    }()

    init(_ session: Session, _ desktop: Desktop) {
        self.session = session
        d = desktop
    }

    // ----- construction -----

    func build() {
        let m = Metrics(width: screen.width, height: screen.height)
        metrics = m
        grid = m.grid(columns: session.gridColumnCount())
        tick()
    }

    // The clocks, and "5 min ago", move on while a layer is up.
    private func tick() {
        clockTimer?.cancel()
        clockTimer = system.later(20000) { [weak self] in
            guard let self, self.metrics != nil else { return }
            if self.showing { self.queueSync() }
            self.tick()
        }
    }

    func destroy() {
        clockTimer?.cancel()
        clockTimer = nil
        stopAsk()
        overlay = nil
        ui = UI()
        gridRow = [.apps: 0, .all: 0, .groups: 0]
        ccRow = 0
        if let m = metrics {
            let empty = Scene(metrics: m)
            scene = empty
            onScene?(empty)
        }
        metrics = nil
    }

    /// The screen changed size: start again at the new proportions.
    func rebuild() {
        guard metrics != nil else { return }
        clockTimer?.cancel()
        build()
    }

    /// The number of tiles in a row changed: every tile is a different size now.
    func regrid() {
        guard let m = metrics else { return }
        grid = m.grid(columns: session.gridColumnCount())
        queueSync()
    }

    // ----- small helpers -----

    private func clock(_ ms: Double? = nil) -> String {
        timeFormat.string(from: Date(timeIntervalSince1970: (ms ?? system.now()) / 1000))
    }

    /// What the summon key is called on the keys along the bottom.
    private var summonLabel: String? {
        let key = session.settings.values.summonKey.lowercased()
        if key.contains("cmd") || key.contains("command") { return "⌘" }
        if key.contains("opt") || key.contains("alt") { return "⌥" }
        if key.contains("control") || key.contains("ctrl") { return "⌃" }
        if key.contains("fn") || key.contains("globe") { return "fn" }
        return nil
    }

    private func dock() -> [DockEntry] {
        // Without a Focus to turn on and off there is nothing for the bell to do.
        let holds = !session.settings.values.focusOnShortcut.trimmingCharacters(in: .whitespaces).isEmpty
        return dockEntries.filter { $0.id != "notices" || holds }
    }

    private func tileHue(_ tile: TileModel) -> Int {
        switch tile.kind {
        case .app: return d.hue(tile.app!)
        case .scratch: return scratchHue
        case .group: return (groupHue + (Int(tile.group!.id.dropFirst()) ?? 0) * 47) % 360
        }
    }

    private func tileGlyph(_ tile: TileModel) -> Glyph {
        switch tile.kind {
        case .app: return .app(tile.app!)
        case .scratch: return .symbol("square.and.pencil")
        case .group: return .symbol("folder.fill")
        }
    }

    // ----- what each layer shows -----

    /// What the selected page holds.
    private func homeModel() -> HomeModel {
        let h = ui.home
        var tiles: [TileModel]
        var byApp: [String: [Win]] = [:]
        if h.tab == .groups {
            tiles = session.state.data.groups.map { TileModel(kind: .group, key: "g:\($0.id)", name: $0.name, count: $0.windows.count, group: $0) }
        } else {
            byApp = d.windowsByApp()
            if h.tab == .all {
                let favorites = Set(d.favorites().map { $0.app.id })
                tiles = d.allApps().map {
                    TileModel(kind: .app, key: "all:\($0.id)", name: $0.name, count: byApp[$0.id]?.count ?? 0, favorite: favorites.contains($0.id), app: $0)
                }
            } else {
                tiles = d.homeApps().map {
                    TileModel(kind: .app, key: "apps:\($0.app.id)", name: $0.app.name, count: byApp[$0.app.id]?.count ?? 0, favorite: $0.favorite, app: $0.app)
                }
                tiles.append(TileModel(kind: .scratch, key: "scratch", name: "Scratchpad", count: d.openThoughts().count))
            }
        }
        let index = clampIndex(h.at[h.tab] ?? 0, tiles.count)
        let tile = tiles.indices.contains(index) ? tiles[index] : nil
        var cards: [CardModel] = []
        if let tile {
            switch tile.kind {
            case .app: cards = (byApp[tile.app!.id] ?? []).map { CardModel(kind: .win, w: $0) }
            case .scratch: cards = d.openThoughts().prefix(8).map { CardModel(kind: .thought, t: $0) }
            case .group: cards = d.groupWindows(tile.group!).map { CardModel(kind: .saved, w: $0, group: tile.group) }
            }
        }
        return HomeModel(tiles: tiles, index: index, tile: tile, cards: cards)
    }

    /// For `wholescreen status` and the tests.
    public func homeStatus() -> [String: Any] {
        let h = ui.home
        let model = homeModel()
        return [
            "tab": h.tab.rawValue,
            "index": model.index,
            "selected": model.tile?.name ?? NSNull(),
            "id": model.tile?.app?.id ?? NSNull(),
            "favorite": model.tile?.favorite ?? false,
            "tiles": model.tiles.count,
            "row": h.row.rawValue,
            "moving": h.move != nil,
            "columns": grid.cols,
            "rows": grid.rows,
            "favorites": d.favorites().map { $0.app.id },
        ]
    }

    private func clampUI() -> HomeModel {
        let model = homeModel()
        ui.home.at[ui.home.tab] = model.index
        if model.cards.isEmpty { ui.home.row = .tiles }
        ui.home.card = clampIndex(ui.home.card, model.cards.count)
        // The favorite being moved was taken off the list from somewhere else.
        if let move = ui.home.move, model.tile?.key != move.key { ui.home.move = nil }

        let wins = d.windows()
        ui.cc.card = clampIndex(ui.cc.card, wins.count)
        ui.cc.dock = clampIndex(ui.cc.dock, dock().count)
        ui.cc.result = clampIndex(ui.cc.result, searchResults(ui.cc.query).count)
        ui.cc.marks = ui.cc.marks.filter { wins.contains($0) }
        if ui.cc.zone == .name && ui.cc.marks.isEmpty { ui.cc.zone = .cards }
        if ui.cc.zone == .cards && wins.isEmpty { ui.cc.zone = .dock }

        let thoughts = session.state.data.thoughts.count
        ui.scratch.idx = clampIndex(ui.scratch.idx, thoughts)
        if ui.scratch.zone == .list && thoughts == 0 { ui.scratch.zone = .input }
        return model
    }

    private struct Hero {
        var title: String
        var status = ""
        var actions: [ActionItem] = []
        var extras: [ActionItem] = []
    }

    private func action(_ key: String, _ label: String, _ id: String, _ main: Bool = false) -> ActionItem {
        ActionItem(key: key, label: label, id: id, main: main)
    }

    /// What the right-hand side says about the selected tile.
    private func homeHero(_ tile: TileModel?) -> Hero {
        let h = ui.home
        let now = system.now()
        guard let tile else { return Hero(title: "No groups") }
        if h.move != nil {
            return Hero(title: tile.name, actions: [action("↵", "Leave it here", "drop", true), action("Esc", "Put it back", "undo")])
        }
        switch tile.kind {
        case .app:
            let app = tile.app!
            let wins = d.windowsOf(app.id)
            let installed = app.path != nil
            var extras = installed ? [action("F", tile.favorite ? "Remove from favorites" : "Add to favorites", "favorite")] : []
            if tile.favorite && h.tab == .apps { extras.append(action("M", "Move", "move")) }
            guard let first = wins.first else {
                return Hero(title: tile.name, status: h.note, actions: [action("↵", "Open", "open", true)], extras: extras)
            }
            var actions = [action("↵", d.visible.contains(first) ? "Resume" : "Open", "open", true)]
            if installed { actions.append(action("N", "New window", "new")) }
            return Hero(title: tile.name, status: h.note.isEmpty ? "\(plural(wins.count, "window")) · \(ago(d.used(first), now))" : h.note,
                        actions: actions, extras: extras)
        case .scratch:
            let n = d.openThoughts().count
            return Hero(title: "Scratchpad", status: h.note.isEmpty ? (n > 0 ? plural(n, "thought") : "") : h.note,
                        actions: [action("↵", "Review", "open", true), action("N", "Jot a thought", "new")])
        case .group:
            let g = tile.group!
            let saved = Date(timeIntervalSince1970: g.at / 1000)
            return Hero(title: g.name, status: "\(plural(g.windows.count, "window")) · \(dayFormat.string(from: saved)) \(clock(g.at))",
                        actions: [action("↵", "Restore all", "open", true), action("X", h.confirm == g.id ? "Press X again" : "Forget group", "delete")])
        }
    }

    private func winCard(_ w: Win, sub: String, on: Bool, muted: Bool = false, marked: Bool = false, stale: Bool = false, badge: String = "") -> CardItem {
        CardItem(id: "w:\(w.id)", win: w.id, app: w.app, note: nil, title: d.title(w), sub: sub, on: on, muted: muted, marked: marked, stale: stale, badge: badge)
    }

    private func syncHome(_ model: HomeModel, _ m: Metrics) -> HomeScene {
        let h = ui.home, g = grid
        let now = system.now()
        let hero = homeHero(model.tile)
        let groups = session.state.data.groups.count
        let tabs = Tab.allCases.map { TabItem(id: $0.rawValue, name: $0.title, count: $0 == .groups ? groups : 0, on: $0 == h.tab) }

        // The rows on screen, and one more above and below for a slide to bring in.
        let total = Int((Double(model.tiles.count) / Double(g.cols)).rounded(.up))
        let row = model.index / g.cols
        var first = gridRow[h.tab] ?? 0
        if row < first { first = row }
        if row >= first + g.rows { first = row - g.rows + 1 }
        first = max(0, min(first, total - g.rows))
        gridRow[h.tab] = first
        var shown: [TileItem] = []
        let from = max(0, (first - 1) * g.cols), to = min(model.tiles.count, (first + g.rows + 1) * g.cols)
        if from < to {
            for i in from..<to {
                let t = model.tiles[i]
                let on = i == model.index
                shown.append(TileItem(id: t.key, kind: t.kind, name: t.name, glyph: tileGlyph(t), index: i, on: on, muted: h.row == .cards,
                                      moving: on && h.move != nil, hue: tileHue(t), star: h.tab == .all && t.favorite, dot: t.count > 0))
            }
        }

        let tile = model.tile
        let label = tile == nil || model.cards.isEmpty ? "" : tile!.kind == .app ? "Open windows" : tile!.kind == .scratch ? "Waiting" : "In this group"
        let cards = model.cards.enumerated().map { i, card -> CardItem in
            let on = h.row == .cards && i == h.card
            if card.kind == .thought, let t = card.t {
                return CardItem(id: "t:\(t.id)", win: nil, app: nil, note: t.text, title: t.from?.title ?? "No window", sub: ago(t.at, now),
                                on: on, muted: false, marked: false, stale: false, badge: "")
            }
            let w = card.w!
            return winCard(w, sub: card.kind == .saved ? w.app.name : "\(w.app.name) · \(ago(d.used(w), now))", on: on)
        }

        var keys: [LegendItem]
        if h.move != nil {
            keys = [LegendItem("← ↑ ↓ →", "Move"), LegendItem("↵", "Leave it here"), LegendItem("Esc", "Put it back")]
        } else if h.row == .cards {
            keys = [LegendItem("← →", "Choose"), LegendItem("↵", tile?.kind == .group ? "Restore this one" : "Open"), LegendItem("↑", "Back up")]
            if let summonLabel { keys.append(LegendItem(summonLabel, "Control center")) }
        } else {
            let all = Tab.allCases
            let next = all[(all.firstIndex(of: h.tab)! + 1) % all.count].title
            keys = [LegendItem("← ↑ ↓ →", "Choose")]
            if !cards.isEmpty { keys.append(LegendItem("W", label)) }
            keys += [LegendItem("Tab", next), LegendItem("− +", "Tile size"), LegendItem("/", "Search"), LegendItem("L", "Address")]
            if let summonLabel { keys.append(LegendItem(summonLabel, "Control center")) }
        }
        if d.left != nil && h.move == nil { keys.append(LegendItem("Esc", "Back to your window")) }

        return HomeScene(tabs: tabs, clock: clock(), grid: g, tiles: shown, firstRow: first, totalRows: total,
                         title: hero.title, status: hero.status, actions: hero.actions, extras: hero.extras,
                         shelfLabel: label.uppercased(), cards: cards, legend: keys,
                         hue: tile.map(tileHue) ?? groupHue, glyph: tile.map(tileGlyph), glyphKey: tile?.key ?? "")
    }

    private func syncCenter(_ m: Metrics) -> CenterScene {
        let c = ui.cc
        let now = system.now()
        let list = d.mru()
        let split = d.isSplit
        let cur = d.current
        let n = list.count

        // The count, in the warning colour once it is over the limit in the settings; or
        // why the last key could not do what it was for.
        let status = c.note.isEmpty ? (n > 0 ? plural(n, "window") : "No windows") : c.note
        let tone = !c.note.isEmpty ? "note" : n > session.settings.values.softLimit ? "over" : ""
        var date = dateFormat.string(from: Date(timeIntervalSince1970: now / 1000))
        let battery = system.battery()
        if !battery.isEmpty { date += "  ·  \(battery)" }

        let cards = list.enumerated().map { i, w -> CardItem in
            let app = w.app.name
            let badge = split ? (w === d.left ? "Left" : w === d.right ? "Right" : "") : (w === cur && d.mode == .focus ? "Now" : "")
            return winCard(w, sub: w === cur ? app : "\(app) · \(ago(d.used(w), now))", on: i == c.card, muted: c.zone != .cards,
                           marked: c.marks.contains(w), stale: d.isIdle(w, now), badge: badge)
        }

        let searching = c.zone == .search
        let found = searching ? searchResults(c.query) : []
        let results = found.enumerated().map { i, r in ResultItem(id: i, glyph: r.glyph, label: r.label, hint: r.hint, on: i == c.result) }

        let entries = dock()
        let items = entries.enumerated().map { i, item -> DockItem in
            var label = item.label, badge = 0
            if item.id == "scratch" { badge = d.openThoughts().count }
            else if item.id == "notices" { label = d.holdingNotifications ? "Held" : "Notifications" }
            else if item.id == "exit" && c.confirmExit { label = "Press Q again" }
            return DockItem(id: item.id, hotkey: item.key.uppercased(), icon: item.id == "notices" && d.holdingNotifications ? "bell.slash.fill" : item.icon,
                            label: label, badge: badge, on: c.zone == .dock && i == c.dock)
        }

        var keys: [LegendItem]
        switch c.zone {
        case .search:
            keys = [LegendItem("↑ ↓", "Choose"), LegendItem("↵", "Go"), LegendItem("Esc", "Back")]
        case .name:
            keys = [LegendItem("↵", "Put them away"), LegendItem("Esc", "Cancel")]
        case .dock:
            keys = [LegendItem("← →", "Choose"), LegendItem("↵", "Select")]
            if n > 0 { keys.append(LegendItem("↑", "Windows")) }
            keys.append(LegendItem("Esc", "Back"))
        case .cards:
            let sel = list.indices.contains(c.card) ? list[c.card] : nil
            let pane = sel != nil && split && (sel === d.left || sel === d.right)
            keys = [LegendItem("← ↑ ↓ →", "Choose"), LegendItem("↵", "Go"), LegendItem("S", pane ? "Full screen" : "Split")]
            // Only for an app that is kept in full screen (Chrome): its tabs, toolbar
            // and menu.
            if let sel, d.wantsOwnFullscreen(sel) { keys.append(LegendItem("T", d.barsShown(sel) ? "Hide toolbar" : "Show toolbar")) }
            keys += [LegendItem("Space", "Mark"), LegendItem("G", c.marks.isEmpty ? "Save group" : "Put \(c.marks.count) away as a group"),
                     LegendItem("X", "Close"), LegendItem("Tab", split ? "Other pane" : "Previous window"), LegendItem("Esc", "Back")]
        }

        // What is left between the status line and the dock is the cards'. While a
        // group is being named its field is under the status line, and they stay clear
        // of that too.
        let top = m.headH + (0.4 * m.em).rounded() + (c.zone == .name ? m.nameRowH + (0.6 * m.em).rounded() : 0)
        let bottom = (m.H - m.dockH - m.legendH - 1.5 * m.em).rounded()
        let layout = CardLayout(m, count: cards.count, selected: c.card, top: top, bottom: bottom, wasFirst: ccRow)
        ccRow = layout.first
        ccCols = layout.cols
        ccRows = layout.fit

        return CenterScene(status: status, tone: tone, time: clock(), date: date, showCards: c.zone != .search, cards: cards, layout: layout,
                           searching: searching, hint: c.ask ? "Ask Claude" : c.web ? "Address or search" : "Search", query: c.query, results: results,
                           naming: c.zone == .name ? c.name : nil, dock: items, legend: keys)
    }

    /// For `wholescreen status` and the tests.
    public func centerStatus() -> [String: Any] {
        ["card": ui.cc.card, "columns": ccCols, "rows": ccRows, "dock": ui.cc.dock, "marks": ui.cc.marks.count,
         "query": ui.cc.query, "results": searchResults(ui.cc.query).map { $0.label }, "result": ui.cc.result, "note": ui.cc.note]
    }

    private func syncScratch() -> ScratchScene {
        let sc = ui.scratch
        let now = system.now()
        let list = d.thoughtsSorted()
        let waiting = d.openThoughts().count

        var rows: [ThoughtItem]?
        if sc.list {
            // A window of rows around the selection stands in for scrolling.
            let start = max(0, min(sc.idx - thoughtRows / 2, list.count - thoughtRows))
            rows = list.dropFirst(start).prefix(thoughtRows).enumerated().map { i, t in
                let title = t.from?.title ?? ""
                let place: String
                switch d.thoughtSource(t) {
                case .none: place = "No window"
                case .open: place = t.from!.app == title ? title : "\(t.from!.app) · \(title)"
                case let .group(group, _): place = "\(title) · in “\(group.name)”"
                case .gone: place = "\(title) · closed"
                }
                return ThoughtItem(id: "t:\(t.id)", text: t.text, meta: "\(place) · \(ago(t.at, now))", on: sc.zone == .list && start + i == sc.idx, done: t.done)
            }
        }

        var keys: [LegendItem]
        if sc.zone == .list {
            let picked = list.indices.contains(sc.idx) ? list[sc.idx] : nil
            var page = false
            if let picked, picked.from?.uri != nil, case .gone = d.thoughtSource(picked) { page = true }
            keys = [LegendItem("↑ ↓", "Choose"), LegendItem("↵", page ? "Open its page" : "Go to its window"), LegendItem("Space", "Done"),
                    LegendItem("/", "Look it up"), LegendItem("X", "Delete"), LegendItem("Esc", "Back")]
        } else if sc.list {
            keys = [LegendItem("↵", "Save"), LegendItem("Tab", "Thoughts"), LegendItem("Esc", "Back")]
        } else {
            keys = [LegendItem("↵", "Save and go back"), LegendItem("⇧ ↵", "New line"),
                    LegendItem("Tab", waiting > 0 ? "Review \(waiting) waiting" : "Review"), LegendItem("Esc", "Cancel")]
        }
        let heading = !sc.note.isEmpty ? sc.note : sc.from?.title ?? "Scratchpad"
        return ScratchScene(heading: heading, headingIsWindow: sc.note.isEmpty && sc.from != nil, text: sc.text, typing: sc.zone == .input, list: rows, legend: keys)
    }

    // ----- showing -----

    /// Whether any of the layers is on screen.
    public var showing: Bool { scene?.wanted ?? false }

    public func queueSync() {
        if syncQueued || metrics == nil { return }
        syncQueued = true
        system.later(0) { [weak self] in
            guard let self else { return }
            self.syncQueued = false
            if self.d.active { self.sync() }
        }
    }

    /// A window went away: nothing may keep pointing at it.
    func forget(_ w: Win) {
        ui.cc.marks.removeAll { $0 === w }
    }

    public func sync() {
        guard let m = metrics else { return }
        let model = clampUI()
        var next = Scene(metrics: m)
        next.pace = session.settings.values.animationTime
        next.wanted = d.active && (d.mode == .home || overlay != nil)
        if d.mode == .home { next.home = syncHome(model, m) }
        switch overlay {
        case .center: next.center = syncCenter(m)
        case .scratch: next.scratch = syncScratch()
        case .ask: next.ask = syncAsk()
        case nil: break
        }
        // However the answer went off the screen, Claude is not left working on it.
        if overlay != .ask { stopAsk() }
        if overlay == .scratch && ui.scratch.zone == .input { next.field = .scratch }
        else if overlay == .center && ui.cc.zone == .search { next.field = .search }
        else if overlay == .center && ui.cc.zone == .name { next.field = .name }
        scene = next
        onScene?(next)
    }

    // ----- what is typed into the fields -----

    public func setQuery(_ text: String) {
        guard overlay == .center, ui.cc.zone == .search, text != ui.cc.query else { return }
        ui.cc.query = text
        ui.cc.result = 0
        sync()
    }

    public func setName(_ text: String) {
        guard overlay == .center, ui.cc.zone == .name, text != ui.cc.name else { return }
        ui.cc.name = text
        sync()
    }

    public func setScratchText(_ text: String) {
        guard overlay == .scratch, text != ui.scratch.text else { return }
        ui.scratch.text = text
        sync()
    }

    // ----- opening the layers -----

    private func openCenter(_ zone: Zone = .cards, web: Bool = false) {
        ui.cc = CenterUI()
        ui.cc.zone = zone
        ui.cc.web = web
        ccRow = 0
        overlay = .center
    }

    private func closeOverlay() {
        overlay = nil
        d.dirty = true
    }

    private func openScratch(list: Bool, select: Thought? = nil) {
        ui.scratch = ScratchUI()
        ui.scratch.from = d.sourceNow()
        ui.scratch.list = list
        if list {
            let all = d.thoughtsSorted()
            if !all.isEmpty {
                ui.scratch.zone = .list
                ui.scratch.idx = max(0, select.flatMap { s in all.firstIndex { $0 === s } } ?? 0)
            }
        }
        overlay = .scratch
    }

    /// The summon key. A second tap straight after the first is the flip.
    public func summon() {
        guard d.active, metrics != nil else { return }
        let now = system.now()
        if overlay == .center && now - lastSummon < doubleTapMs {
            overlay = nil
            d.flip()
            return
        }
        if overlay != nil {
            closeOverlay()
        } else {
            openCenter()
            lastSummon = now
        }
        d.commit()
    }

    // ----- search -----

    private static let hasScheme = regex("^[a-z][a-z0-9+.-]*://", [.caseInsensitive])
    private static let isLocalhost = regex("^localhost(:\\d+)?(/\\S*)?$", [.caseInsensitive])
    private static let looksLikeHost = regex("^[^\\s]+\\.[^\\s]{2,}$")

    /// Where typed text leads on the web: to the address if it is one, and to a search
    /// for it either way. With a browser on screen that is where it opens, so the
    /// address field also offers to leave that page be and use a new window.
    private func webResults(_ text: String, both: Bool) -> [Found] {
        let here = d.browserHere() != nil
        let place = here ? "This window" : "Browser"
        let uri = Self.hasScheme.matches(text) ? text : Self.isLocalhost.matches(text) ? "http://\(text)" : Self.looksLikeHost.matches(text) ? "https://\(text)" : nil
        var out: [Found] = []
        if let uri { out.append(Found(kind: .uri(uri, false), glyph: .symbol("globe"), label: "Go to \(text)", hint: place)) }
        out.append(Found(kind: .web(text, false), glyph: .symbol("magnifyingglass"), label: "Search the web for “\(text)”", hint: place))
        if both && here {
            let first = out[0]
            let again: Found.Kind
            switch first.kind {
            case let .uri(uri, _): again = .uri(uri, true)
            default: again = .web(text, true)
            }
            out.insert(Found(kind: again, glyph: first.glyph, label: first.label, hint: "New window"), at: 1)
        }
        return out
    }

    /// A question for Claude about the window on screen: about what it is showing, or,
    /// for a browser, about the whole page (which is read by selecting all of it). With
    /// nothing typed, the question is for a summary.
    private func askResults(_ text: String) -> [Found] {
        let w = d.mode == .focus ? d.current : nil
        let label = text.isEmpty ? "Summarize" : text
        let glyph = Glyph.symbol("questionmark.bubble.fill")
        var out = [Found(kind: .ask(text, false), glyph: glyph, label: label, hint: w != nil ? "This screen" : "No window")]
        if d.browserOf(w) != nil { out.append(Found(kind: .ask(text, true), glyph: glyph, label: label, hint: "Whole page · selects it")) }
        return out
    }

    private func searchResults(_ query: String) -> [Found] {
        let typed = query.trimmingCharacters(in: .whitespaces)
        if ui.cc.ask { return askResults(typed) }
        let q = typed.lowercased()
        if q.isEmpty { return [] }
        if ui.cc.web { return webResults(typed, both: true) }
        func hit(_ text: String) -> Bool { text.lowercased().contains(q) }
        var out: [Found] = []
        for w in d.mru() where hit(d.title(w)) || hit(w.app.name) {
            out.append(Found(kind: .win(w), glyph: .app(w.app), label: d.title(w), hint: "Window · \(w.app.name)"))
        }
        for g in session.state.data.groups where hit(g.name) || g.windows.contains(where: { hit($0.title) }) {
            out.append(Found(kind: .group(g), glyph: .symbol("folder.fill"), label: g.name, hint: "Group · \(plural(g.windows.count, "window"))"))
        }
        // (They are already in order of name, and sorting by rank keeps that order.)
        let apps = d.allApps().compactMap { app -> (rank: Int, app: AppInfo)? in
            let lower = app.name.lowercased()
            return lower.hasPrefix(q) ? (0, app) : lower.contains(q) ? (1, app) : nil
        }.enumerated().sorted { a, b in a.element.rank != b.element.rank ? a.element.rank < b.element.rank : a.offset < b.offset }
        for (_, found) in apps.prefix(4) {
            let running = !d.windowsOf(found.app.id).isEmpty
            out.append(Found(kind: .app(found.app), glyph: .app(found.app), label: running ? "New \(found.app.name) window" : found.app.name, hint: "App"))
        }
        // However many windows and apps match, the web stays on the list.
        let web = webResults(typed, both: false)
        return Array(out.prefix(8 - web.count)) + web
    }

    private func runResult(_ r: Found) {
        switch r.kind {
        case let .ask(question, whole):
            startAsk(question, whole: whole)
        case let .win(w):
            d.show(w)
        case let .group(group):
            d.restoreGroup(group)
        case let .app(app):
            _ = d.newWindowFor(app)
            waitForLaunch("Opening \(app.name)…")
        case let .uri(uri, newWindow):
            d.openUri(uri, newWindow: newWindow)
            waitForLaunch("Opening browser…")
        case let .web(query, newWindow):
            d.searchWeb(query, newWindow: newWindow)
            waitForLaunch("Opening browser…")
        }
    }

    /// Something was started and its window has not appeared yet. Step out of the way;
    /// the window comes to the front when it arrives.
    private func waitForLaunch(_ note: String) {
        overlay = nil
        if d.mode == .home { ui.home.note = note } else { d.dirty = true }
    }

    // ----- asking Claude -----

    /// Put a question to Claude about the window on screen. The picture is taken first:
    /// reading the whole page selects it, and it should be seen as it was.
    private func startAsk(_ question: String, whole: Bool) {
        let w = d.mode == .focus ? d.current : nil
        stopAsk()
        let ask = AskUI()
        ask.question = question.isEmpty ? "Summarize this." : question
        ask.state = "reading"
        ui.ask = ask
        let about = Question(question: ask.question)
        let from = w.map { d.describe($0) }
        about.title = from?.title
        about.app = from?.app
        let settings = session.settings.values
        let live = { [weak self] in self != nil && self!.ui.ask === ask && self!.d.active }
        let send = { [weak self] in
            guard let self, live() else { return }
            ask.state = "asking"
            self.queueSync()
            self.askStop = self.system.ask(about, model: settings.askModel, command: settings.claudeCommand, heard: { [weak self] answer in
                guard live() else { return }
                ask.answer = answer
                self?.queueSync()
            }, done: { [weak self] answer, problem in
                guard live() else { return }
                self?.askStop = nil
                ask.answer = answer
                ask.state = problem ?? "done"
                self?.queueSync()
            })
        }
        // Its address, and then its text if that is not in hand and may be fetched.
        let gather = { [weak self] in
            guard let self, let from, self.d.canFindPage(from) else {
                send()
                return
            }
            self.d.pageAddress(from) { [weak self] uri in
                about.uri = uri
                guard let self, let uri, about.text == nil, settings.askFetchPage, live() else {
                    send()
                    return
                }
                self.system.pageText(uri: uri, title: pageTitle(from.title)) { text in
                    about.text = text
                    send()
                }
            }
        }
        guard let w else {
            overlay = .ask
            gather()
            return
        }
        if !whole { overlay = .ask }
        system.picture(of: w, longest: 2000) { [weak self] picture in
            guard let self, live() else { return }
            about.picture = picture
            guard whole else {
                gather()
                return
            }
            // The window needs the keyboard for that, so this steps out of its way and
            // comes back with the answer.
            self.system.selectAll(w) { [weak self] text in
                guard let self, live() else { return }
                about.text = text
                about.whole = text != nil
                self.overlay = .ask
                gather()
                self.d.commit()
            }
        }
        if whole {
            overlay = nil
            d.dirty = true
        }
    }

    private func stopAsk() {
        askStop?()
        askStop = nil
    }

    /// For `wholescreen status` and the tests.
    public func askStatus() -> [String: Any] {
        ["state": ui.ask.state, "question": ui.ask.question, "answer": String(ui.ask.answer.prefix(600))]
    }

    private func syncAsk() -> AskScene {
        let ask = ui.ask
        let waiting = ask.state == "reading" || ask.state == "asking"
        let problem: String
        switch ask.state {
        case "login": problem = "Not logged in. In a terminal: wholescreen login"
        case "missing": problem = "Claude Code is not installed"
        case "reading", "asking", "done": problem = ""
        default: problem = ask.state
        }
        let words = !ask.answer.isEmpty ? ask.answer : !problem.isEmpty ? problem : ask.state == "reading" ? "Reading…" : waiting ? "Asking…" : ""
        var keys = [LegendItem("↑ ↓", "Scroll")]
        if !ask.answer.isEmpty { keys.append(LegendItem("C", "Copy")) }
        keys.append(LegendItem("Esc", waiting ? "Stop" : "Close"))
        return AskScene(question: ask.question, answer: words, note: ask.answer.isEmpty && !problem.isEmpty, legend: keys)
    }

    private func askKey(_ key: String) -> Bool {
        switch key {
        case "Escape": closeOverlay()
        case "ArrowDown": onAskScroll?(.line(1))
        case "ArrowUp": onAskScroll?(.line(-1))
        case "PageDown", " ": onAskScroll?(.page(1))
        case "PageUp": onAskScroll?(.page(-1))
        case "Home": onAskScroll?(.top)
        case "End": onAskScroll?(.bottom)
        default:
            if key.lowercased() == "c" && !ui.ask.answer.isEmpty { system.copy(ui.ask.answer) }
        }
        return true
    }

    /// What became of following a thought back to where it was jotted: nothing to do
    /// if it got there or is still finding out.
    private func followed(_ result: Followed) {
        switch result {
        case .there, .pending: break
        case .launched: waitForLaunch("Opening browser…")
        case let .note(note): if overlay == .scratch { ui.scratch.note = note }
        }
    }

    // ----- keys -----

    /// A key pressed while a layer is up, by the name a browser would give it
    /// ("Escape", "ArrowLeft", "a", " "). False if it is not one of this desktop's: it
    /// then belongs to the text field, if the keyboard is in one.
    @discardableResult
    public func key(_ key: String, shift: Bool = false) -> Bool {
        guard d.active, metrics != nil else { return false }
        let handled: Bool
        switch overlay {
        case .scratch: handled = scratchKey(key, shift)
        case .ask: handled = askKey(key)
        case .center: handled = centerKey(key)
        case nil: handled = d.mode == .home ? homeKey(key, shift) : false
        }
        if handled { d.commit() }
        return handled
    }

    public func click(_ what: Click) {
        guard d.active, metrics != nil else { return }
        switch what {
        case let .tab(id):
            if ui.home.move == nil, let tab = Tab(rawValue: id) {
                ui.home.tab = tab
                ui.home.row = .tiles
                ui.home.card = 0
            }
        case let .tile(key):
            let model = homeModel()
            if ui.home.move == nil, let i = model.tiles.firstIndex(where: { $0.key == key }) {
                if ui.home.row == .tiles && i == model.index {
                    openTile(model.tiles[i])
                } else {
                    ui.home.at[ui.home.tab] = i
                    ui.home.row = .tiles
                    ui.home.card = 0
                }
            }
        case let .homeCard(id):
            let model = homeModel()
            if let i = model.cards.firstIndex(where: { cardID($0) == id }) {
                ui.home.row = .cards
                ui.home.card = i
                openHomeCard(model.cards[i])
            }
        case let .action(id):
            homeAction(id)
        case let .centerCard(id):
            if let w = d.mru().first(where: { "w:\($0.id)" == id }) { d.show(w) }
        case let .dock(id):
            ui.cc.zone = .dock
            runDock(id)
        case let .result(i):
            let found = searchResults(ui.cc.query)
            if found.indices.contains(i) { runResult(found[i]) }
        case let .thought(id):
            if let i = d.thoughtsSorted().firstIndex(where: { "t:\($0.id)" == id }) {
                ui.scratch.list = true
                ui.scratch.zone = .list
                ui.scratch.idx = i
            }
        case .scrim:
            if overlay != nil { closeOverlay() }
        }
        d.commit()
    }

    private func cardID(_ card: CardModel) -> String {
        card.kind == .thought ? "t:\(card.t!.id)" : "w:\(card.w!.id)"
    }

    private func openTile(_ tile: TileModel) {
        switch tile.kind {
        case .app:
            let running = !d.windowsOf(tile.app!.id).isEmpty
            if !d.openApp(tile.app!) { ui.home.note = "Could not start \(tile.name)" }
            else if !running { ui.home.note = "Opening \(tile.name)…" }
        case .scratch:
            openScratch(list: true)
        case .group:
            d.restoreGroup(tile.group!)
        }
    }

    private func newFromTile(_ tile: TileModel) {
        if tile.kind == .app {
            if d.newWindowFor(tile.app!) { ui.home.note = "Opening \(tile.name)…" }
        } else if tile.kind == .scratch {
            openScratch(list: false)
        }
    }

    private func openHomeCard(_ card: CardModel?) {
        guard let card else { return }
        switch card.kind {
        case .win: d.show(card.w!)
        case .thought: openScratch(list: true, select: card.t)
        case .saved: d.restoreGroup(card.group!, only: card.w)
        }
    }

    /// Forgetting a group takes two presses.
    private func deleteSelectedGroup() {
        guard let tile = homeModel().tile, tile.kind == .group, let group = tile.group else { return }
        if ui.home.confirm == group.id {
            d.deleteGroup(group)
            ui.home.confirm = nil
            ui.home.row = .tiles
        } else {
            ui.home.confirm = group.id
        }
    }

    /// What the buttons on the right do; the keys printed on them come here too.
    private func homeAction(_ id: String) {
        let model = homeModel()
        guard let tile = model.tile else { return }
        switch id {
        case "open": openTile(tile)
        case "new": newFromTile(tile)
        case "delete": deleteSelectedGroup()
        case "favorite": toggleFavorite(tile)
        case "move": startMove(tile, model.index)
        case "drop": ui.home.move = nil
        case "undo": undoMove()
        default: break
        }
    }

    /// (A window that belongs to no installed app has nothing to be found by later.)
    private func toggleFavorite(_ tile: TileModel) {
        if tile.kind == .app, let app = tile.app, app.path != nil { d.setFavorite(app.id, !tile.favorite) }
    }

    /// Pick a favorite up. Its place is saved as it goes, so what was there before is
    /// kept for Esc to put back.
    private func startMove(_ tile: TileModel, _ index: Int) {
        guard ui.home.tab == .apps, tile.kind == .app, tile.favorite else { return }
        ui.home.move = Move(key: tile.key, from: index, was: d.favorites().map { $0.app.id })
        ui.home.row = .tiles
    }

    private func undoMove() {
        guard let move = ui.home.move else { return }
        d.setFavorites(move.was)
        ui.home.at[.apps] = move.from
        ui.home.move = nil
    }

    private func moveKey(_ key: String, _ model: HomeModel) -> Bool {
        let cols = grid.cols, index = model.index
        // The favorites come first on their page; a favorite stays among them.
        let last = model.tiles.filter { $0.kind == .app && $0.favorite }.count - 1
        var to = index
        switch key {
        case "ArrowLeft": to = index - 1
        case "ArrowRight": to = index + 1
        case "ArrowUp": if index >= cols { to = index - cols }
        case "ArrowDown":
            if index + cols <= last { to = index + cols }
            else if index / cols < last / cols { to = last }
        case "Home": to = 0
        case "End": to = last
        case "Escape":
            undoMove()
            return true
        case "Enter", " ":
            ui.home.move = nil
            return true
        default:
            if key.lowercased() == "m" { ui.home.move = nil }
            return true
        }
        to = max(0, min(last, to))
        if to != index, let app = model.tile?.app {
            d.moveFavorite(app.id, to: to)
            ui.home.at[.apps] = to
        }
        return true
    }

    private func homeKey(_ key: String, _ shift: Bool) -> Bool {
        let g = grid
        let lower = key.lowercased()
        let model = homeModel()
        let index = model.index, tile = model.tile
        if ui.home.move != nil { return moveKey(key, model) }
        if lower != "x" && key != "Delete" { ui.home.confirm = nil }
        ui.home.note = ""
        let n = model.tiles.count
        func go(_ i: Int) {
            ui.home.at[ui.home.tab] = clampIndex(i, n)
            ui.home.card = 0
        }
        switch key {
        case "Escape":
            if d.left != nil { d.flip() }
            return true
        case "Tab":
            let all = Tab.allCases
            let at = all.firstIndex(of: ui.home.tab)!
            ui.home.tab = all[(at + (shift ? all.count - 1 : 1)) % all.count]
            ui.home.row = .tiles
            ui.home.card = 0
            return true
        case "ArrowLeft", "ArrowRight":
            let step = key == "ArrowLeft" ? -1 : 1
            if ui.home.row == .cards { ui.home.card += step }
            else if step < 0 ? index % g.cols > 0 : index % g.cols < g.cols - 1 { go(index + step) }
            return true
        case "ArrowDown":
            if ui.home.row != .tiles { return true }
            // Onto the last tile when the row below is too short to have one underneath.
            if index + g.cols < n { go(index + g.cols) }
            else if n > 0, index / g.cols < (n - 1) / g.cols { go(n - 1) }
            return true
        case "ArrowUp":
            if ui.home.row == .cards { ui.home.row = .tiles }
            else if index >= g.cols { go(index - g.cols) }
            return true
        case "PageDown", "PageUp":
            if ui.home.row == .tiles { go(index + (key == "PageUp" ? -1 : 1) * g.rows * g.cols) }
            return true
        case "Home", "End":
            if ui.home.row == .tiles { go(key == "Home" ? 0 : n - 1) }
            return true
        case "Enter":
            if ui.home.row == .cards { openHomeCard(model.cards.indices.contains(ui.home.card) ? model.cards[ui.home.card] : nil) }
            else if let tile { openTile(tile) }
            return true
        case "Delete":
            deleteSelectedGroup()
            return true
        case "/":
            openCenter(.search)
            return true
        case "+", "=":
            session.setGridColumns(g.cols - 1)
            return true
        case "-", "_":
            session.setGridColumns(g.cols + 1)
            return true
        default:
            break
        }
        switch lower {
        case "n": if let tile { newFromTile(tile) }
        case "x": deleteSelectedGroup()
        case "f": if let tile { toggleFavorite(tile) }
        case "m": if let tile { startMove(tile, index) }
        case "w": if !model.cards.isEmpty { ui.home.row = ui.home.row == .cards ? .tiles : .cards }
        case "l": openCenter(.search, web: true)
        default: return false
        }
        return true
    }

    private func runDock(_ id: String) {
        let entries = dock()
        guard let at = entries.firstIndex(where: { $0.id == id }) else { return }
        ui.cc.dock = at
        if id != "address" { ui.cc.web = false }
        if id != "ask" { ui.cc.ask = false }
        if id != "exit" { ui.cc.confirmExit = false }
        switch id {
        case "home":
            ui.home.row = .tiles
            ui.home.note = ""
            d.goHome()
        case "search", "address", "ask":
            ui.cc.zone = .search
            ui.cc.web = id == "address"
            ui.cc.ask = id == "ask"
            ui.cc.query = ""
            ui.cc.result = 0
        case "scratch":
            openScratch(list: false)
        case "group":
            if ui.cc.marks.isEmpty { ui.cc.marks = d.suggestMarks() }
            if ui.cc.marks.isEmpty {
                ui.cc.note = "Nothing to put away"
                break
            }
            ui.cc.note = ""
            ui.cc.name = d.defaultGroupName()
            ui.cc.zone = .name
            // Bring what is about to be put away into view.
            ui.cc.card = max(0, d.mru().firstIndex { ui.cc.marks.contains($0) } ?? 0)
        case "notices":
            switch d.toggleHold() {
            case .some(true): ui.cc.note = "Notifications are held"
            case .some(false): ui.cc.note = "Notifications are on"
            case nil: ui.cc.note = "No Focus shortcut to run"
            }
        case "music":
            if !system.playPause() { ui.cc.note = "Nothing to play" }
        case "power":
            closeOverlay()
            system.power()
        case "exit":
            if ui.cc.confirmExit {
                // Leaving tears these layers down, so let the key finish first.
                system.later(0) { [weak self] in self?.session.exit() }
            } else {
                ui.cc.confirmExit = true
            }
        default:
            break
        }
    }

    private func centerKey(_ key: String) -> Bool {
        let lower = key.lowercased()
        let list = d.mru()

        if ui.cc.zone == .search {
            switch key {
            case "Escape":
                ui.cc.zone = .cards
                ui.cc.query = ""
            case "ArrowDown":
                ui.cc.result += 1
            case "ArrowUp":
                ui.cc.result -= 1
            case "Enter":
                let found = searchResults(ui.cc.query)
                if found.indices.contains(ui.cc.result) { runResult(found[ui.cc.result]) }
            case "Tab":
                break
            default:
                return false
            }
            return true
        }

        if ui.cc.zone == .name {
            if key == "Escape" {
                ui.cc.zone = .cards
                return true
            }
            if key == "Enter" {
                let name = ui.cc.name.trimmingCharacters(in: .whitespaces)
                let marks = ui.cc.marks
                ui.cc.marks = []
                ui.cc.card = 0
                ui.cc.zone = .cards
                d.saveGroup(name.isEmpty ? d.defaultGroupName() : name, marks)
                return true
            }
            return key == "Tab"
        }

        if lower != "q" && key != "Enter" { ui.cc.confirmExit = false }
        ui.cc.note = ""
        let sel = ui.cc.zone == .cards && list.indices.contains(ui.cc.card) ? list[ui.cc.card] : nil
        let entries = dock()
        switch key {
        case "Escape":
            closeOverlay()
            return true
        case "Tab":
            overlay = nil
            d.flip()
            return true
        case "ArrowLeft", "ArrowRight":
            let step = key == "ArrowLeft" ? -1 : 1
            if ui.cc.zone == .cards { ui.cc.card += step } else { ui.cc.dock += step }
            ui.cc.confirmExit = false
            return true
        case "ArrowDown":
            // Down the grid, and from its last row to the dock.
            let cols = ccCols, count = list.count
            if ui.cc.zone != .cards { ui.cc.zone = .dock }
            else if ui.cc.card + cols < count { ui.cc.card += cols }
            else if count > 0, ui.cc.card / cols < (count - 1) / cols { ui.cc.card = count - 1 }
            else { ui.cc.zone = .dock }
            return true
        case "ArrowUp":
            if ui.cc.zone != .cards {
                if !list.isEmpty { ui.cc.zone = .cards }
            } else if ui.cc.card >= ccCols {
                ui.cc.card -= ccCols
            }
            return true
        case "Enter":
            if let sel { d.show(sel) }
            else if ui.cc.zone == .dock, entries.indices.contains(ui.cc.dock) { runDock(entries[ui.cc.dock].id) }
            return true
        case " ":
            if let sel {
                if ui.cc.marks.contains(sel) { ui.cc.marks.removeAll { $0 === sel } } else { ui.cc.marks.append(sel) }
            }
            return true
        case "Delete", "Backspace":
            if let sel { d.closeWin(sel) }
            return true
        default:
            break
        }
        if let sel {
            switch lower {
            case "s":
                if let note = d.splitWith(sel) { ui.cc.note = note }
                return true
            case "x":
                d.closeWin(sel)
                return true
            case "t":
                d.toggleBars(sel)
                return true
            default:
                break
            }
        }
        if let item = entries.first(where: { $0.key == lower }) {
            runDock(item.id)
            return true
        }
        return false
    }

    private func scratchKey(_ key: String, _ shift: Bool) -> Bool {
        let list = d.thoughtsSorted()
        if key == "Escape" {
            closeOverlay()
            return true
        }
        if ui.scratch.zone == .input {
            if key == "Enter" && !shift {
                let text = ui.scratch.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    d.addThought(text, from: ui.scratch.from)
                    ui.scratch.text = ""
                }
                // A quick jot puts you straight back. While reviewing, stay.
                if !ui.scratch.list || text.isEmpty { closeOverlay() }
                return true
            }
            if key == "Tab" {
                ui.scratch.list = true
                if !list.isEmpty {
                    ui.scratch.zone = .list
                    ui.scratch.idx = 0
                }
                return true
            }
            // Down from the last line of what is being typed is the list.
            if key == "ArrowDown" && ui.scratch.list && !list.isEmpty && !ui.scratch.text.contains("\n") {
                ui.scratch.zone = .list
                ui.scratch.idx = 0
                return true
            }
            return false
        }

        let thought = list.indices.contains(ui.scratch.idx) ? list[ui.scratch.idx] : nil
        ui.scratch.note = ""
        switch key {
        case "ArrowDown":
            ui.scratch.idx += 1
        case "ArrowUp":
            if ui.scratch.idx == 0 { ui.scratch.zone = .input } else { ui.scratch.idx -= 1 }
        case "Tab":
            ui.scratch.zone = .input
        case "Enter":
            if let thought {
                followed(d.followThought(thought) { [weak self] result in
                    self?.followed(result)
                    self?.d.commit()
                })
            }
        case " ":
            if let thought { d.toggleThought(thought) }
        case "Delete", "Backspace":
            if let thought { d.removeThought(thought) }
        case "/":
            if let thought {
                d.searchWeb(thought.text)
                waitForLaunch("Opening browser…")
            }
        default:
            if let thought {
                if key.lowercased() == "d" { d.toggleThought(thought) }
                else if key.lowercased() == "x" { d.removeThought(thought) }
            }
        }
        return true
    }
}
