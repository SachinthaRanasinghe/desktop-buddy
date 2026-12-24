import Foundation

/// What the page says about an element Bimo wants to click or type into (gathered in the page by script).
struct ElementInfo: Equatable {
    var tag: String
    var type: String
    var role: String
    var label: String
    var href: String?
    var inForm: Bool
    var formIsSearch: Bool
    var formHasPassword: Bool
    var isSubmit: Bool
    var isPassword: Bool
    var autocomplete: String
    var name: String
    var editable: Bool

    init(_ value: JSONValue) {
        tag = value["tag"]?.stringValue ?? ""
        type = value["type"]?.stringValue ?? ""
        role = value["role"]?.stringValue ?? ""
        label = value["label"]?.stringValue ?? ""
        href = value["href"]?.stringValue
        inForm = value["inForm"]?.boolValue ?? false
        formIsSearch = value["formIsSearch"]?.boolValue ?? false
        formHasPassword = value["formHasPassword"]?.boolValue ?? false
        isSubmit = value["isSubmit"]?.boolValue ?? false
        isPassword = value["isPassword"]?.boolValue ?? false
        autocomplete = value["autocomplete"]?.stringValue ?? ""
        name = value["name"]?.stringValue ?? ""
        editable = value["editable"]?.boolValue ?? false
    }

    init(tag: String, type: String = "", role: String = "", label: String = "", href: String? = nil, inForm: Bool = false,
         formIsSearch: Bool = false, formHasPassword: Bool = false, isSubmit: Bool = false, isPassword: Bool = false,
         autocomplete: String = "", name: String = "", editable: Bool = false) {
        self.tag = tag; self.type = type; self.role = role; self.label = label; self.href = href; self.inForm = inForm
        self.formIsSearch = formIsSearch; self.formHasPassword = formHasPassword; self.isSubmit = isSubmit
        self.isPassword = isPassword; self.autocomplete = autocomplete; self.name = name; self.editable = editable
    }

    var isLink: Bool { tag == "a" && href != nil }
    var isSearchField: Bool {
        formIsSearch || type == "search" || role == "searchbox" || role == "combobox" && label.lowercased().contains("search")
            || ["q", "query", "search", "keywords", "k", "s", "term", "search_query"].contains(name.lowercased())
            || label.lowercased().contains("search")
    }
}

/// Rules for the web, applied in code before anything reaches the permission gate.
enum WebPolicy {
    /// Sites where Bimo only reads (the user's accounts there must not be put at risk).
    static let readOnlySites = ["linkedin.com"]

    /// Words on buttons and links that mean "this reaches someone or commits to something".
    static let consequentialWords = [
        "submit", "send", "apply", "easy apply", "buy", "purchase", "pay", "order", "checkout", "check out", "place order",
        "post", "publish", "share", "tweet", "reply", "comment", "sign up", "signup", "register", "subscribe", "donate",
        "book now", "reserve", "confirm", "delete", "remove", "unsubscribe", "transfer", "connect", "follow", "message",
        "invite", "accept", "agree", "like", "upload", "save changes", "update profile", "sign in", "log in", "login",
        "add to cart", "add to bag", "bid", "vote", "report", "block", "endorse", "recommend",
    ]

    /// For ordinary links (which only open a page), only these words make Bimo ask first.
    static let strongWords = ["submit", "buy", "purchase", "pay", "checkout", "check out", "place order", "delete", "remove",
                              "unsubscribe", "apply", "easy apply", "sign up", "add to cart", "donate", "confirm", "send"]

    static let blockedDownloadExtensions: Set<String> = [
        "dmg", "pkg", "mpkg", "app", "exe", "msi", "bat", "cmd", "command", "sh", "zsh", "bash", "scpt", "applescript",
        "jar", "workflow", "action", "terminal", "tool", "kext", "plugin", "prefpane", "mobileconfig", "webloc", "inetloc",
    ]

    /// Checks and normalises a URL Bimo wants to open. Only http(s) pages; no local files or browser internals.
    static func checkURL(_ raw: String) throws -> URL {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.contains("://") && !text.lowercased().hasPrefix("about:") && !text.contains(" ") && text.contains(".") {
            text = "https://" + text
        }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased() else {
            throw ToolError.invalidInput("'\(raw)' is not a web address")
        }
        if text == "about:blank" { return url }
        guard scheme == "http" || scheme == "https" else {
            throw ToolError.notAllowed("Bimo only opens http and https web pages (not \(scheme): addresses). Use the file tools for files on this Mac.")
        }
        guard let host = url.host, !host.isEmpty else { throw ToolError.invalidInput("'\(raw)' has no site name") }
        return url
    }

    /// This Mac or a device on the local network (router, printer, a service on this Mac), as far as the address itself shows.
    static func isLocal(_ host: String) -> Bool {
        let h = host.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]."))
        if h.isEmpty { return false }
        if h.contains(":") {
            return h == "::1" || h == "::" || h.hasPrefix("fe8") || h.hasPrefix("fe9") || h.hasPrefix("fea") || h.hasPrefix("feb")
                || h.hasPrefix("fc") || h.hasPrefix("fd") || h.hasPrefix("::ffff:")
        }
        if h == "localhost" || [".localhost", ".local", ".lan", ".home", ".internal", ".home.arpa"].contains(where: h.hasSuffix) { return true }
        var address = in_addr()
        // Also understands other spellings, such as 2130706433 or 0x7f.1.
        if inet_aton(h, &address) != 0 {
            let ip = UInt32(bigEndian: address.s_addr), a = ip >> 24, b = (ip >> 16) & 255
            return a == 0 || a == 10 || a == 127 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168) || (a == 169 && b == 254) || (a == 100 && (64...127).contains(b))
        }
        return !h.contains(".")
    }

    /// Lowercased host without "www.".
    static func site(of url: URL?) -> String {
        guard var host = url?.host?.lowercased() else { return "" }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    static func site(_ text: String) -> String { site(of: URL(string: text)) }

    static func matches(_ site: String, _ rule: String) -> Bool { site == rule || site.hasSuffix("." + rule) }

    static func isReadOnly(_ site: String) -> Bool { readOnlySites.contains { matches(site, $0) } }

    static func isConsequential(_ text: String, words list: [String] = consequentialWords) -> Bool {
        let words = text.lowercased().replacingOccurrences(of: "[^a-z ]", with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
        guard !words.isEmpty else { return false }
        return list.contains { word in
            words == word || words.hasPrefix(word + " ") || words.hasSuffix(" " + word) || words.contains(" " + word + " ")
        }
    }

    /// Never typed by Bimo, whatever the task: passwords, payment card details and one-time codes.
    static func secretFieldReason(_ element: ElementInfo) -> String? {
        if element.isPassword || element.type == "password" || element.autocomplete.contains("password") {
            return "This is a password field. Bimo never types passwords; the user signs in themselves in Bimo's browser."
        }
        let hint = (element.autocomplete + " " + element.name + " " + element.label).lowercased()
        if element.autocomplete.hasPrefix("cc-") || hint.range(of: #"card ?number|cvv|cvc|security code|expir"#, options: .regularExpression) != nil {
            return "This looks like a payment card field. Bimo never enters payment details."
        }
        if element.autocomplete == "one-time-code" || hint.range(of: #"one.time|otp|verification code|2fa"#, options: .regularExpression) != nil {
            return "This looks like a security code field. Bimo never enters sign-in codes."
        }
        return nil
    }

    enum ActionKind { case click, type, submit }

    /// What a click or keypress needs: nothing extra, the user's explicit OK, or it is not allowed at all.
    enum Verdict: Equatable {
        case ordinary
        case needsApproval(String)
        case blocked(String)
    }

    static func judge(_ kind: ActionKind, element: ElementInfo, site: String) -> Verdict {
        let label = element.label.trimmingCharacters(in: .whitespacesAndNewlines)
        let quoted = label.isEmpty ? "this \(element.tag)" : "“\(label.prefix(60))”"

        if isReadOnly(site) {
            switch kind {
            case .click where element.isLink && !isConsequential(label):
                return .ordinary
            case .type where element.isSearchField:
                return .ordinary
            case .submit where element.isSearchField:
                return .ordinary
            default:
                return .blocked("\(site) is research-only for Bimo: it may open links and search, but never press buttons, fill in forms, apply, message or connect there. Ask the user to do this themselves.")
            }
        }

        switch kind {
        case .type:
            return .ordinary
        case .submit:
            if element.isSearchField { return .ordinary }
            if element.formHasPassword { return .needsApproval("Submit a sign-in form on \(site)") }
            return element.inForm ? .needsApproval("Submit the form on \(site) (pressing Enter in \(quoted))") : .ordinary
        case .click:
            if element.isLink, let href = element.href, href.hasPrefix("http") {
                // Opening a link only loads a page; ask only when the link text names a commitment.
                return isConsequential(label, words: strongWords)
                    ? .needsApproval("Click \(quoted) on \(site), which may submit, buy or change something") : .ordinary
            }
            if isConsequential(label) { return .needsApproval("Click \(quoted) on \(site), which may send, submit, buy or change something") }
            if element.isSubmit && element.inForm && !element.formIsSearch {
                return .needsApproval("Click \(quoted) on \(site), which submits a form")
            }
            return .ordinary
        }
    }

    /// Turns a DuckDuckGo redirect link (//duckduckgo.com/l/?uddg=…) into the real address.
    static func unwrapSearchLink(_ href: String) -> String {
        guard let components = URLComponents(string: href.hasPrefix("//") ? "https:" + href : href) else { return href }
        if let target = components.queryItems?.first(where: { $0.name == "uddg" })?.value { return target }
        if components.host?.contains("bing.com") == true, components.path == "/ck/a",
           let u = components.queryItems?.first(where: { $0.name == "u" })?.value, u.hasPrefix("a1"),
           let data = Data(base64Encoded: base64Padded(String(u.dropFirst(2)))), let decoded = String(data: data, encoding: .utf8) {
            return decoded
        }
        return href.hasPrefix("//") ? "https:" + href : href
    }

    private static func base64Padded(_ text: String) -> String {
        var s = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        return s
    }
}

/// Permission scopes for the web: "web" means any website; "web:<site>" one site and its subdomains.
enum WebScope {
    static let anySite = "web"
    static func site(_ site: String) -> String { "web:" + site }
    static func isWeb(_ scope: String) -> Bool { scope == anySite || scope.hasPrefix("web:") }

    static func covers(grant: String, request: String) -> Bool {
        guard isWeb(grant), isWeb(request) else { return false }
        if grant == anySite { return true }
        guard request != anySite else { return false }
        return WebPolicy.matches(String(request.dropFirst(4)), String(grant.dropFirst(4)))
    }

    static func display(_ scope: String) -> String {
        scope == anySite ? "any website" : String(scope.dropFirst(4))
    }
}
