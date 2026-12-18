import Foundation
import SwiftSoup

struct HTMLLink: Hashable {
    let text: String
    let url: String

    static func destination(_ href: String, relativeTo page: URL) -> URL? {
        guard !href.isEmpty, let url = URL(string: href, relativeTo: page)?.absoluteURL,
              let scheme = url.scheme?.lowercased(),
              ["http", "https", "mailto", "tel"].contains(scheme) else { return nil }
        return url
    }
}

/// A snapshot without DOM references. Paragraphs and runs share one text storage
/// when displayed, so a selection can cross any number of block boundaries.
final class HTMLDocument: Sendable {
    struct Style: Sendable {
        var bold = false
        var italic = false
        var secondary = false
        var strike = false
        var code = false
        var href: String?
    }

    struct Run: Sendable {
        let text: String
        let style: Style
    }

    struct Block: Sendable {
        let listMarkers: [String]
        let quotes: Int
        let preformatted: Bool
        let marker: String?
        var runs: [Run] = []
    }

    let blocks: [Block]
    let links: [HTMLLink]

    // Share the off-main parser's work with the view, including after a row
    // collapses and expands. Cached stories can also arrive without a DOM.
    // NSCache synchronizes lookups and inserts. Its values are immutable.
    nonisolated(unsafe) private static let cache: NSCache<NSString, HTMLDocument> = {
        let cache = NSCache<NSString, HTMLDocument>()
        cache.totalCostLimit = 2_000_000
        cache.countLimit = 500
        return cache
    }()

    static func parse(_ html: String, source: Element? = nil) -> HTMLDocument {
        if let document = cache.object(forKey: html as NSString) { return document }
        let root = source ?? (try? SwiftSoup.parseBodyFragment(html).body())
        let document = HTMLDocument(root: root, fallback: html)
        cache.setObject(document, forKey: html as NSString, cost: html.utf8.count)
        return document
    }

    private init(root: Element?, fallback: String) {
        var builder = Builder()
        if let root {
            builder.children(of: root, style: Style())
        } else {
            builder.append(fallback, style: Style())
        }
        builder.finish()
        blocks = builder.blocks
        links = builder.links
    }

    private struct Builder {
        var blocks: [Block] = []
        var links: [HTMLLink] = []
        var seen = Set<HTMLLink>()
        var listMarkers: [String] = []
        var quotes = 0
        var marker: String?
        var preformatted = false
        var current: Block?
        var pendingSpace: Style?
        var atLineStart = true

        mutating func finish() {
            if let current { blocks.append(current) }
            current = nil
            pendingSpace = nil
            atLineStart = true
        }

        mutating func startBlock() {
            current = Block(listMarkers: listMarkers, quotes: quotes, preformatted: preformatted, marker: marker)
            marker = nil
        }

        mutating func append(_ text: String, style: Style) {
            guard !text.isEmpty else { return }
            if current == nil { startBlock() }
            current?.runs.append(Run(text: text, style: style))
            atLineStart = text.hasSuffix("\n")
        }

        mutating func text(_ raw: String, style: Style) {
            if preformatted || style.code {
                if let pendingSpace { append(" ", style: pendingSpace) }
                pendingSpace = nil
                append(raw, style: style)
                return
            }
            // Only collapse HTML whitespace. Keep nonbreaking spaces, and
            // don't lose a separator just because it sits between two tags.
            var result = ""
            for scalar in raw.unicodeScalars {
                switch scalar.value {
                case 9...13, 32:
                    if !atLineStart || !result.isEmpty { pendingSpace = style }
                default:
                    if let separator = pendingSpace {
                        if result.isEmpty { append(" ", style: separator) }
                        else { result.append(" ") }
                        pendingSpace = nil
                    }
                    result.unicodeScalars.append(scalar)
                }
            }
            append(result, style: style)
        }

        mutating func children(of element: Element, style: Style) {
            for node in element.getChildNodes() {
                if let node = node as? TextNode {
                    text(node.getWholeText(), style: style)
                } else if let child = node as? Element {
                    visit(child, style: style)
                }
            }
        }

        mutating func visit(_ element: Element, style: Style) {
            let tag = element.tagName()
            var style = style
            switch tag {
            case "script", "style", "template": return
            case "strong", "b": style.bold = true
            case "em", "i": style.italic = true
            case "span" where element.hasClass("na"):
                // Lobsters uses this class for comment-removal notices.
                style.italic = true
                style.secondary = true
            case "del", "strike", "s": style.strike = true
            case "code", "kbd", "samp": style.code = true
            case "a", "img":
                let image = tag == "img"
                let href = (try? element.attr(image ? "src" : "href")) ?? ""
                let label = image ? ((try? element.attr("alt")) ?? "") : ((try? element.text()) ?? "")
                if style.href == nil, !href.isEmpty {
                    style.href = href
                    let link = HTMLLink(text: label.isEmpty ? href : label, url: href)
                    if seen.insert(link).inserted { links.append(link) }
                }
                if image || element.getChildNodes().isEmpty {
                    text(label.isEmpty ? href : label, style: style)
                    return
                }
            case "br":
                pendingSpace = nil
                append("\n", style: style)
                return
            case "hr":
                finish()
                append("────────", style: style)
                finish()
                return
            case "pre":
                finish()
                preformatted = true
                style.code = true
                children(of: element, style: style)
                // CommonMark terminates fenced code with a newline. The block
                // separator supplies that newline when more content follows.
                if let run = current?.runs.last, run.text.hasSuffix("\n") {
                    current?.runs.removeLast()
                    append(String(run.text.dropLast()), style: run.style)
                }
                finish()
                preformatted = false
                return
            case "blockquote":
                finish()
                quotes += 1
                children(of: element, style: style)
                finish()
                quotes -= 1
                return
            case "ul", "ol":
                // A child list may be the first content of its parent item.
                if marker != nil { startBlock() }
                finish()
                var number = Int((try? element.attr("start")) ?? "") ?? 1
                for item in element.children() where item.tagName() == "li" {
                    number = Int((try? item.attr("value")) ?? "") ?? number
                    let label = tag == "ol" ? "\(number)." : "•"
                    listMarkers.append(label)
                    marker = label
                    children(of: item, style: style)
                    if marker != nil { startBlock() }
                    finish()
                    listMarkers.removeLast()
                    if number < Int.max { number += 1 }
                }
                return
            case "p", "div", "li", "h1", "h2", "h3", "h4", "h5", "h6":
                finish()
                if tag.hasPrefix("h") { style.bold = true }
                children(of: element, style: style)
                finish()
                return
            default: break // Keep readable content inside unfamiliar wrappers.
            }
            children(of: element, style: style)
        }
    }
}
