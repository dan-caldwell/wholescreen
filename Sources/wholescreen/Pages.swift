import Foundation
import WholescreenCore

// What a browser's window is showing: its address, and the text of the page.
//
// A browser on the Mac will say what address each of its windows is on if it is asked by
// Apple event (the first time, macOS asks whether this app may control the browser).
// That works for Safari and for Chrome and the browsers built on it. Firefox does not
// answer, so a thought jotted there keeps its window and not its page.

final class Pages {
    private static let chromium = ["com.google.chrome", "org.chromium.chromium", "com.brave.browser", "com.microsoft.edgemac", "com.vivaldi.vivaldi",
                                   "com.operasoftware.opera", "company.thebrowser.browser"]
    private static let firefox = ["org.mozilla.firefox", "org.mozilla.nightly", "io.gitlab.librewolf-community.librewolf", "net.waterfox.waterfox", "app.zen-browser.zen"]

    private static func isChromium(_ id: String) -> Bool {
        chromium.contains { id == $0 || id.hasPrefix($0 + ".") }
    }

    /// Browsers that open an address in a window of its own when started with --new-window.
    static func takesNewWindowFlag(_ id: String) -> Bool {
        isChromium(id) || firefox.contains { id == $0 || id.hasPrefix($0) }
    }

    /// Runs an AppleScript; set by whoever owns this to the way it runs them.
    var osascript: (String, @escaping (String?) -> Void) -> Void = { _, done in done(nil) }

    /// A script that lists what every window of a browser is showing, one line each: the
    /// address, a tab, the page's title. Nil for a browser that cannot be asked.
    ///
    /// The tab and the line feed are made before the browser is spoken to. Inside the
    /// `tell`, the word `tab` is the browser's own (a tab of a window), and joined to
    /// text it is the three letters t, a, b.
    static func script(for appID: String) -> String? {
        // It goes into the script as it is, so it has to be what an identifier is made of.
        guard !appID.isEmpty, appID.unicodeScalars.allSatisfy({ ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || $0 == "." || $0 == "-" }) else { return nil }
        let id = appID.lowercased()
        let page: String
        if id == "com.apple.safari" || id == "com.apple.safaritechnologypreview" {
            page = "(URL of current tab of w) & sep & (name of current tab of w)"
        } else if isChromium(id) {
            page = "(URL of active tab of w) & sep & (title of active tab of w)"
        } else {
            return nil
        }
        return """
        set sep to character id 9
        set nl to character id 10
        set out to ""
        tell application id "\(appID)"
            repeat with w in windows
                try
                    set out to out & \(page) & nl
                end try
            end repeat
        end tell
        return out
        """
    }

    /// The address on the line of that script's output whose title is this page's.
    static func pick(_ output: String, title: String) -> String? {
        let pages = output.split(separator: "\n").compactMap { line -> (uri: String, title: String)? in
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            return parts.count == 2 ? (String(parts[0]), String(parts[1])) : nil
        }
        return pages.first { samePage($0.title, title) }?.uri
    }

    /// The address of the page with this title in one of the browser's windows. Every
    /// window's page is asked for and the title picks one, since nothing else ties a
    /// window as this app knows it to a window as the browser's scripting does.
    func address(appID: String, title: String, done: @escaping (String?) -> Void) {
        guard let script = Self.script(for: appID) else {
            done(nil)
            return
        }
        osascript(script) { out in done(Self.pick(out ?? "", title: title)) }
    }

    // ----- the text of a page -----

    private static let agent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
    private static let mostBytes = 4 << 20
    private static let mostCharacters = 400_000

    /// Whether an address may be asked for again from here. Not one that looks as if it
    /// carries something meant to be used once or kept secret (a sign-in link, a password
    /// reset, a signed download): asking for it again could use it up, or do what it does
    /// a second time.
    static func mayAskAgain(_ url: URL) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.user == nil, url.password == nil else { return false }
        // The words of a name or a path: "X-Amz-Signature" is x, amz, signature.
        func words(_ text: String) -> [String] {
            text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        }
        let names = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name) ?? []
        for name in names {
            if words(name).contains(where: secretNames.contains) { return false }
            if ["token", "signature", "secret", "password"].contains(where: name.lowercased().contains) { return false }
        }
        return !words(url.path).contains(where: secretPaths.contains)
    }

    private static let secretNames: Set<String> = ["token", "code", "key", "apikey", "sig", "signature", "auth", "authorization", "session", "sessionid", "sid",
                                                   "pass", "password", "secret", "nonce", "otp", "ticket", "magic", "state", "expires", "hash", "hmac", "jwt"]
    private static let secretPaths: Set<String> = ["reset", "verify", "verification", "confirm", "confirmation", "magic", "unsubscribe", "login", "signin",
                                                   "sso", "oauth", "callback", "token", "invite", "activate", "activation", "password"]

    /// The text of the web page at an address, if it is the page with this title.
    ///
    /// For asking Claude about a page: a picture of the window only has the screenful
    /// that is showing. So the page is asked for again from here. That is without the
    /// browser's cookies, which means that a page behind a login or a paywall comes back
    /// as something else, or as less. Hence the title: the text is only handed over when
    /// the page that came back has the title the window has (give or take a count in
    /// brackets), and the caller makes do without it otherwise.
    ///
    /// Nothing but that one request leaves this machine from here.
    func text(uri: String, title: String, done: @escaping (String?) -> Void) {
        guard let url = URL(string: uri), Self.mayAskAgain(url) else {
            done(nil)
            return
        }
        var request = URLRequest(url: url, timeoutInterval: 6)
        request.setValue(Self.agent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml", forHTTPHeaderField: "Accept")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        session.dataTask(with: request) { data, response, _ in
            var found: String?
            if let data, let http = response as? HTTPURLResponse, let kind = http.mimeType, ["text/html", "application/xhtml+xml"].contains(kind) {
                let bytes = data.prefix(Self.mostBytes)
                var encoding = String.Encoding.utf8
                if let name = http.textEncodingName {
                    let known = CFStringConvertIANACharSetNameToEncoding(name as CFString)
                    if known != kCFStringEncodingInvalidId { encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(known)) }
                }
                let html = String(data: bytes, encoding: encoding) ?? String(decoding: bytes, as: UTF8.self)
                let page = Self.read(html)
                if samePage(page.title, title) { found = page.text }
            }
            DispatchQueue.main.async { done(found.flatMap { $0.isEmpty ? nil : $0 }) }
        }.resume()
    }

    // What is not the page's own writing, and what starts a new line.
    private static let skipped: Set<String> = ["script", "style", "noscript", "template", "svg", "nav", "header", "footer", "aside", "form", "button", "select", "iframe"]
    private static let blocks: Set<String> = ["p", "div", "br", "li", "tr", "h1", "h2", "h3", "h4", "h5", "h6", "section", "article", "blockquote", "pre", "ul", "ol",
                                               "table", "figcaption", "dt", "dd"]
    private static let entities: [String: String] = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "mdash": "—", "ndash": "–", "hellip": "…",
                                                     "rsquo": "’", "lsquo": "‘", "rdquo": "”", "ldquo": "“", "copy": "©"]

    private static let lineBreak = "\u{1E}"

    /// The title and the text of a page of HTML. It is not a browser: it knows where
    /// tags begin and end, which of them hold nothing a reader would see, and which of
    /// them start a new line, and that is enough for prose.
    static func read(_ html: String) -> (title: String, text: String) {
        var title = "", text = ""
        var skipping = 0, inTitle = false
        let scalars = Array(html.unicodeScalars)
        var i = 0
        let count = scalars.count

        func emit(_ piece: String) {
            if inTitle { title += piece } else if skipping == 0 { text += piece }
        }

        func decode(_ raw: String) -> String {
            guard raw.contains("&") else { return raw }
            var out = ""
            var rest = Substring(raw)
            while let amp = rest.firstIndex(of: "&") {
                out += rest[..<amp]
                let after = rest[rest.index(after: amp)...]
                if let semi = after.firstIndex(of: ";"), after.distance(from: after.startIndex, to: semi) <= 10 {
                    let name = String(after[..<semi])
                    var value: String?
                    if name.hasPrefix("#x") || name.hasPrefix("#X") {
                        value = UInt32(name.dropFirst(2), radix: 16).flatMap(Unicode.Scalar.init).map { String($0) }
                    } else if name.hasPrefix("#") {
                        value = UInt32(name.dropFirst()).flatMap(Unicode.Scalar.init).map { String($0) }
                    } else {
                        value = entities[name]
                    }
                    if let value {
                        out += value
                        rest = after[after.index(after: semi)...]
                        continue
                    }
                }
                out += "&"
                rest = after
            }
            return out + rest
        }

        while i < count {
            guard scalars[i] == "<" else {
                var j = i
                while j < count && scalars[j] != "<" { j += 1 }
                var piece = String.UnicodeScalarView()
                piece.append(contentsOf: scalars[i..<j])
                emit(decode(String(piece)))
                i = j
                continue
            }
            // A comment runs to its own end, whatever is in it.
            if i + 3 < count, scalars[i + 1] == "!", scalars[i + 2] == "-", scalars[i + 3] == "-" {
                var j = i + 4
                while j + 2 < count && !(scalars[j] == "-" && scalars[j + 1] == "-" && scalars[j + 2] == ">") { j += 1 }
                i = min(count, j + 3)
                continue
            }
            var j = i + 1
            var quote: Unicode.Scalar?
            while j < count {
                let c = scalars[j]
                if let q = quote { if c == q { quote = nil } } else if c == "\"" || c == "'" { quote = c } else if c == ">" { break }
                j += 1
            }
            var inside = String.UnicodeScalarView()
            inside.append(contentsOf: scalars[(i + 1)..<min(j, count)])
            i = min(count, j + 1)
            var tag = String(inside)
            let closing = tag.hasPrefix("/")
            if closing { tag.removeFirst() }
            let name = String(tag.prefix { $0.isLetter || $0.isNumber }).lowercased()
            if name.isEmpty { continue }
            if name == "title" {
                inTitle = !closing
            } else if skipped.contains(name) {
                if closing { skipping = max(0, skipping - 1) } else if !tag.hasSuffix("/") { skipping += 1 }
                // What a script or a style holds is not HTML, and may have a < in it.
                if !closing && (name == "script" || name == "style") {
                    let end = Array("</\(name)".unicodeScalars)
                    var k = i
                    search: while k + end.count <= count {
                        for (n, want) in end.enumerated() where String(scalars[k + n]).lowercased() != String(want) {
                            k += 1
                            continue search
                        }
                        break
                    }
                    i = min(k, count)
                }
            } else if blocks.contains(name) {
                emit(lineBreak)
            }
        }

        // (A new line in the page's source is only a space to a reader; it is the tags
        // above that start one.)
        let lines = text.split(separator: Character(lineBreak)).map { $0.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }.filter { !$0.isEmpty }
        var body = lines.joined(separator: "\n")
        if body.count > mostCharacters {
            // Said, so that an answer is not given as if it were about the whole of it.
            body = String(body.prefix(mostCharacters)) + "\n[The page goes on; this is only its beginning.]"
        }
        return (title.split(whereSeparator: { $0.isWhitespace }).joined(separator: " "), body)
    }
}
