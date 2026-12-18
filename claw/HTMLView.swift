import SwiftUI
import UIKit

struct HTMLView: View {
    @Environment(Settings.self) private var settings
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private let document: HTMLDocument
    private let pageURL: URL
    private let allowsTextSelection: Bool

    init(html: String, pageURL: URL? = nil, allowsTextSelection: Bool = true) {
        self.allowsTextSelection = allowsTextSelection
        document = HTMLDocument.parse(html)
        self.pageURL = pageURL ?? APIConfiguration.shared.baseURL
    }

    var links: [HTMLLink] {
        document.links.filter { HTMLLink.destination($0.url, relativeTo: pageURL) != nil }
    }

    var body: some View {
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
        let size = UIFont.preferredFont(forTextStyle: .body, compatibleWith: traits).pointSize
        HTMLText(document: document, pageURL: pageURL,
                 fontSize: size + CGFloat(settings.textSizeModifier),
                 allowsTextSelection: allowsTextSelection)
    }
}

extension HTMLDocument {
    func attributedText(pageURL: URL, fontSize: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString()
        let body = UIFont.systemFont(ofSize: fontSize)
        let code = UIFont.monospacedSystemFont(ofSize: fontSize - 1, weight: .regular)
        let bodyAttributes: [NSAttributedString.Key: Any] = [.font: body, .foregroundColor: UIColor.label]
        var markerWidths: [String: CGFloat] = [:]
        func markerWidth(_ marker: String) -> CGFloat {
            if let width = markerWidths[marker] { return width }
            let width = (marker as NSString).size(withAttributes: [.font: body]).width
            let advance = max(fontSize * 1.3, ceil(width) + 5)
            markerWidths[marker] = advance
            return advance
        }
        for (index, block) in blocks.enumerated() where !block.runs.isEmpty || block.marker != nil {
            if result.length > 0 {
                result.append(NSAttributedString(string: "\n", attributes: bodyAttributes))
            }
            let start = result.length
            let paragraph = NSMutableParagraphStyle()
            let inset = CGFloat(min(block.quotes, 5)) * 12 + (block.preformatted ? 8 : 0)
            // Continuation paragraphs and nested items share their ancestors' text columns.
            paragraph.headIndent = block.listMarkers.suffix(5).reduce(inset) { $0 + markerWidth($1) }
            paragraph.firstLineHeadIndent = paragraph.headIndent
            if let marker = block.marker {
                paragraph.firstLineHeadIndent -= markerWidth(marker)
                paragraph.tabStops = [NSTextTab(textAlignment: .left, location: paragraph.headIndent)]
                let prefix = block.runs.isEmpty ? marker : marker + "\t"
                result.append(NSAttributedString(string: prefix, attributes: bodyAttributes))
            }
            for run in block.runs {
                let style = run.style
                var font = style.code ? code : body
                var traits = font.fontDescriptor.symbolicTraits
                if style.bold { traits.insert(.traitBold) }
                if style.italic { traits.insert(.traitItalic) }
                if style.bold || style.italic, let descriptor = font.fontDescriptor.withSymbolicTraits(traits) {
                    font = UIFont(descriptor: descriptor, size: font.pointSize)
                }
                var attributes: [NSAttributedString.Key: Any] = [
                    .font: font,
                    .foregroundColor: style.secondary ? UIColor.secondaryLabel : UIColor.label
                ]
                if style.strike { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let href = style.href, let url = HTMLLink.destination(href, relativeTo: pageURL) {
                    attributes[.link] = url
                }
                result.append(NSAttributedString(string: run.text, attributes: attributes))
            }
            let range = NSRange(location: start, length: result.length - start)
            // Only space the last line of the block. Internal newlines in code
            // and explicit <br> breaks retain the normal line height.
            let lastLine = (result.string as NSString).paragraphRange(for: NSRange(location: result.length - 1, length: 1))
            if lastLine.location > start {
                var continuation = start
                if block.marker != nil {
                    // Only the first paragraph contains the marker. Hard breaks
                    // and code lines should resume at the text column.
                    let first = (result.string as NSString).paragraphRange(for: NSRange(location: start, length: 1))
                    result.addAttribute(.paragraphStyle, value: paragraph.copy(), range: first)
                    continuation = NSMaxRange(first)
                    paragraph.firstLineHeadIndent = paragraph.headIndent
                }
                if continuation < lastLine.location {
                    let middle = NSRange(location: continuation, length: lastLine.location - continuation)
                    result.addAttribute(.paragraphStyle, value: paragraph.copy(), range: middle)
                }
            }
            if index < blocks.count - 1 {
                paragraph.paragraphSpacing = block.listMarkers.isEmpty ? 10 : 4
            }
            result.addAttribute(.paragraphStyle, value: paragraph, range: lastLine)
            if block.quotes > 0 {
                result.addAttribute(.quoteDepth, value: min(block.quotes, 5), range: range)
            }
            if block.preformatted {
                result.addAttribute(.codeBlock, value: true, range: range)
            }
        }
        return result
    }
}

private extension NSAttributedString.Key {
    static let quoteDepth = Self("claw.quoteDepth")
    static let codeBlock = Self("claw.codeBlock")
}

/// Draw decorations behind the glyphs without inserting characters into copied code.
private final class HTMLLayoutManager: NSLayoutManager {
    override func drawBackground(forGlyphRange range: NSRange, at origin: CGPoint) {
        enumerateLineFragments(forGlyphRange: range) { rect, _, container, glyphs, _ in
            guard let storage = self.textStorage, glyphs.length > 0 else { return }
            let index = self.characterIndexForGlyph(at: glyphs.location)
            let attributes = storage.attributes(at: index, effectiveRange: nil)
            let depth = attributes[.quoteDepth] as? Int ?? 0
            var line = rect.offsetBy(dx: origin.x, dy: origin.y)
            // TextKit includes trailing paragraph spacing in the final line fragment.
            let end = NSMaxRange(self.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil))
            if end > 0, end <= storage.length, (storage.string as NSString).character(at: end - 1) == 10,
               let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle {
                line.size.height -= paragraph.paragraphSpacing
            }
            UIColor.separator.setFill()
            for level in 0..<depth {
                let bar = CGRect(x: origin.x + CGFloat(level) * 12, y: line.minY, width: 3, height: line.height)
                UIRectFillUsingBlendMode(bar, .normal)
            }
            if attributes[.codeBlock] != nil {
                UIColor.secondarySystemFill.setFill()
                let x = max(origin.x, line.minX - 8)
                let background = CGRect(x: x, y: line.minY, width: container.size.width - x + origin.x, height: line.height)
                UIRectFillUsingBlendMode(background, .normal)
            }
        }
        super.drawBackground(forGlyphRange: range, at: origin)
    }
}

/// UIKit requires isSelectable for link interaction. In a discussion, leave
/// touches on everything except actual link glyphs to the enclosing comment.
final class HTMLTextView: UITextView {
    var allowsTextSelection = true

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard super.point(inside: point, with: event) else { return false }
        guard !allowsTextSelection else { return true }
        let location = CGPoint(x: point.x - textContainerInset.left, y: point.y - textContainerInset.top)
        let glyph = layoutManager.glyphIndex(for: location, in: textContainer)
        guard glyph < layoutManager.numberOfGlyphs,
              layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1),
                                         in: textContainer).contains(location) else { return false }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        return textStorage.attribute(.link, at: index, effectiveRange: nil) != nil
    }
}

struct HTMLText: UIViewRepresentable {
    let document: HTMLDocument
    let pageURL: URL
    let fontSize: CGFloat
    let allowsTextSelection: Bool
    @Environment(\.openURL) private var openURL
    @Environment(Settings.self) private var settings

    final class Coordinator: NSObject, UITextViewDelegate {
        var open: ((URL) -> Void)?
        var document: HTMLDocument?
        var pageURL: URL?
        var fontSize: CGFloat?

        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem,
                      defaultAction: UIAction) -> UIAction? {
            guard case let .link(url) = textItem.content else { return defaultAction }
            return UIAction { [weak self] _ in self?.open?(url) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> HTMLTextView {
        let view = Self.makeTextView()
        view.delegate = context.coordinator
        return view
    }

    static func makeTextView() -> HTMLTextView {
        let storage = NSTextStorage()
        let layout = HTMLLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: .zero)
        container.widthTracksTextView = true
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        let view = HTMLTextView(frame: .zero, textContainer: container)
        view.isEditable = false
        view.isSelectable = true
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: HTMLTextView, context: Context) {
        view.allowsTextSelection = allowsTextSelection
        let coordinator = context.coordinator
        coordinator.open = { [openURL] url in openURL(url) }
        let color = UIColor(settings.accentColor)
        view.tintColor = color
        view.linkTextAttributes = [.foregroundColor: color, .underlineStyle: NSUnderlineStyle.single.rawValue]
        // Replacing attributedText during unrelated SwiftUI updates loses the selection.
        guard coordinator.document !== document || coordinator.pageURL != pageURL ||
                coordinator.fontSize != fontSize else { return }
        coordinator.document = document
        coordinator.pageURL = pageURL
        coordinator.fontSize = fontSize
        view.attributedText = document.attributedText(pageURL: pageURL, fontSize: fontSize)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: HTMLTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }
}

struct HTMLView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            HTMLView(html: """
            <pre><code>if ready {
                start()
            }
            </code></pre>
            <p>Select this <strong>middle</strong> paragraph too.</p>
            <pre><code>print("second  block")</code></pre>
            <blockquote><ol start="3"><li>Third</li><li>Fourth</li></ol></blockquote>
            <p><a href="/~test"><strong>A &amp; B</strong></a><br>Another line</p>
            """)
            ScrollView {
                HTMLView(html: """
<blockquote>\n<p>In general, I’m skeptical of arguments saying that “such and such language community is arrogant, therefore Y”. It’s easy for an essay-writer or internet commenter to remember a small number of particular interactions with a particular group of people who happened to be advocating for the merits of some programming language over another, and incorrectly attribute this to a property of that programming language.</p>\n</blockquote>\n<p>Plus, of course, the trolls: There’s plenty of people on Reddit, for example, who are “advocating for Rust” in a way that makes Rust advocates seem unhinged, which is the point. Maybe some of them hate the language, but most of them are downvote trolls (“Look at me! Downvote me! <a href="#">LOOK!</a> AT! ME!”) riding a fad.</p>\n
""")
            }
            ScrollView {
                HTMLView(html: """
<p>I can sympathise with jgm’s desire for a simpler spec; modern Markdown is “more congealed than designed”, to misquote Douglas Adams. However, I’m pretty sure one of Markdown’s original design goals was to make good-looking, readable plain-text documents, ever-so-slightly constraining existing conventions so that they could make good-looking, readable rich-text documents too.</p>\n<blockquote>\n<p>To dramatically reduce ambiguities, we can remove the doubled character delimiters for strong emphasis. Instead, use a single _ for regular emphasis, and a single * for strong emphasis.</p>\n</blockquote>\n<p>The trouble is that in plain-text documents, people traditionally used <code>*</code> and <code>_</code> for level-one emphasis (read as “bold” and “underlined” respectively), but typographic tradition is that level-one emphasis is italic text. So “single for level-one emphasis, double for level-two emphasis” is the most natural, semantic translation.</p>\n<blockquote>\n<p>Shortcut references like [foo] would have to be disallowed (unless we were willing to force writers to escape all literal bracket characters).</p>\n</blockquote>\n<p>I don’t know how I missed it, but until this year I missed that shortcut references were even possible. I started off with long-form <code>[text](url)</code> references, which looked ugly and broke up the text, and eventually twigged to <code>[text][tag]</code> references which still look weird to people who don’t know Markdown (or people who haven’t seen that syntax before). Just being able to write <code>[text]</code> in running prose marks that text as special without overly distracting the reader, and if the next paragraph (or something at the end of the document) says <code>[text]: http://example.com</code> the association should hopefully be plain.</p>\n<blockquote>\n<p>Since we have fenced code blocks, we don’t need indented code blocks.</p>\n</blockquote>\n<p>Fenced-code blocks are weird and ugly unless you’re already familiar with Markdown, while indenting is a clear visual delimiter.</p>\n<blockquote>\n<p>Instead of passing through raw HTML, we should introduce a special syntax that allows passing through raw content of any format.</p>\n</blockquote>\n<p>I can appreciate this from a technical standpoint (it’s a simple rule that solves a whole class of problems!) but even without raw HTML support, Markdown is pretty heavily tied to the HTML document model. Consider Asciidoc, which is basically Markdown but for the DocBook XML document model instead. There’s definitely similarities to Markdown, but the differences run much, much deeper than just what kind of raw content pass-through is allowed.</p>\n<blockquote>\n<p>We should require a blank line between paragraph text and a list. Always.</p>\n</blockquote>\n<p>This also is an excellent technical opinion, but click through to the OP and look at the examples of the new syntax and tell me whether either of them look pleasing.</p>\n<blockquote>\n<p>Introduce a syntax for an attribute specification.</p>\n</blockquote>\n<p>This definitely makes Markdown more flexible, but doesn’t make it any prettier to read. Also, if anything it ties Markdown even closer to the HTML document model.</p>\n<p>Overall, these changes would move Markdown further from being a plain-text prettifier, and closer towards being a Huffman-optimized encoding of HTML. That’s not a <em>bad</em> thing, and certainly it seems to be what most people who use Markdown actually want, but it’s quite different from Markdown’s original goals.</p>\n<p>When the CommonMark first began (as “Standard Markdown”), they tried to get John Gruber involved, but as I recall he refused to take part and told them not to use the name “Markdown”. I felt he was being a jerk, but having thought about it, I wonder if maybe he felt a bit like <a href=\"http://www.ultratechnology.com/moore4th.htm\" rel=\"nofollow\">Chuck Moore about ANSI Forth</a>, that the real value was the idea of a hastily-written script that took something human-friendly and made it computer-friendly, and making a set-in-stone Standard with Conformance Tests would be the exact opposite of Gruber’s idea of Markdown, no matter how compatible it was to his script. I imagine something like <a href=\"https://en.wikipedia.org/wiki/ABC_notation\" rel=\"nofollow\">ABC notation</a> is much closer, despite being entirely unrelated.</p>\n
""")
            }
            ScrollView {
                HTMLView(html: """
<p>Here’s an edge case that breaks this grammar:</p>\n<pre><code>**Bold and *Italic***\n</code></pre>\n<p>which renders as <strong>Bold and <em>Italic</em></strong> using Lobsters’ Markdown renderer</p>\n
""")
            }
            
            ScrollView {
                HTMLView(html: """
                <p>Hey folks,</p>\n<p>Lobsters launched 10 years ago today.</p>\n<p>In that time our community of 15,013 users\nhave submitted 87,530 stories,\nwritten 381,460 comments,\nand cast 2,536,117 votes.\nThere are some nice graphs over at <a href=\"https://lobste.rs/stats\" rel=\"ugc\">/stats</a>.</p>\n<p>Previously:\n<a href=\"https://lobste.rs/s/rxmopc/lobsters_is_1_year_old_today\" rel=\"ugc\">2013</a>\n<a href=\"https://lobste.rs/s/9fcuzc/happy_birthday_lobste_rs\" rel=\"ugc\">2016</a>\n<a href=\"https://lobste.rs/s/mazaum/happy_5th_anniversary_lobsters\" rel=\"ugc\">2017</a>\n<a href=\"https://lobste.rs/s/cgtc2w/happy_7th_anniversary_lobsters\" rel=\"ugc\">2019</a>\n<a href=\"https://lobste.rs/s/orrpdv/lobsters_launched_8_years_ago_today\" rel=\"ugc\">2020</a>\n<a href=\"https://lobste.rs/s/idj3tm/lobsters_is_nine_today\" rel=\"ugc\">2021</a></p>\n<p>For the occasion you might look back at the <a href=\"https://lobste.rs/top/1y\" rel=\"ugc\">top stories</a> of the year or <a href=\"https://lobste.rs/top/10y\" rel=\"ugc\">decade</a>,\nor review the <a href=\"https://lobste.rs/upvoted/comments\" rel=\"ugc\">comments</a>\nand <a href=\"https://lobste.rs/upvoted/stories\" rel=\"ugc\">stories</a> you’ve upvoted. What were your favorites?</p>\n
                """)
            }
            
            // https://lobste.rs/s/f5dt41/pip_has_dropped_support_for_python_2#c_ke2hvl
            ScrollView {
                HTMLView(html: """
<p>Python 2 support has been dropped by <del>pip</del> the Python Packaging Authority (PyPA) at the Python Packaging Index (PyPI), which is the default configuration for every distribution of pip I’m aware of. If you have critical dependencies on Python 2 packages and are unwilling to migrate to Python 3, set up your own package index <del>or pull the libraries you depend on directly into the vcs for your legacy project</del> (which is definitely more work than migrating to Python 3, but <em>is</em> a choice you have).</p>\n<p>Another easier alternative would be to pull the libraries you depend on directly into the vcs for your legacy project.</p>\n
""")
            }
            
            ScrollView {
                HTMLView(html: """
<p>I’ve been down a parallel road to this - the Control key has enough of an established usage for me when using the shell (which features in ~80%  of my computer time) that I don’t see why I’d want to overload it as a gui shortcut key when Alt is sitting there largely unused).</p>\n<p>The article doesn’t mention Firefox (possibly because the author doesn’t use it). If it doesn’t use the Gtk settings - I haven’t checked, because I didn’t know about them (thanks!) - you can switch it from  Control to Alt by changing the “ui.key.accelKey” preference to 18.  I do this by dropping a <code>user.js</code> file in my profile directory containing the line</p>\n<pre><code>user_pref(\"ui.key.accelKey\", 18); # use Alt instead of Ctrl\n</code></pre>\n
""")
            }
            ScrollView {
                HTMLView(html: """
<p>I’ve seen a few around, but haven’t found the time to test any of them to see how well they work.</p>\n<ul>\n<li><a href=\"https://github.com/stsquad/emacs_chrome\" rel=\"nofollow\">https://github.com/stsquad/emacs_chrome</a></li>\n<li><a href=\"https://github.com/GhostText/GhostText\" rel=\"nofollow\">https://github.com/GhostText/GhostText</a></li>\n<li><a href=\"https://github.com/asamuzaK/withExEditor\" rel=\"nofollow\">https://github.com/asamuzaK/withExEditor</a></li>\n</ul>\n
""")
            }
            ScrollView {
                HTMLView(html: """
  <p>Here’s a <a href="https://github.com/cli/cli/blob/trunk/docs/gh-vs-hub.md" rel="ugc">comparison</a> of the new GitHub CLI (<code>gh</code>) against the existing unofficial CLI <a href="https://github.com/github/hub" rel="ugc"><code>hub</code></a>.</p>
""")
            }
            ScrollView {
                HTMLView(html: """
    <p>You might have heard of <a href="https://github.com/mawww/kakoune" rel="ugc">kakoune</a> and how it’s a bit like vim, except that verb and <a href="https://google.com"><em>obj</em><code>e</code><strike>c</strike><del>t</del></a> are reversed. One interesting and rarely-mentioned <a href="#"><em>c</em><strong>o</strong>nsequence</a> is that you can do <a href="#">m<strike>an</strike>ipulation</a> that is very close to what is described in the <a href="http://doc.cat-v.org/bell_labs/structural_regexps/se.pdf" rel="ugc">structural regexp</a> document. <a href="#"><strong>Bold and <em>Italic</em></strong></a></p>
                        <p>Consider this hypothetical structural regex <code>y/".*"/ y/’.*’/ x/[a-zA-Z0-9]+/ g/n/ v/../ c/num/</code> that they describe. Put simply, it is supposed to change each variable named <code>n</code> into <code>num</code> while being careful not to do so in strings (in <code>\n</code> for example).</p>
                        <p>This exact processing can be done interactively in kakoune with the following key sequence: <code>S".*"&lt;ret&gt;S'.*'&lt;ret&gt;s[a-z-A-Z0-9]+&lt;ret&gt;&lt;a-k&gt;n&lt;ret&gt;&lt;a-K&gt;..&lt;ret&gt;cnum&lt;esc&gt;</code></p>
                        <p>It looks cryptic, but it’s a sequence of the following operations:</p>
                        <ol>
                         <li> <code>S".*"&lt;ret&gt;</code> : split the current selection into multiple, such that the patterns <code>".*"</code> are not selected anymore</li>
                         <li> <code>S'.*'&lt;ret&gt;</code> : same, but with <code>'.*'</code> </li>
                         <li> <code>s[a-z-A-Z0-9]+&lt;ret&gt;</code> : select all alphanumeric words from the current selections</li>
                         <li> <code>&lt;a-k&gt;n&lt;ret&gt;</code> : keep only the selections that contain a <code>n</code> </li>
                         <li> <code>&lt;a-K&gt;..&lt;ret&gt;</code> : exclude all selections that contain 2 or more characters</li>
                         <li> <code>cnum&lt;esc&gt;</code> : replace each selection with <code>num</code> </li>
                        </ol>
                        <p>And the nice thing about being interactive is that you don’t have to think up the entire command at once. You can simply do it progressively and see that your selections are narrowing down to exactly what you want to change.</p>
    """)
            }
        }
        .previewLayout(.sizeThatFits)
        .modelContainer(PersistenceControllerV2.preview.container)
        .environment(SettingsV2())
    }
}
