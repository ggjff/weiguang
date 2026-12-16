import Foundation
import SwiftUI

/// Converts Weibo's HTML-ish status text into an AttributedString.
/// Anchors keep their href as a link attribute; the card view intercepts
/// taps via the openURL environment action and routes mentions/topics/
/// statuses natively. Emoji markup `<span class="url-icon"><img alt="[太开心]">`
/// collapses to its alt text, other tags are dropped, <br> becomes newline.
enum RichText {
    /// 富文本解析缓存：列表滑动时同一条微博反复重绘，
    /// 解析只做一次（vvebo 列表流畅的关键之一）。
    private final class Box { let value: AttributedString
        init(_ v: AttributedString) { value = v } }
    private static let cache = NSCache<NSString, Box>()

    static func attributed(_ html: String, linkColor: Color) -> AttributedString {
        if let hit = cache.object(forKey: html as NSString) {
            return hit.value
        }
        let parsed = parse(html, linkColor: linkColor)
        cache.setObject(Box(parsed), forKey: html as NSString)
        return parsed
    }

    private static func parse(_ html: String, linkColor: Color) -> AttributedString {
        var result = AttributedString()
        var rest = Substring(html)

        func appendText(_ raw: Substring) {
            let decoded = decodeEntities(String(raw))
            if !decoded.isEmpty {
                result += AttributedString(decoded)
            }
        }

        while let open = rest.firstIndex(of: "<") {
            appendText(rest[..<open])
            let tail = rest[open...]
            guard let close = tail.firstIndex(of: ">") else {
                appendText(tail)
                rest = ""
                break
            }
            let tag = String(tail[tail.index(after: open)..<close])
                .trimmingCharacters(in: .whitespaces)
            let afterTag = tail[tail.index(after: close)...]
            let lower = tag.lowercased()

            if lower.hasPrefix("br") {
                result += AttributedString("\n")
                rest = afterTag
            } else if lower.hasPrefix("img") {
                if let alt = attribute("alt", in: tag), !alt.isEmpty {
                    result += AttributedString(decodeEntities(alt))
                }
                rest = afterTag
            } else if lower.hasPrefix("a ") || lower == "a" {
                // Find the matching </a>; anchors never nest in Weibo text.
                if let endRange = afterTag.range(of: "</a>", options: .caseInsensitive) {
                    let inner = afterTag[..<endRange.lowerBound]
                    var piece = AttributedString(decodeEntities(stripTags(String(inner))))
                    if let href = attribute("href", in: tag),
                       let url = resolve(href) {
                        piece.link = url
                        piece.foregroundColor = linkColor
                    }
                    result += piece
                    rest = afterTag[endRange.upperBound...]
                } else {
                    rest = afterTag
                }
            } else {
                rest = afterTag
            }
        }
        appendText(rest)
        return result
    }

    static func stripHTML(_ html: String) -> String {
        decodeEntities(stripTags(html.replacingOccurrences(of: "<br>", with: " ")
            .replacingOccurrences(of: "<br/>", with: " ")
            .replacingOccurrences(of: "<br />", with: " ")))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripTags(_ text: String) -> String {
        var out = ""
        var inTag = false
        for character in text {
            switch character {
            case "<": inTag = true
            case ">": inTag = false
            default: if !inTag { out.append(character) }
            }
        }
        return out
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        // href="..." or href='...' or href=...
        guard let nameRange = tag.range(of: name + "=", options: .caseInsensitive)
        else { return nil }
        let tail = tag[nameRange.upperBound...]
        guard let first = tail.first else { return nil }
        if first == "\"" || first == "'" {
            let body = tail.dropFirst()
            guard let end = body.firstIndex(of: first) else { return nil }
            return String(body[..<end])
        }
        return String(tail.prefix { !$0.isWhitespace })
    }

    private static func resolve(_ href: String) -> URL? {
        let decoded = decodeEntities(href).trimmingCharacters(in: .whitespaces)
        if decoded.hasPrefix("//") { return URL(string: "https:" + decoded) }
        if decoded.hasPrefix("/") { return URL(string: "https://m.weibo.cn" + decoded) }
        if decoded.hasPrefix("http") { return URL(string: decoded) }
        return nil
    }

    static func decodeEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var out = text
        let named: [(String, String)] = [
            ("&amp;", "&"), ("&lt;", "<"), ("&gt;", ">"),
            ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"),
            ("&nbsp;", " "),
        ]
        for (entity, replacement) in named {
            out = out.replacingOccurrences(of: entity, with: replacement)
        }
        // Numeric entities &#12345; / &#x1F600;
        while let start = out.range(of: "&#"),
              let end = out.range(of: ";", range: start.upperBound..<out.endIndex) {
            let body = out[start.upperBound..<end.lowerBound]
            let scalar: UInt32?
            if body.hasPrefix("x") || body.hasPrefix("X") {
                scalar = UInt32(body.dropFirst(), radix: 16)
            } else {
                scalar = UInt32(body)
            }
            guard let value = scalar, let unicode = UnicodeScalar(value) else { break }
            out.replaceSubrange(start.lowerBound..<end.upperBound,
                                with: String(unicode))
        }
        return out
    }
}

/// What a tapped link inside status text should do.
enum LinkRoute {
    case profile(uid: String)
    case profileByName(String)
    case search(String)
    case status(String)
    case external(URL)

    static func from(_ url: URL) -> LinkRoute {
        let path = url.path
        let host = url.host ?? ""
        if host.hasSuffix("weibo.cn") || host.hasSuffix("weibo.com") {
            if path.hasPrefix("/n/") {
                let name = String(path.dropFirst(3))
                    .removingPercentEncoding ?? String(path.dropFirst(3))
                if !name.isEmpty { return .profileByName(name) }
            }
            if path.hasPrefix("/k/") {
                let topic = String(path.dropFirst(3))
                    .removingPercentEncoding ?? String(path.dropFirst(3))
                if !topic.isEmpty { return .search("#\(topic)#") }
            }
            if path.hasPrefix("/status/") {
                let id = String(path.dropFirst(8))
                if !id.isEmpty { return .status(id) }
            }
            if path.hasPrefix("/u/") || path.hasPrefix("/profile/") {
                let uid = path.split(separator: "/").last.map(String.init) ?? ""
                if !uid.isEmpty, uid.allSatisfy(\.isNumber) {
                    return .profile(uid: uid)
                }
            }
        }
        return .external(url)
    }
}
