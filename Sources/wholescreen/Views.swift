import AppKit
import WholescreenCore
import SwiftUI

// How the layers look: the home screen, the control center, the scratchpad and Claude's
// answers. What is on them is worked out in WholescreenCore (Controller, Scene); this only draws
// it. Everything is in em of one size that follows the screen, so the layout keeps its
// proportions on any display.

private struct EmKey: EnvironmentKey {
    static let defaultValue: CGFloat = 15
}

private struct PaceKey: EnvironmentKey {
    static let defaultValue = 1.0
}

extension EnvironmentValues {
    var em: CGFloat {
        get { self[EmKey.self] }
        set { self[EmKey.self] = newValue }
    }

    /// How long animations take, as a part of how long they were drawn to take (the
    /// "animation-time" setting).
    var pace: Double {
        get { self[PaceKey.self] }
        set { self[PaceKey.self] = newValue }
    }
}

/// An animation of `seconds` as drawn, at the pace in the settings; none at all at a
/// pace of nothing.
private func ease(_ seconds: Double, _ pace: Double) -> Animation? {
    pace > 0 ? .easeOut(duration: seconds * pace) : nil
}

private func rgb(_ r: Double, _ g: Double, _ b: Double, _ a: Double = 1) -> Color {
    Color(.sRGB, red: r / 255, green: g / 255, blue: b / 255, opacity: a)
}

private func white(_ a: Double) -> Color {
    Color.white.opacity(a)
}

private func hsl(_ h: Double, _ s: Double, _ l: Double, _ a: Double = 1) -> Color {
    let c = hslRGB(h, s, l)
    return Color(.sRGB, red: c.r, green: c.g, blue: c.b, opacity: a)
}

private let paper = rgb(238, 241, 246)
private let ink = rgb(6, 8, 12)
private let gold = rgb(255, 211, 77)
private let amber = rgb(255, 217, 138)
private let cream = rgb(255, 248, 230)

struct RootView: View {
    @ObservedObject var store: Store

    var body: some View {
        let scene = store.scene, m = scene.metrics
        ZStack(alignment: .topLeading) {
            if let home = scene.home { HomeView(home: home, m: m).transition(.opacity) }
            if let center = scene.center { CenterView(center: center, m: m).transition(.opacity) }
            if let scratch = scene.scratch { ScratchView(scratch: scratch, m: m).transition(.opacity) }
            if let ask = scene.ask { AskView(ask: ask, m: m).transition(.opacity) }
        }
        .frame(width: m.W, height: m.H, alignment: .topLeading)
        .environment(\.em, m.em)
        .environment(\.pace, scene.pace)
        .environmentObject(store)
        .foregroundStyle(paper)
        .font(.system(size: m.em))
        .animation(ease(0.16, scene.pace), value: [scene.home != nil, scene.center != nil, scene.scratch != nil, scene.ask != nil])
    }
}

// ----- the pieces lists are made of -----

private struct Kbd: View {
    let key: String
    var dark = false
    var small = false
    @Environment(\.em) private var em

    var body: some View {
        let size = (small ? 0.62 : 0.78) * em
        Text(key)
            .font(.system(size: size, weight: .medium))
            .foregroundStyle(dark ? ink : white(small ? 0.6 : 0.92))
            .padding(.horizontal, 0.5 * size)
            .padding(.vertical, 0.15 * size)
            .frame(minWidth: 1.9 * size)
            .overlay(RoundedRectangle(cornerRadius: 0.4 * size).strokeBorder(dark ? Color.black.opacity(0.35) : white(small ? 0.2 : 0.34), lineWidth: 1))
    }
}

/// The keys, along the bottom of every layer. A row of them that is too long for the
/// screen is drawn a little smaller rather than cut short.
private struct Legend: View {
    let items: [LegendItem]
    var left = false
    @Environment(\.em) private var em

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(1)
            row(0.92)
            row(0.84)
            row(0.76)
            row(0.68)
        }
        .frame(maxWidth: .infinity, alignment: left ? .leading : .trailing)
    }

    private func row(_ scale: CGFloat) -> some View {
        let size = 0.85 * em * scale
        return HStack(spacing: 1.4 * size) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(spacing: 0.35 * size) {
                    ForEach(Array(item.keys.enumerated()), id: \.offset) { _, key in Kbd(key: key) }
                    Text(item.text).lineLimit(1).fixedSize()
                }
            }
        }
        .font(.system(size: size))
        .foregroundStyle(white(0.6))
        .environment(\.em, em * scale)
    }
}

private struct GlyphView: View {
    let glyph: Glyph
    let size: CGFloat
    @EnvironmentObject private var store: Store

    var body: some View {
        switch glyph {
        case let .app(app):
            Image(nsImage: store.icon(app)).resizable().interpolation(.high).frame(width: size, height: size)
        case let .symbol(name):
            Image(systemName: name).font(.system(size: size * 0.7, weight: .medium)).frame(width: size, height: size)
        }
    }
}

/// A window, as a card: what it looks like now, and what it is.
private struct CardView: View {
    let card: CardItem
    let m: Metrics
    @Environment(\.em) private var em
    @EnvironmentObject private var store: Store

    var body: some View {
        let lit = card.on && !card.muted
        let border: Color = lit ? .white : card.marked ? gold : card.on ? white(0.5) : .clear
        VStack(spacing: 0) {
            ZStack {
                if let note = card.note {
                    rgb(29, 26, 16)
                    Text(note)
                        .foregroundStyle(rgb(255, 243, 207))
                        .padding(.horizontal, 0.85 * em)
                        .padding(.vertical, 0.75 * em)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                } else {
                    rgb(11, 14, 21)
                    if let win = card.win, let picture = store.thumbs[win] {
                        // Fill the card's width and show the top of the window.
                        Image(decorative: picture, scale: 1).resizable().aspectRatio(contentMode: .fill)
                            .frame(width: m.thumbW, height: m.thumbH, alignment: .top)
                    } else if let app = card.app {
                        GlyphView(glyph: .app(app), size: 3.4 * em).opacity(0.9)
                    }
                    if !card.badge.isEmpty {
                        Text(card.badge)
                            .font(.system(size: 0.64 * em, weight: .semibold))
                            .padding(.horizontal, 0.9 * 0.64 * em)
                            .padding(.vertical, 0.2 * 0.64 * em)
                            .background(Capsule().fill(Color.black.opacity(0.66)))
                            .overlay(Capsule().strokeBorder(white(0.3), lineWidth: 1))
                            .padding(0.45 * em)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    }
                    if card.marked {
                        Image(systemName: "checkmark")
                            .font(.system(size: 0.8 * em, weight: .bold))
                            .foregroundStyle(rgb(26, 19, 0))
                            .frame(width: 1.5 * em, height: 1.5 * em)
                            .background(Circle().fill(gold))
                            .padding(0.45 * em)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    }
                }
            }
            .frame(width: m.thumbW, height: m.thumbH)
            .clipShape(RoundedRectangle(cornerRadius: 0.5 * em, style: .continuous))

            HStack(spacing: 0.6 * em) {
                if card.note != nil {
                    Image(systemName: "square.and.pencil")
                        .font(.system(size: 1.0 * em, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(width: 1.9 * em, height: 1.9 * em)
                        .background(RoundedRectangle(cornerRadius: 0.5 * em).fill(rgb(185, 142, 18)))
                } else if let app = card.app {
                    GlyphView(glyph: .app(app), size: 1.9 * em)
                }
                VStack(alignment: .leading, spacing: 0.1 * em) {
                    Text(card.title).font(.system(size: 0.92 * em, weight: .medium)).lineLimit(1)
                    Text(card.sub).font(.system(size: 0.74 * em)).foregroundStyle(card.stale ? rgb(255, 207, 112) : white(0.58)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 0.4 * em)
            .frame(height: m.cardH - m.thumbH - 0.57 * em - 0.17 * em)
        }
        .padding(.top, 0.57 * em)
        .padding(.bottom, 0.17 * em)
        .frame(width: m.cardW, height: m.cardH)
        .background(RoundedRectangle(cornerRadius: 0.9 * em, style: .continuous).fill(rgb(17, 20, 28, 0.94)))
        .overlay(RoundedRectangle(cornerRadius: 0.9 * em, style: .continuous).strokeBorder(border, lineWidth: 0.17 * em))
        .scaleEffect(lit ? 1.06 : 1)
        .offset(y: lit ? -0.55 * em : 0)
        .opacity(card.on || card.marked ? 1 : 0.72)
        .contentShape(Rectangle())
    }
}

/// Where the rows on screen are among all the rows.
private struct ScrollBar: View {
    let first: Int
    let shown: Int
    let total: Int
    let height: Double
    @Environment(\.em) private var em
    @Environment(\.pace) private var pace

    var body: some View {
        let thumb = max(1.5 * em, height * Double(shown) / Double(max(1, total)))
        let travel = total > shown ? (height - thumb) * Double(first) / Double(total - shown) : 0
        ZStack(alignment: .top) {
            Capsule().fill(white(0.1))
            Capsule().fill(white(0.6)).frame(height: thumb).offset(y: travel)
        }
        .frame(width: 0.22 * em, height: height)
        .animation(ease(0.2, pace), value: first)
    }
}

/// A text field. The keyboard is put in it by hand: which field has it is the model's
/// to say, not something to be left to where the last click happened to land.
private struct FieldView: NSViewRepresentable {
    var text: String
    var placeholder: String
    var size: CGFloat
    var weight: NSFont.Weight = .light
    var color: NSColor = .white
    var caret: NSColor = .white
    var multiline = false
    var selectAll = false
    var focused = true
    var onChange: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = context.coordinator
        field.usesSingleLineMode = !multiline
        field.maximumNumberOfLines = multiline ? 0 : 1
        field.lineBreakMode = multiline ? .byWordWrapping : .byClipping
        field.cell?.wraps = multiline
        field.cell?.isScrollable = !multiline
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        field.font = font
        field.textColor = color
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.foregroundColor: NSColor.white.withAlphaComponent(0.32), .font: font])
        if field.stringValue != text {
            field.stringValue = text
            field.currentEditor()?.string = text
        }
        field.caret = caret
        field.selectsAll = selectAll
        field.focus(focused)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView field: Field, context: Context) -> CGSize? {
        let width = proposal.width ?? 240
        let line = ceil(NSFont.systemFont(ofSize: size, weight: weight).boundingRectForFont.height)
        guard multiline, let cell = field.cell else { return CGSize(width: width, height: line) }
        let wanted = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 10000))
        return CGSize(width: width, height: max(line, ceil(wanted.height)))
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: FieldView

        init(_ parent: FieldView) {
            self.parent = parent
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            parent.onChange(field.stringValue)
            field.invalidateIntrinsicContentSize()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            // Enter, Tab and Esc are the layer's keys. The one that gets this far is
            // Shift+Enter, which is a new line where there can be one.
            if selector == #selector(NSResponder.insertNewline(_:)) {
                if parent.multiline { textView.insertNewlineIgnoringFieldEditor(nil) }
                return true
            }
            return selector == #selector(NSResponder.insertTab(_:)) || selector == #selector(NSResponder.insertBacktab(_:))
                || selector == #selector(NSResponder.cancelOperation(_:))
        }
    }

    final class Field: NSTextField {
        var caret = NSColor.white
        var selectsAll = false
        private var wanted = false

        func focus(_ on: Bool) {
            wanted = on
            DispatchQueue.main.async { [weak self] in self?.settle() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in self?.settle() }
        }

        private func settle() {
            guard let window else { return }
            if !wanted {
                if currentEditor() != nil { window.makeFirstResponder(nil) }
                return
            }
            guard currentEditor() == nil, window.makeFirstResponder(self), let editor = currentEditor() as? NSTextView else { return }
            editor.insertionPointColor = caret
            // A field that takes the keyboard selects what is in it, which is right
            // for a name that is only a suggestion and wrong for a thought half written.
            if !selectsAll { editor.selectedRange = NSRange(location: editor.string.utf16.count, length: 0) }
        }
    }
}

// ----- home -----

/// The home backdrop: three glows of the selected app's colour over near-black, darker
/// towards the left and the bottom where the text is.
private struct Art: View, Animatable {
    var hue: Double

    var animatableData: Double {
        get { hue }
        set { hue = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let all = Path(CGRect(origin: .zero, size: size))
            let dark = rgb(4, 5, 10)
            context.fill(all, with: .linearGradient(Gradient(colors: [rgb(8, 11, 18), dark]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
            // An ellipse of colour fading to nothing.
            func glow(_ color: Color, _ strength: Double, _ x: Double, _ y: Double, _ rx: Double, _ ry: Double) {
                var layer = context
                layer.translateBy(x: x * size.width, y: y * size.height)
                layer.scaleBy(x: rx * size.width, y: ry * size.height)
                layer.fill(Path(ellipseIn: CGRect(x: -1, y: -1, width: 2, height: 2)),
                           with: .radialGradient(Gradient(colors: [color.opacity(strength), color.opacity(0)]), center: .zero, startRadius: 0, endRadius: 1))
            }
            glow(hsl(hue, 85, 52), 0.60, 0.84, 0.16, 0.70 * 0.62, 0.90 * 0.62)
            glow(hsl(hue + 44, 80, 45), 0.38, 0.62, 1.00, 0.55 * 0.66, 0.70 * 0.66)
            glow(hsl(hue - 34, 70, 42), 0.28, 0.08, 0.00, 0.40 * 0.70, 0.55 * 0.70)
            context.fill(all, with: .linearGradient(Gradient(stops: [.init(color: dark.opacity(0.8), location: 0), .init(color: dark.opacity(0.3), location: 0.55),
                                                                     .init(color: dark.opacity(0), location: 1)]),
                                                    startPoint: .zero, endPoint: CGPoint(x: size.width, y: 0)))
            context.fill(all, with: .linearGradient(Gradient(stops: [.init(color: dark.opacity(0), location: 0.54), .init(color: dark.opacity(0.92), location: 1)]),
                                                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        }
    }
}

private struct TileView: View {
    let tile: TileItem
    let g: WholescreenCore.Grid
    @Environment(\.em) private var em

    var body: some View {
        let lit = tile.on
        let h = Double(tile.hue)
        let edge: Color = tile.moving ? gold : tile.muted ? white(0.45) : .white
        let radius = 0.22 * g.tile
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        VStack(spacing: 0) {
            ZStack {
                if lit {
                    shape.fill(LinearGradient(colors: [hsl(h, 82, 56), hsl(h + 36, 76, 36)], startPoint: .top, endPoint: .bottom))
                    shape.strokeBorder(edge, lineWidth: 0.17 * em)
                } else {
                    shape.fill(hsl(h, 42, 30, 0.5))
                }
                GlyphView(glyph: tile.glyph, size: 0.58 * g.tile)
                if tile.dot {
                    Circle().fill(white(0.85)).frame(width: 0.34 * em, height: 0.34 * em)
                        .padding(.bottom, 0.3 * em).frame(maxHeight: .infinity, alignment: .bottom)
                }
                if tile.star {
                    Image(systemName: "star.fill").font(.system(size: 0.8 * em)).foregroundStyle(gold)
                        .padding(0.45 * em).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
            }
            .frame(width: g.tile, height: g.tile)
            .scaleEffect(tile.moving ? 1.14 : lit ? 1.08 : 1)
            // (Two lines: "Visual Studio Code" is not "Visual Studi…".)
            Text(tile.name)
                .font(.system(size: 0.82 * em, weight: lit ? .semibold : .regular))
                .foregroundStyle(lit ? Color.white : white(0.66))
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .padding(.top, 0.6 * em)
                .frame(width: g.cell - 0.3 * em)
        }
        .frame(width: g.cell, height: g.rowH, alignment: .top)
        .opacity(lit ? 1 : 0.87)
        .contentShape(Rectangle())
    }
}

private struct ActionRow: View {
    let items: [ActionItem]
    @Environment(\.em) private var em
    @EnvironmentObject private var store: Store

    var body: some View {
        HStack(spacing: 0.7 * em) {
            ForEach(items) { item in
                HStack(spacing: 0.65 * em) {
                    Kbd(key: item.key, dark: item.main)
                    Text(item.label).font(.system(size: em, weight: .medium)).lineLimit(1)
                }
                .foregroundStyle(item.main ? ink : paper)
                .padding(.vertical, 0.65 * em)
                .padding(.leading, 0.9 * em)
                .padding(.trailing, 1.3 * em)
                .background(Capsule().fill(item.main ? Color.white : white(0.13)))
                .onTapGesture { store.click(.action(item.id)) }
            }
        }
    }
}

private struct HomeView: View {
    let home: HomeScene
    let m: Metrics
    @Environment(\.em) private var em
    @Environment(\.pace) private var pace
    @EnvironmentObject private var store: Store
    @SwiftUI.State private var hue: Double? = nil

    private var panelX: Double { m.W - m.padX - m.panelW }
    // A tile sits in the middle of its cell. This puts the first tile, not the first
    // cell, under the left edge of the tabs.
    private var inset: Double { ((home.grid.cell - home.grid.tile) / 2).rounded() }

    var body: some View {
        ZStack(alignment: .topLeading) {
            Art(hue: hue ?? Double(home.hue))
            glyph
            edges
            tiles
            bar
            hero
            shelf
        }
        .frame(width: m.W, height: m.H, alignment: .topLeading)
        .background(rgb(5, 7, 11))
        .clipped()
        .onAppear { hue = Double(home.hue) }
        .onChange(of: home.hue) { _, to in
            // Glide from the hue on screen to the selected tile's, the short way round.
            let from = hue ?? Double(to)
            let delta = (Double(to) - from + 540).truncatingRemainder(dividingBy: 360) - 180
            withAnimation(ease(0.7, pace)) { hue = from + delta }
        }
    }

    /// The selected tile's icon again, very large and very faint, behind its description.
    /// It is the only thing here that fades from one selection to the next: the words
    /// beside it change at once, or the old ones would show through the new.
    private var glyph: some View {
        let size = 0.42 * m.H
        return ZStack(alignment: .topLeading) {
            if let glyph = home.glyph {
                GlyphView(glyph: glyph, size: size)
                    .opacity(0.09)
                    .offset(x: m.W - 0.05 * m.W - size, y: 0.5 * m.H - size / 2)
                    .id(home.glyphKey)
                    .transition(.opacity.combined(with: .offset(x: 2 * em)))
            }
        }
        .frame(width: m.W, height: m.H, alignment: .topLeading)
        .animation(ease(0.5, pace), value: home.glyphKey)
    }

    private func tab(_ tab: TabItem) -> some View {
        let size = 1.25 * em
        return VStack(spacing: 0.3 * size) {
            HStack(spacing: 0.5 * size) {
                Text(tab.name)
                if tab.count > 0 {
                    Text("\(tab.count)")
                        .font(.system(size: 0.62 * size))
                        .padding(.horizontal, 0.6 * 0.62 * size)
                        .padding(.vertical, 0.1 * 0.62 * size)
                        .background(Capsule().fill(white(0.2)))
                }
            }
            Rectangle().fill(tab.on ? Color.white : Color.clear).frame(height: 2)
        }
        .fixedSize()
        .foregroundStyle(tab.on ? Color.white : white(0.45))
        .contentShape(Rectangle())
        .onTapGesture { store.click(.tab(tab.id)) }
    }

    /// Along the top and the bottom: the pages and the clock, and the keys.
    private var edges: some View {
        VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 2 * 1.25 * em) {
                ForEach(home.tabs) { tab($0) }
                Spacer(minLength: 0)
                Text(home.clock).foregroundStyle(white(0.85))
            }
            .font(.system(size: 1.25 * em))
            .padding(.top, 2.6 * em)
            Spacer(minLength: 0)
            Legend(items: home.legend).padding(.top, 0.9 * em).padding(.bottom, 1.6 * em)
        }
        .padding(.horizontal, m.padX)
        .frame(width: m.W, height: m.H)
    }

    /// Between them, on the left, the apps. The grid is laid out by hand, so that tiles
    /// glide when one is moved and rows slide when there are more than fit.
    private var tiles: some View {
        let g = home.grid
        let width = Double(g.cols) * g.cell + 2 * m.bleed
        let height = Double(g.rows) * g.rowH + m.bleed
        return ZStack(alignment: .topLeading) {
            ForEach(home.tiles) { tile in
                TileView(tile: tile, g: g)
                    .offset(x: m.bleed + Double(tile.index % g.cols) * g.cell, y: m.bleed + Double(tile.index / g.cols - home.firstRow) * g.rowH)
                    .onTapGesture { store.click(.tile(tile.id)) }
            }
        }
        .frame(width: width, height: height, alignment: .topLeading)
        .clipped()
        .offset(x: m.padX - inset - m.bleed, y: m.gridTop - m.bleed)
        .animation(ease(0.18, pace), value: home.tiles)
        .animation(ease(0.2, pace), value: home.firstRow)
    }

    @ViewBuilder private var bar: some View {
        let g = home.grid
        if home.totalRows > g.rows {
            ScrollBar(first: home.firstRow, shown: g.rows, total: home.totalRows, height: Double(g.rows) * g.rowH - (3 * em).rounded())
                .offset(x: m.padX - inset + Double(g.cols) * g.cell + (0.9 * em).rounded(), y: m.gridTop)
        }
    }

    /// On the right, what is selected: its name, what it is doing and what can be done
    /// with it.
    private var hero: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(home.title).font(.system(size: 2.8 * em, weight: .light)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
            if !home.status.isEmpty {
                Text(home.status).font(.system(size: 1.1 * em)).foregroundStyle(white(0.72)).padding(.top, 0.5 * em)
            }
            if !home.actions.isEmpty { ActionRow(items: home.actions).padding(.top, 1.5 * em) }
            if !home.extras.isEmpty { ActionRow(items: home.extras).padding(.top, 0.7 * em) }
        }
        .frame(width: m.panelW, alignment: .leading)
        .offset(x: panelX, y: m.gridTop)
        .transaction { $0.animation = nil }
    }

    /// And along the bottom its open windows. The cards run off the right edge of the
    /// screen, and slide under the left edge of this box when the selection moves along
    /// them.
    private var shelf: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(home.shelfLabel).font(.system(size: 0.74 * em, weight: .semibold)).foregroundStyle(white(0.5)).padding(.leading, m.bleed)
            HStack(spacing: (1.1 * em).rounded()) {
                ForEach(home.cards) { card in
                    CardView(card: card, m: m).onTapGesture { store.click(.homeCard(card.id)) }
                }
            }
            .padding(.leading, m.bleed)
            .padding(.top, 1.9 * em)
            .offset(x: -shelfShift)
            .animation(ease(0.2, pace), value: home.cards)
        }
        .frame(width: m.panelW + m.bleed + m.padX, height: m.shelfH, alignment: .topLeading)
        .clipped()
        .offset(x: panelX - m.bleed, y: m.gridTop + m.areaH - m.shelfH)
    }

    /// How far along the shelf has to slide to bring the selected card into view.
    private var shelfShift: Double {
        guard let index = home.cards.firstIndex(where: { $0.on }) else { return 0 }
        let step = m.cardW + (1.1 * em).rounded()
        let total = m.bleed * 2 + Double(home.cards.count) * step
        let centre = m.bleed + Double(index) * step + m.cardW / 2
        return max(0, min(centre - m.panelW / 2, total - m.panelW)).rounded()
    }
}

// ----- control center -----

private struct DockItemView: View {
    let item: DockItem
    @Environment(\.em) private var em
    @Environment(\.pace) private var pace

    var body: some View {
        VStack(spacing: 0.4 * em) {
            ZStack(alignment: .topTrailing) {
                Image(systemName: item.icon)
                    .font(.system(size: 1.35 * em, weight: .medium))
                    .foregroundStyle(item.on ? ink : paper.opacity(0.85))
                    .frame(width: 3.4 * em, height: 3.4 * em)
                    .background(Circle().fill(item.on ? Color.white : white(0.11)))
                if item.badge > 0 {
                    Text("\(item.badge)")
                        .font(.system(size: 0.64 * em, weight: .bold))
                        .foregroundStyle(rgb(26, 19, 0))
                        .padding(.horizontal, 0.55 * 0.64 * em)
                        .padding(.vertical, 0.1 * 0.64 * em)
                        .background(Capsule().fill(gold))
                }
            }
            .scaleEffect(item.on ? 1.14 : 1)
            Text(item.label).font(.system(size: 0.74 * em)).lineLimit(1)
            Kbd(key: item.hotkey, small: true)
        }
        .frame(width: 6.6 * em)
        .foregroundStyle(item.on ? Color.white : white(0.6))
        .contentShape(Rectangle())
        .animation(ease(0.15, pace), value: item.on)
    }
}

private struct CenterView: View {
    let center: CenterScene
    let m: Metrics
    @Environment(\.em) private var em
    @Environment(\.pace) private var pace
    @EnvironmentObject private var store: Store

    var body: some View {
        ZStack(alignment: .topLeading) {
            // The scrim: nearly opaque at the bottom, where the cards are, and lighter
            // above them.
            LinearGradient(colors: [rgb(3, 4, 8, 0.76), rgb(3, 4, 8, 0.97)], startPoint: .top, endPoint: .bottom)
                .onTapGesture { store.click(.scrim) }
            VStack(spacing: 0) {
                head
                naming
                search
                Spacer(minLength: 0)
                dock
                Legend(items: center.legend)
                    .padding(.horizontal, m.padX)
                    .padding(.top, 0.9 * em)
                    .frame(height: m.legendH, alignment: .top)
            }
            .frame(width: m.W, height: m.H)
            cards
        }
        .frame(width: m.W, height: m.H, alignment: .topLeading)
    }

    private var head: some View {
        HStack(alignment: .top, spacing: 3 * em) {
            Text(center.status)
                .font(.system(size: 1.1 * em))
                .foregroundStyle(center.tone.isEmpty ? white(0.78) : amber)
                .frame(maxWidth: min(40 * em, 0.6 * m.W), alignment: .leading)
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 0) {
                Text(center.time).font(.system(size: 2.2 * em, weight: .light))
                Text(center.date).foregroundStyle(white(0.65))
            }
        }
        .padding(.top, 2.4 * em)
        .padding(.horizontal, m.padX)
        .frame(height: m.headH, alignment: .top)
    }

    /// Naming a group, under the status line.
    @ViewBuilder private var naming: some View {
        if let name = center.naming {
            let size = 1.15 * em
            HStack(spacing: 0.9 * size) {
                Text("Group name").font(.system(size: size)).foregroundStyle(amber)
                FieldView(text: name, placeholder: "", size: size, weight: .regular, selectAll: true, onChange: store.setName)
                    .frame(width: 17 * em)
                    .padding(.horizontal, 0.7 * size)
                    .padding(.vertical, 0.35 * size)
                    .background(RoundedRectangle(cornerRadius: 0.5 * size).fill(white(0.1)))
                    .overlay(RoundedRectangle(cornerRadius: 0.5 * size).strokeBorder(gold, lineWidth: 2))
            }
            .padding(.leading, m.padX)
            .padding(.top, 0.4 * em)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func row(_ result: ResultItem) -> some View {
        HStack(spacing: 0.9 * em) {
            GlyphView(glyph: result.glyph, size: 1.5 * em).foregroundStyle(white(0.8))
            Text(result.label).font(.system(size: 1.08 * em, weight: .medium)).lineLimit(1)
            Spacer(minLength: 0.9 * em)
            Text(result.hint).font(.system(size: 0.82 * em)).foregroundStyle(white(0.5)).lineLimit(1)
        }
        .padding(.horizontal, 0.8 * em)
        .padding(.vertical, 0.6 * em)
        .background(RoundedRectangle(cornerRadius: 0.7 * em).fill(result.on ? white(0.15) : Color.clear))
        .contentShape(Rectangle())
        .onTapGesture { store.click(.result(result.id)) }
    }

    /// The search, the address field, or the question for Claude.
    @ViewBuilder private var search: some View {
        if center.searching {
            VStack(spacing: 0) {
                FieldView(text: center.query, placeholder: center.hint, size: 1.9 * em, onChange: store.setQuery)
                    .padding(.vertical, 0.3 * 1.9 * em)
                Rectangle().fill(white(0.35)).frame(height: 1)
                VStack(spacing: 0.15 * em) {
                    ForEach(center.results) { row($0) }
                }
                .padding(.top, em)
            }
            .frame(width: min(44 * em, 0.88 * m.W))
            .padding(.top, 0.07 * m.H)
        }
    }

    private var dock: some View {
        HStack(spacing: 0.3 * em) {
            ForEach(center.dock) { item in
                DockItemView(item: item).onTapGesture { store.click(.dock(item.id)) }
            }
        }
        .frame(height: m.dockH, alignment: .bottom)
    }

    /// The open windows: a grid between the status line and the dock, in a layer of its
    /// own over that column. It is laid out by hand, so that the cards glide to their
    /// new places when a window comes or goes.
    @ViewBuilder private var cards: some View {
        let layout = center.layout
        if center.showCards && !center.cards.isEmpty {
            ZStack(alignment: .topLeading) {
                ForEach(Array(center.cards.enumerated()), id: \.element.id) { i, card in
                    let at = layout.origin(i)
                    CardView(card: card, m: m)
                        .offset(x: at.x, y: at.y)
                        .onTapGesture { store.click(.centerCard(card.id)) }
                }
            }
            .frame(width: m.W, height: m.H, alignment: .topLeading)
            // (Only what a slide has moved out of the rows on screen is cut off.)
            .mask(alignment: .topLeading) {
                Rectangle().frame(width: m.W, height: layout.blockH + layout.lift + em).offset(y: layout.y0 - layout.lift)
            }
            .animation(ease(0.18, pace), value: center.cards)
            .animation(ease(0.2, pace), value: layout)

            if layout.rows > layout.fit {
                ScrollBar(first: layout.first, shown: layout.fit, total: layout.rows, height: layout.blockH)
                    .offset(x: layout.x0 + layout.blockW + (0.9 * em).rounded(), y: layout.y0)
            }
        }
    }
}

// ----- scratchpad, and Claude's answers -----

/// The sheet both are written on.
private struct Sheet<Content: View>: View {
    let width: Double
    @ViewBuilder let content: Content
    @Environment(\.em) private var em

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: em, style: .continuous)
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.top, 1.3 * em)
            .padding(.horizontal, 1.6 * em)
            .padding(.bottom, 1.1 * em)
            .frame(width: width, alignment: .leading)
            .background(shape.fill(rgb(24, 22, 16, 0.97)))
            .overlay(alignment: .leading) { Rectangle().fill(gold).frame(width: 0.3 * em) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(rgb(255, 220, 120, 0.28), lineWidth: 1))
            // A click on the sheet is not a click on the scrim behind it.
            .onTapGesture {}
    }
}

private struct ScratchView: View {
    let scratch: ScratchScene
    let m: Metrics
    @Environment(\.em) private var em
    @EnvironmentObject private var store: Store

    var body: some View {
        ZStack(alignment: .top) {
            // Lighter than the control center's scrim: the thing that prompted the
            // thought is usually still on screen and should stay readable.
            Color.black.opacity(0.45).onTapGesture { store.click(.scrim) }
            Sheet(width: min(42 * em, 0.9 * m.W)) {
                Text(scratch.heading)
                    .font(.system(size: 0.82 * em, weight: scratch.headingIsWindow ? .bold : .regular))
                    .foregroundStyle(rgb(255, 233, 170, 0.72))
                    .lineLimit(1)
                    .padding(.bottom, 0.45 * 0.82 * em)
                FieldView(text: scratch.text, placeholder: "Jot a thought", size: 1.55 * em, color: NSColor(srgbRed: 1, green: 248 / 255, blue: 230 / 255, alpha: 1),
                          caret: NSColor(srgbRed: 1, green: 211 / 255, blue: 77 / 255, alpha: 1), multiline: true, focused: scratch.typing, onChange: store.setScratchText)
                if let list = scratch.list {
                    Rectangle().fill(white(0.1)).frame(height: 1).padding(.top, em)
                    if list.isEmpty {
                        Text("No thoughts").font(.system(size: 0.95 * em)).foregroundStyle(white(0.5)).padding(.top, 0.7 * em)
                    } else {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(list) { thought in ThoughtRow(thought: thought).onTapGesture { store.click(.thought(thought.id)) } }
                        }
                        .padding(.top, 0.7 * em)
                    }
                }
                Legend(items: scratch.legend, left: true).padding(.top, em)
            }
            .padding(.top, 0.15 * m.H)
        }
        .frame(width: m.W, height: m.H)
    }
}

private struct ThoughtRow: View {
    let thought: ThoughtItem
    @Environment(\.em) private var em

    var body: some View {
        HStack(alignment: .top, spacing: 0.8 * em) {
            ZStack {
                RoundedRectangle(cornerRadius: 0.3 * em).fill(thought.done ? gold : .clear)
                RoundedRectangle(cornerRadius: 0.3 * em).strokeBorder(thought.done ? gold : rgb(255, 233, 170, 0.6), lineWidth: 1)
                if thought.done { Image(systemName: "checkmark").font(.system(size: 0.7 * em, weight: .bold)).foregroundStyle(rgb(26, 19, 0)) }
            }
            .frame(width: 1.15 * em, height: 1.15 * em)
            .padding(.top, 0.18 * em)
            VStack(alignment: .leading, spacing: 0.1 * em) {
                Text(thought.text).foregroundStyle(thought.done ? cream.opacity(0.45) : cream).strikethrough(thought.done)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
                Text(thought.meta).font(.system(size: 0.78 * em)).foregroundStyle(white(0.5)).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 0.7 * em)
        .padding(.vertical, 0.6 * em)
        .background(RoundedRectangle(cornerRadius: 0.6 * em).fill(thought.on ? gold.opacity(0.16) : .clear))
        .overlay(RoundedRectangle(cornerRadius: 0.6 * em).strokeBorder(thought.on ? gold.opacity(0.5) : .clear, lineWidth: 1))
        .contentShape(Rectangle())
    }
}

/// Claude's answer: a sheet over the window that was asked about, which stays readable
/// around it.
private struct AskView: View {
    let ask: AskScene
    let m: Metrics
    @Environment(\.em) private var em
    @EnvironmentObject private var store: Store
    @SwiftUI.State private var position = ScrollPosition(edge: .top)
    @SwiftUI.State private var at = Place()

    private struct Place: Equatable {
        var offset = 0.0
        var content = 0.0
        var visible = 0.0
    }

    var body: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.45).onTapGesture { store.click(.scrim) }
            Sheet(width: min(50 * em, 0.9 * m.W)) {
                Text(ask.question)
                    .font(.system(size: 0.82 * em))
                    .foregroundStyle(rgb(255, 233, 170, 0.72))
                    .lineLimit(3)
                    .padding(.bottom, 0.45 * 0.82 * em)
                // As tall as the answer, up to most of the screen; a longer one scrolls.
                ScrollView {
                    Text(ask.answer)
                        .font(.system(size: 1.12 * em))
                        .lineSpacing(0.25 * em)
                        .foregroundStyle(ask.note ? amber : cream)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 0.5 * em)
                }
                .scrollPosition($position)
                .onScrollGeometryChange(for: Place.self) { geometry in
                    Place(offset: geometry.contentOffset.y, content: geometry.contentSize.height, visible: geometry.containerSize.height)
                } action: { _, now in
                    at = now
                }
                .frame(maxHeight: 0.62 * m.H)
                .fixedSize(horizontal: false, vertical: true)
                Legend(items: ask.legend, left: true).padding(.top, em)
            }
            .padding(.top, 0.1 * m.H)
        }
        .frame(width: m.W, height: m.H)
        .onReceive(store.askScroll) { move in
            let most = max(0, at.content - at.visible)
            var to = at.offset
            switch move {
            case let .line(n): to += Double(n) * 3 * em
            case let .page(n): to += Double(n) * 0.85 * at.visible
            case .top: to = 0
            case .bottom: to = most
            }
            position.scrollTo(y: max(0, min(most, to)))
        }
    }
}
