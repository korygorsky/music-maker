// JavaScript's string and regular-expression rules, for code ported from the web app that depends on them:
// lengths and slices count UTF-16 units, trim() strips JavaScript's whitespace, and regexes have ASCII-only
// \w, \b and \d. Patterns are written in JavaScript syntax and translated for ICU (NSRegularExpression).

import Foundation

enum JS {
    /// The characters String.prototype.trim and \s treat as space: WhiteSpace and LineTerminator.
    static let whitespace: Set<UInt16> = [
        0x09, 0x0A, 0x0B, 0x0C, 0x0D, 0x20, 0xA0, 0x1680, 0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006,
        0x2007, 0x2008, 0x2009, 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000, 0xFEFF,
    ]

    /// String.prototype.length.
    static func length(_ s: String) -> Int { s.utf16.count }

    private static let posix = Locale(identifier: "en_US_POSIX")

    /// String.prototype.toLowerCase: full Unicode case mapping with context, so a final sigma becomes "ς".
    /// Swift's lowercased() maps letter by letter and doesn't.
    static func lowercase(_ s: String) -> String { s.lowercased(with: posix) }

    /// String.prototype.trim.
    static func trim(_ s: String) -> String {
        let units = Array(s.utf16)
        var start = 0
        var end = units.count
        while start < end, whitespace.contains(units[start]) { start += 1 }
        while end > start, whitespace.contains(units[end - 1]) { end -= 1 }
        return String(decoding: units[start..<end], as: UTF16.self)
    }

    /// String.prototype.slice(start, end) for non-negative bounds, in UTF-16 units.
    static func slice(_ s: String, _ start: Int, _ end: Int? = nil) -> String {
        let units = Array(s.utf16)
        let lo = min(max(start, 0), units.count)
        let hi = min(max(end ?? units.count, lo), units.count)
        return String(decoding: units[lo..<hi], as: UTF16.self)
    }

    /// String.prototype.replace with a string pattern: only the first occurrence.
    static func replaceFirst(_ s: String, _ target: String, _ replacement: String) -> String {
        guard let range = s.range(of: target, options: .literal) else { return s }
        return s.replacingCharacters(in: range, with: replacement)
    }

    /// The first character upper-cased, as `s.charAt(0).toUpperCase() + s.slice(1)`.
    static func capitalize(_ s: String) -> String {
        guard !s.isEmpty else { return s }
        return slice(s, 0, 1).uppercased(with: posix) + slice(s, 1)
    }

    /// Math.round: halves round up, toward +infinity.
    static func round(_ x: Double) -> Double {
        let floor = x.rounded(.down)
        return x - floor >= 0.5 ? floor + 1 : floor
    }

    /// Math.round to an Int, for values already known to be in range.
    static func roundInt(_ x: Double) -> Int { Int(round(x)) }

    /// Number(x.toFixed(2)): rounds to two decimals the way JavaScript does, from the exact value of the
    /// double, with an exact half going away from zero.
    static func round2(_ x: Double) -> Double {
        guard x.isFinite, abs(x) < 1e21 else { return x }
        let negative = x < 0
        // 40 decimals is more than a tie or a near-tie can hide behind for any double this side of 1e21.
        let digits = String(format: "%.40f", abs(x))
        let parts = digits.split(separator: ".")
        var whole = Array(parts[0]).map { Int(String($0))! }
        let fraction = Array(parts[1]).map { Int(String($0))! }
        var kept = [fraction[0], fraction[1]]
        if fraction[2] >= 5 {
            var i = 1
            var carry = 1
            while carry > 0, i >= 0 {
                kept[i] += 1
                if kept[i] == 10 { kept[i] = 0 } else { carry = 0 }
                i -= 1
            }
            var j = whole.count - 1
            while carry > 0 {
                if j < 0 {
                    whole.insert(1, at: 0)
                    carry = 0
                } else {
                    whole[j] += 1
                    if whole[j] == 10 { whole[j] = 0 } else { carry = 0 }
                    j -= 1
                }
            }
        }
        let text = whole.map(String.init).joined() + "." + kept.map(String.init).joined()
        let value = Double(text)!
        return negative ? -value : value
    }

    /// A number as JavaScript prints it in a template string, for the integers the ported code prints.
    static func numberString(_ x: Double) -> String {
        if x == x.rounded(), abs(x) < 1e21 { return String(Int64(x)) }
        return String(x)
    }
}

/// A JavaScript regular expression (no u, y or s flags), run by ICU.
struct JSRegex: @unchecked Sendable { // NSRegularExpression is immutable and safe to share
    let source: String
    private let regex: NSRegularExpression

    /// `flags` may hold "i". There is no "g": callers pick first match or all matches.
    init(_ source: String, _ flags: String = "") {
        self.source = source
        var options: NSRegularExpression.Options = []
        if flags.contains("i") { options.insert(.caseInsensitive) }
        do {
            regex = try NSRegularExpression(pattern: Self.icuPattern(source), options: options)
        } catch {
            preconditionFailure("bad pattern /\(source)/: \(error)")
        }
    }

    struct Match {
        /// Where the match starts, in UTF-16 units.
        let index: Int
        /// The whole match, then each group (nil when the group took no part).
        let groups: [String?]

        var text: String { groups[0] ?? "" }
        var end: Int { index + JS.length(text) }
        subscript(group: Int) -> String? { group < groups.count ? groups[group] : nil }
    }

    func test(_ s: String) -> Bool { exec(s) != nil }

    /// RegExp.prototype.exec without the g flag.
    func exec(_ s: String) -> Match? {
        let ns = s as NSString
        guard let m = regex.firstMatch(in: s, options: Self.searchOptions, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return Self.match(m, in: ns)
    }

    /// String.prototype.matchAll with the g flag.
    func matchAll(_ s: String) -> [Match] {
        let ns = s as NSString
        return regex.matches(in: s, options: Self.searchOptions, range: NSRange(location: 0, length: ns.length)).map { Self.match($0, in: ns) }
    }

    /// String.prototype.replace with a plain replacement string: the first match, or every match.
    func replace(_ s: String, with replacement: String, all: Bool) -> String {
        let ns = s as NSString
        let template = NSRegularExpression.escapedTemplate(for: replacement)
        if all {
            return regex.stringByReplacingMatches(in: s, options: Self.searchOptions, range: NSRange(location: 0, length: ns.length), withTemplate: template)
        }
        guard let m = regex.firstMatch(in: s, options: Self.searchOptions, range: NSRange(location: 0, length: ns.length)) else { return s }
        return ns.replacingCharacters(in: m.range, with: replacement)
    }

    private static let searchOptions: NSRegularExpression.MatchingOptions = [.withTransparentBounds, .withoutAnchoringBounds]

    private static func match(_ m: NSTextCheckingResult, in ns: NSString) -> Match {
        let groups = (0..<m.numberOfRanges).map { i -> String? in
            let r = m.range(at: i)
            return r.location == NSNotFound ? nil : ns.substring(with: r)
        }
        return Match(index: m.range.location, groups: groups)
    }

    // MARK: - translating JavaScript syntax to ICU

    private static let word = "A-Za-z0-9_"
    private static let space = #"\t\n\x{0B}\f\r \x{A0}\x{1680}\x{2000}-\x{200A}\x{2028}\x{2029}\x{202F}\x{205F}\x{3000}\x{FEFF}"#
    private static let boundary = "(?:(?<=[\(word)])(?![\(word)])|(?<![\(word)])(?=[\(word)]))"
    private static let notBoundary = "(?:(?<=[\(word)])(?=[\(word)])|(?<![\(word)])(?![\(word)]))"

    /// Rewrites what JavaScript and ICU read differently: \w, \b, \d and \s are ASCII (or JavaScript's spaces),
    /// "." stops only at JavaScript's line terminators, and "$" is the very end of the input.
    static func icuPattern(_ js: String) -> String {
        var out = ""
        var inClass = false
        var chars = js.makeIterator()
        while let c = chars.next() {
            if c == "\\" {
                guard let e = chars.next() else { out.append("\\\\"); break }
                switch (e, inClass) {
                case ("w", false): out += "[\(word)]"
                case ("W", false): out += "[^\(word)]"
                case ("d", false): out += "[0-9]"
                case ("D", false): out += "[^0-9]"
                case ("s", false): out += "[\(space)]"
                case ("S", false): out += "[^\(space)]"
                case ("b", false): out += boundary
                case ("B", false): out += notBoundary
                case ("w", true): out += word
                case ("d", true): out += "0-9"
                case ("s", true): out += space
                default: out += "\\\(e)"
                }
                continue
            }
            if inClass {
                if c == "]" { inClass = false }
                out.append(c)
                continue
            }
            switch c {
            case "[": inClass = true; out.append(c)
            case ".": out += #"[^\n\r\x{2028}\x{2029}]"#
            case "$": out += #"\z"#
            default: out.append(c)
            }
        }
        return out
    }
}
