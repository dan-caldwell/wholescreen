import Foundation

// Small things the model and the layers both use.

func clampIndex(_ v: Int, _ n: Int) -> Int {
    max(0, min(n - 1, v))
}

public func plural(_ n: Int, _ word: String) -> String {
    "\(n) \(word)\(n == 1 ? "" : "s")"
}

/// How long ago `t` was, in words. Both are milliseconds since the epoch.
public func ago(_ t: Double, _ now: Double) -> String {
    let min = Int((max(0, now - t) / 60000).rounded())
    if min < 2 { return "just now" }
    if min < 60 { return "\(min) min ago" }
    let hr = Int((Double(min) / 60).rounded())
    if hr < 24 { return "\(hr) h ago" }
    return "\(Int((Double(hr) / 24).rounded())) d ago"
}

/// CSS hsl() as red, green and blue between 0 and 1. `s` and `l` are percentages.
public func hslRGB(_ h: Double, _ s: Double, _ l: Double) -> (r: Double, g: Double, b: Double) {
    let hue = (h.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
    let sat = s / 100, light = l / 100
    func f(_ n: Double) -> Double {
        let k = (n + hue / 30).truncatingRemainder(dividingBy: 12)
        return light - sat * min(light, 1 - light) * max(-1, min(k - 3, min(9 - k, 1)))
    }
    return (f(0), f(8), f(4))
}

/// A hue for something that has no colour of its own to go by.
public func hashHue(_ text: String) -> Int {
    var h: UInt32 = 0
    for unit in text.utf16 { h = h &* 31 &+ UInt32(unit) }
    return Int(h % 360)
}

func regex(_ pattern: String, _ options: NSRegularExpression.Options = []) -> NSRegularExpression {
    // Every pattern here is a literal in this file's neighbours.
    try! NSRegularExpression(pattern: pattern, options: options)
}

extension NSRegularExpression {
    func matches(_ text: String) -> Bool {
        firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    func replacing(_ text: String, with template: String) -> String {
        stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}

// What a browser puts after a page's title to make its window's.
let browserSuffix = regex(" [-—–] (Google Chrome|Chromium|Brave|Microsoft Edge|Vivaldi|Arc|Opera|Firefox|Mozilla Firefox)\\b.*$")
// A window that keeps no history says so at the end of its title.
let privateWindow = regex("(\\((Incognito|InPrivate|Private)[^)]*\\)|[-—–] Private( Browsing)?)\\s*$", [.caseInsensitive])
private let bracketCount = regex("\\(\\d[\\d,. ]*\\+?\\)")
private let whitespace = regex("\\s+")

public func pageTitle(_ title: String) -> String {
    browserSuffix.replacing(title, with: "")
}

func plainTitle(_ title: String) -> String {
    let bare = bracketCount.replacing(pageTitle(title), with: " ")
    return whitespace.replacing(bare, with: " ").trimmingCharacters(in: .whitespaces).lowercased()
}

/// Whether two window titles are the same page. A count in brackets comes and goes
/// without the page changing: "Inbox (3)" is still the inbox at "Inbox (4)".
public func samePage(_ a: String, _ b: String) -> Bool {
    plainTitle(a) == plainTitle(b)
}

/// Something that was asked to happen later and can be called off.
public final class Cancel {
    public private(set) var cancelled = false
    public init() {}
    public func cancel() { cancelled = true }
}
