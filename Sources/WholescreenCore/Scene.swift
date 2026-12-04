import Foundation

// What the layers show, worked out by the Controller and drawn by the app. Everything
// is in em of one size that follows the screen, so the layout keeps its proportions on
// any display; where things are laid out by hand, the arithmetic is here, so that the
// keys (which have to know how many tiles are in a row) and the drawing agree.

public struct Metrics: Equatable {
    public let W: Double
    public let H: Double
    public let em: Double
    public let padX: Double

    // Home: the grid of apps on the left, what is selected on the right.
    public let gridTop: Double
    public let areaH: Double
    public let panelW: Double
    public let gridW: Double
    public let bleed: Double
    public let shelfH: Double

    // A window card, on the home screen's shelf and in the control center.
    public let cardW: Double
    public let cardH: Double
    public let thumbW: Double
    public let thumbH: Double

    // The control center, from the top: status line and clock, then what is left for
    // the cards, the dock, the keys.
    public let headH: Double
    public let dockH: Double
    public let legendH: Double
    public let nameRowH: Double

    public init(width: Double, height: Double) {
        W = width
        H = height
        em = max(9, min(0.017 * height, 0.0125 * width, 24))
        padX = (0.06 * width).rounded()
        gridTop = (7.8 * em).rounded()
        areaH = height - gridTop - (5.2 * em).rounded()
        panelW = min(29 * em, 0.34 * width).rounded()
        gridW = width - 2 * padX - panelW - (3.6 * em).rounded()
        bleed = (0.7 * em).rounded()
        shelfH = (16.8 * em).rounded()
        thumbW = (14 * em).rounded()
        thumbH = (7.6 * em).rounded()
        cardW = (15.14 * em).rounded(.up)
        cardH = (11.9 * em).rounded(.up)
        headH = (6.4 * em).rounded()
        dockH = (7.6 * em).rounded()
        legendH = (4.0 * em).rounded()
        nameRowH = (3.0 * em).rounded()
    }

    /// How big a tile is follows from how many go in a row; how many rows fit follows
    /// from that.
    public func grid(columns: Int) -> Grid {
        let cell = (gridW / Double(columns)).rounded(.down)
        let tile = min(cell - 1.1 * em, 7.4 * em).rounded()
        let rowH = tile + (3 * em).rounded()
        return Grid(cols: columns, cell: cell, tile: tile, rowH: rowH, rows: max(1, Int(areaH / rowH)))
    }
}

public struct Grid: Equatable {
    public let cols: Int
    public let cell: Double
    public let tile: Double
    public let rowH: Double
    public let rows: Int
}

/// Where the control center's cards go: as few rows as the width of the screen allows,
/// with the cards shared out evenly between them, and the last row just above the dock.
/// If there are more rows than fit, they slide to keep the selected card on screen.
public struct CardLayout: Equatable {
    public var cols = 1
    public var fit = 0          // rows on screen
    public var first = 0        // the first of those
    public var rows = 0
    public var x0 = 0.0
    public var y0 = 0.0         // of the first row on screen
    public var stepX = 0.0
    public var stepY = 0.0
    public var blockW = 0.0
    public var blockH = 0.0
    public var lift = 0.0

    public init() {}

    public init(_ m: Metrics, count: Int, selected: Int, top: Double, bottom: Double, wasFirst: Int) {
        guard count > 0 else { return }
        let gapX = (1.1 * m.em).rounded(), gapY = (1.3 * m.em).rounded()
        // Room above the top row for the selected card, which is raised a little.
        lift = (1.2 * m.em).rounded()
        let most = max(1, Int((m.W - 2 * m.padX + gapX) / (m.cardW + gapX)))
        rows = Int((Double(count) / Double(most)).rounded(.up))
        cols = Int((Double(count) / Double(rows)).rounded(.up))
        fit = max(1, min(rows, Int((bottom - top - lift + gapY) / (m.cardH + gapY))))

        let row = selected / cols
        first = wasFirst
        if row < first { first = row }
        if row >= first + fit { first = row - fit + 1 }
        first = max(0, min(first, rows - fit))

        stepX = m.cardW + gapX
        stepY = m.cardH + gapY
        blockW = Double(cols) * m.cardW + Double(cols - 1) * gapX
        blockH = Double(fit) * m.cardH + Double(fit - 1) * gapY
        x0 = ((m.W - blockW) / 2).rounded()
        y0 = bottom - blockH
    }

    /// The top left corner of card `i`, on the screen.
    public func origin(_ i: Int) -> (x: Double, y: Double) {
        (x0 + Double(i % cols) * stepX, y0 + Double(i / cols - first) * stepY)
    }
}

public struct LegendItem: Equatable {
    public let keys: [String]
    public let text: String

    init(_ keys: String, _ text: String) {
        self.keys = keys.split(separator: " ").map(String.init)
        self.text = text
    }
}

public enum Glyph: Equatable {
    case app(AppInfo)
    /// The name of an SF Symbol.
    case symbol(String)
}

public struct TileItem: Identifiable, Equatable {
    public enum Kind: Equatable {
        case app, scratch, group
    }

    public let id: String
    public let kind: Kind
    public let name: String
    public let glyph: Glyph
    public let index: Int
    public let on: Bool
    public let muted: Bool
    public let moving: Bool
    public let hue: Int
    /// A favorite, among all the apps.
    public let star: Bool
    /// Running.
    public let dot: Bool
}

public struct CardItem: Identifiable, Equatable {
    public let id: String
    /// The window, for a card that is one; a thought's card has its words instead.
    public let win: UInt32?
    public let app: AppInfo?
    public let note: String?
    public let title: String
    public let sub: String
    public let on: Bool
    public let muted: Bool
    public let marked: Bool
    public let stale: Bool
    public let badge: String
}

public struct ActionItem: Identifiable, Equatable {
    public let key: String
    public let label: String
    public let id: String
    public let main: Bool
}

public struct TabItem: Identifiable, Equatable {
    public let id: String
    public let name: String
    public let count: Int
    public let on: Bool
}

public struct HomeScene: Equatable {
    public var tabs: [TabItem]
    public var clock: String
    public var grid: Grid
    /// The tiles of the rows on screen, and of one more above and below.
    public var tiles: [TileItem]
    public var firstRow: Int
    public var totalRows: Int
    public var title: String
    public var status: String
    public var actions: [ActionItem]
    public var extras: [ActionItem]
    public var shelfLabel: String
    public var cards: [CardItem]
    public var legend: [LegendItem]
    public var hue: Int
    public var glyph: Glyph?
    public var glyphKey: String
}

public struct ResultItem: Identifiable, Equatable {
    public let id: Int
    public let glyph: Glyph
    public let label: String
    public let hint: String
    public let on: Bool
}

public struct DockItem: Identifiable, Equatable {
    public let id: String
    public let hotkey: String
    public let icon: String
    public let label: String
    public let badge: Int
    public let on: Bool
}

public struct CenterScene: Equatable {
    public var status: String
    /// "", "note" or "over".
    public var tone: String
    public var time: String
    public var date: String
    public var showCards: Bool
    public var cards: [CardItem]
    public var layout: CardLayout
    /// The search, the address field or the question for Claude, while one is open.
    public var searching: Bool
    public var hint: String
    public var query: String
    public var results: [ResultItem]
    /// The name of the group being put away, while it is being typed.
    public var naming: String?
    public var dock: [DockItem]
    public var legend: [LegendItem]
}

public struct ThoughtItem: Identifiable, Equatable {
    public let id: String
    public let text: String
    public let meta: String
    public let on: Bool
    public let done: Bool
}

public struct ScratchScene: Equatable {
    public var heading: String
    /// The heading is the title of the window the thought is about.
    public var headingIsWindow: Bool
    public var text: String
    public var typing: Bool
    /// Nil while the list is not showing.
    public var list: [ThoughtItem]?
    public var legend: [LegendItem]
}

public struct AskScene: Equatable {
    public var question: String
    public var answer: String
    /// The answer is something that went wrong.
    public var note: Bool
    public var legend: [LegendItem]
}

/// The text field the keyboard goes to, if any.
public enum Field: Equatable {
    case none, search, name, scratch
}

public struct Scene: Equatable {
    /// Whether any layer is up: the home screen, or one of the others over a window.
    public var wanted = false
    public var metrics: Metrics
    public var home: HomeScene?
    public var center: CenterScene?
    public var scratch: ScratchScene?
    public var ask: AskScene?
    public var field: Field = .none
    /// How long animations take, as a part of how long they were drawn to take.
    public var pace = 1.0

    public init(metrics: Metrics) {
        self.metrics = metrics
    }
}

/// How far to move the answer from Claude.
public enum AskScroll {
    case line(Int), page(Int), top, bottom
}
