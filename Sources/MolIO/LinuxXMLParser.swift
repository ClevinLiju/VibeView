#if os(Linux)
import Foundation

// Linux only: a small pure-Swift XML parser with the subset of Foundation's XMLParser API that CMLFormat uses.
//
// On Linux, Foundation's XMLParser lives in FoundationXML, which links libxml2.so.2 — not shipped by recent
// distributions (Ubuntu 25.10 has libxml2.so.16). This module-local type shadows Foundation's name, so
// CMLFormat.swift compiles unchanged and the app has no libxml2 dependency. It handles elements, attributes,
// text, entities and numeric character references, CDATA, comments, processing instructions and DOCTYPE, and
// reports well-formedness errors (mismatched or unclosed tags) like XMLParser does.

protocol XMLParserDelegate: AnyObject {
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String])
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?)
    func parser(_ parser: XMLParser, foundCharacters string: String)
    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error)
}

extension XMLParserDelegate {
    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                attributes attributeDict: [String: String]) {}
    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {}
    func parser(_ parser: XMLParser, foundCharacters string: String) {}
    func parser(_ parser: XMLParser, parseErrorOccurred parseError: Error) {}
}

struct XMLParseError: LocalizedError {
    var message: String
    var line: Int
    var errorDescription: String? { "\(message) (line \(line))" }
}

final class XMLParser {
    weak var delegate: XMLParserDelegate?
    /// Report local names (prefix stripped) when true, qualified names otherwise.
    var shouldProcessNamespaces = false
    private(set) var lineNumber = 0
    private(set) var parserError: Error?
    private let bytes: [UInt8]
    private var aborted = false

    init(data: Data) { bytes = [UInt8](data) }

    func abortParsing() { aborted = true }

    func parse() -> Bool {
        var i = 0
        let n = bytes.count
        lineNumber = 1
        var stack: [String] = []
        var sawRoot = false

        func fail(_ msg: String) -> Bool {
            let e = XMLParseError(message: msg, line: lineNumber)
            parserError = e
            delegate?.parser(self, parseErrorOccurred: e)
            return false
        }
        func advanceLines(_ from: Int, _ to: Int) {
            var k = from
            while k < to { if bytes[k] == 0x0A { lineNumber += 1 }; k += 1 }
        }
        func find(_ pattern: [UInt8], from: Int) -> Int? {
            guard pattern.count <= n else { return nil }
            var k = from
            while k + pattern.count <= n {
                if bytes[k] == pattern[0] {
                    var ok = true
                    for j in 1..<pattern.count where bytes[k + j] != pattern[j] { ok = false; break }
                    if ok { return k }
                }
                k += 1
            }
            return nil
        }
        func name(_ q: String) -> String {
            guard shouldProcessNamespaces, let c = q.lastIndex(of: ":") else { return q }
            return String(q[q.index(after: c)...])
        }
        func emitText(_ from: Int, _ to: Int) {
            guard to > from, !stack.isEmpty else { return }
            let s = Self.decode(String(decoding: bytes[from..<to], as: UTF8.self))
            if !s.isEmpty { delegate?.parser(self, foundCharacters: s) }
        }

        while i < n {
            if aborted { return false }
            if bytes[i] != 0x3C {   // '<'
                var j = i
                while j < n && bytes[j] != 0x3C { j += 1 }
                if stack.isEmpty {
                    // only whitespace may appear outside the root element
                    if bytes[i..<j].contains(where: { $0 != 0x20 && $0 != 0x0A && $0 != 0x0D && $0 != 0x09 && $0 != 0xEF && $0 != 0xBB && $0 != 0xBF }) {
                        return fail("text outside the root element")
                    }
                } else {
                    emitText(i, j)
                }
                advanceLines(i, j)
                i = j
                continue
            }
            // markup
            if i + 3 < n && bytes[i + 1] == 0x21 && bytes[i + 2] == 0x2D && bytes[i + 3] == 0x2D {   // <!--
                guard let e = find([0x2D, 0x2D, 0x3E], from: i + 4) else { return fail("unterminated comment") }
                advanceLines(i, e + 3); i = e + 3; continue
            }
            if i + 8 < n && Array(bytes[i..<(i + 9)]) == Array("<![CDATA[".utf8) {
                guard let e = find(Array("]]>".utf8), from: i + 9) else { return fail("unterminated CDATA section") }
                if !stack.isEmpty {
                    let s = String(decoding: bytes[(i + 9)..<e], as: UTF8.self)
                    if !s.isEmpty { delegate?.parser(self, foundCharacters: s) }
                }
                advanceLines(i, e + 3); i = e + 3; continue
            }
            if i + 1 < n && bytes[i + 1] == 0x3F {   // <? ... ?>
                guard let e = find([0x3F, 0x3E], from: i + 2) else { return fail("unterminated processing instruction") }
                advanceLines(i, e + 2); i = e + 2; continue
            }
            if i + 1 < n && bytes[i + 1] == 0x21 {   // <!DOCTYPE ...> (with optional [internal subset])
                var j = i + 2, depth = 0
                while j < n {
                    if bytes[j] == 0x5B { depth += 1 } else if bytes[j] == 0x5D { depth -= 1 }
                    else if bytes[j] == 0x3E && depth <= 0 { break }
                    j += 1
                }
                guard j < n else { return fail("unterminated declaration") }
                advanceLines(i, j + 1); i = j + 1; continue
            }
            // element tag: find the closing '>' outside quotes
            var j = i + 1
            var quote: UInt8 = 0
            while j < n {
                let c = bytes[j]
                if quote != 0 { if c == quote { quote = 0 } }
                else if c == 0x22 || c == 0x27 { quote = c }
                else if c == 0x3E { break }
                j += 1
            }
            guard j < n else { return fail("unterminated tag") }
            let tag = Array(bytes[(i + 1)..<j])
            let startLine = lineNumber
            defer { _ = startLine }
            if tag.first == 0x2F {   // </name>
                let q = String(decoding: tag.dropFirst(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                guard let open = stack.last else { return fail("unexpected closing tag </\(q)>") }
                guard open == q else { return fail("mismatched tag: expected </\(open)>, found </\(q)>") }
                stack.removeLast()
                delegate?.parser(self, didEndElement: name(q), namespaceURI: nil, qualifiedName: q)
            } else {
                let selfClosing = tag.last == 0x2F
                let body = selfClosing ? Array(tag.dropLast()) : tag
                guard let (q, attrs) = Self.parseTag(body) else { return fail("malformed tag") }
                if stack.isEmpty && sawRoot { return fail("more than one root element") }
                sawRoot = true
                var a: [String: String] = [:]
                for (k, v) in attrs { a[shouldProcessNamespaces ? name(k) : k] = v }
                delegate?.parser(self, didStartElement: name(q), namespaceURI: nil, qualifiedName: q, attributes: a)
                if aborted { return false }
                if selfClosing {
                    delegate?.parser(self, didEndElement: name(q), namespaceURI: nil, qualifiedName: q)
                } else {
                    stack.append(q)
                }
            }
            advanceLines(i, j + 1)
            i = j + 1
        }
        if aborted { return false }
        if let open = stack.last { return fail("unclosed element <\(open)>") }
        if !sawRoot { return fail("no root element") }
        return true
    }

    /// Splits `name a="1" b='2'` into the name and attributes (values entity-decoded).
    private static func parseTag(_ t: [UInt8]) -> (String, [(String, String)])? {
        var i = 0
        let n = t.count
        func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 }
        while i < n && isSpace(t[i]) { i += 1 }
        let s0 = i
        while i < n && !isSpace(t[i]) && t[i] != 0x3D { i += 1 }
        guard i > s0 else { return nil }
        let name = String(decoding: t[s0..<i], as: UTF8.self)
        var attrs: [(String, String)] = []
        while i < n {
            while i < n && isSpace(t[i]) { i += 1 }
            if i >= n { break }
            let k0 = i
            while i < n && !isSpace(t[i]) && t[i] != 0x3D { i += 1 }
            let key = String(decoding: t[k0..<i], as: UTF8.self)
            while i < n && isSpace(t[i]) { i += 1 }
            guard i < n, t[i] == 0x3D else { return nil }
            i += 1
            while i < n && isSpace(t[i]) { i += 1 }
            guard i < n, t[i] == 0x22 || t[i] == 0x27 else { return nil }
            let q = t[i]; i += 1
            let v0 = i
            while i < n && t[i] != q { i += 1 }
            guard i < n else { return nil }
            attrs.append((key, decode(String(decoding: t[v0..<i], as: UTF8.self))))
            i += 1
        }
        return (name, attrs)
    }

    /// Replaces the predefined entities and numeric character references.
    static func decode(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = ""
        var it = s.startIndex
        while it < s.endIndex {
            let c = s[it]
            if c == "&", let semi = s[it...].firstIndex(of: ";"), s.distance(from: it, to: semi) <= 10 {
                let ent = String(s[s.index(after: it)..<semi])
                var rep: String? = nil
                switch ent {
                case "lt": rep = "<"; case "gt": rep = ">"; case "amp": rep = "&"; case "quot": rep = "\""; case "apos": rep = "'"
                default:
                    if ent.hasPrefix("#x") || ent.hasPrefix("#X"), let v = UInt32(ent.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) { rep = String(Character(u)) }
                    else if ent.hasPrefix("#"), let v = UInt32(ent.dropFirst()), let u = Unicode.Scalar(v) { rep = String(Character(u)) }
                }
                if let rep { out += rep; it = s.index(after: semi); continue }
            }
            out.append(c)
            it = s.index(after: it)
        }
        return out
    }
}
#endif
