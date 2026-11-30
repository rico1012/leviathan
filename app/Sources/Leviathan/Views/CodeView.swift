import AppKit
import SwiftUI

// A read-only, selectable code view (NSTextView) used for diffs and blame.
// Text is one document, so selections can span any number of lines; line numbers,
// +/- markers and blame info live in a gutter (a ruler view) and are never copied.

struct CodeLine {
    enum Kind: Equatable { case code, header(Int), filler }
    var kind: Kind = .code
    var text: String = ""
    var spans: [SyntaxSpan]? = nil
    var dim = false
    var background: NSColor? = nil
    var gutter: [String] = []
    var gutterColors: [NSColor?] = []
    var stripe: NSColor? = nil
    var rule = false
}

struct GutterColumn {
    var width: CGFloat
    var alignment: NSTextAlignment = .right
    var font: NSFont = .monospacedSystemFont(ofSize: 11, weight: .regular)
    var color: NSColor = .secondaryLabelColor
}

struct CodeDocument {
    var lines: [CodeLine]
    var columns: [GutterColumn]
    var stripeWidth: CGFloat = 0
}

enum CodeMetrics {
    static let font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
    static let bold = NSFont.monospacedSystemFont(ofSize: 12, weight: .semibold)
    static let headerFont = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
    static let lineHeight: CGFloat = 18
    static let headerHeight: CGFloat = 26
}

private extension NSAttributedString.Key {
    static let codeLine = NSAttributedString.Key("leviathan.codeLine")
}

// MARK: - AppKit views

final class CodeTextView: NSTextView {
    var document = CodeDocument(lines: [], columns: [])

    func lineIndex(atChar i: Int) -> Int? {
        guard let ts = textStorage, i < ts.length else { return nil }
        return ts.attribute(.codeLine, at: i, effectiveRange: nil) as? Int
    }

    /// Calls `body(line, rect)` for every visible line, `rect` in this view's coordinates.
    func forEachLine(in rect: NSRect, _ body: (Int, NSRect) -> Void) {
        withoutActuallyEscaping(body) { body in forEachLineEscaping(in: rect, body) }
    }

    private func forEachLineEscaping(in rect: NSRect, _ body: @escaping (Int, NSRect) -> Void) {
        guard let lm = layoutManager, let tc = textContainer else { return }
        let origin = textContainerOrigin
        let local = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        let glyphs = lm.glyphRange(forBoundingRect: local, in: tc)
        lm.enumerateLineFragments(forGlyphRange: glyphs) { lineRect, _, _, range, _ in
            let c = lm.characterIndexForGlyph(at: range.location)
            if let i = self.lineIndex(atChar: c) { body(i, lineRect.offsetBy(dx: origin.x, dy: origin.y)) }
        }
    }

    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        forEachLine(in: rect) { i, r in
            let line = document.lines[i]
            let full = NSRect(x: rect.minX, y: r.minY, width: rect.width, height: r.height)
            if let bg = line.background { bg.setFill(); full.fill(using: .sourceOver) }
            if line.rule {
                NSColor.separatorColor.setFill()
                NSRect(x: rect.minX, y: r.minY, width: rect.width, height: 1).fill(using: .sourceOver)
            }
        }
    }

    /// Copy only the code: drop hunk headers and filler lines from the selection.
    override func copy(_ sender: Any?) {
        guard let ts = textStorage else { return super.copy(sender) }
        var parts: [String] = []
        for value in selectedRanges {
            let range = value.rangeValue
            guard range.length > 0 else { continue }
            var kept: [String] = []
            (ts.string as NSString).enumerateSubstrings(in: range, options: [.byLines]) { s, sub, _, _ in
                guard let s else { return }
                if let i = self.lineIndex(atChar: sub.location), self.document.lines[i].kind != .code { return }
                kept.append(s)
            }
            parts.append(kept.joined(separator: "\n"))
        }
        guard !parts.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(parts.joined(separator: "\n"), forType: .string)
    }
}

final class GutterView: NSRulerView {
    weak var codeView: CodeTextView?
    var onClick: ((Int) -> Void)?

    override var isFlipped: Bool { true }

    override func drawHashMarksAndLabels(in rect: NSRect) {
        guard let tv = codeView else { return }
        NSColor.textBackgroundColor.setFill()
        bounds.fill()
        let doc = tv.document
        let visible = tv.visibleRect
        tv.forEachLine(in: visible) { i, r in
            let line = doc.lines[i]
            let y = convert(NSPoint(x: 0, y: r.minY), from: tv).y
            let row = NSRect(x: 0, y: y, width: bounds.width, height: r.height)
            if let bg = line.background { bg.setFill(); row.fill(using: .sourceOver) }
            if line.rule {
                NSColor.separatorColor.setFill()
                NSRect(x: 0, y: y, width: bounds.width, height: 1).fill(using: .sourceOver)
            }
            var x: CGFloat = 6
            for (c, col) in doc.columns.enumerated() {
                defer { x += col.width + 6 }
                guard c < line.gutter.count, !line.gutter[c].isEmpty else { continue }
                let style = NSMutableParagraphStyle()
                style.alignment = col.alignment
                style.lineBreakMode = .byTruncatingTail
                let color = (c < line.gutterColors.count ? line.gutterColors[c] : nil) ?? col.color
                let attrs: [NSAttributedString.Key: Any] = [.font: col.font, .foregroundColor: color, .paragraphStyle: style]
                let h = col.font.ascender - col.font.descender
                (line.gutter[c] as NSString).draw(
                    with: NSRect(x: x, y: y + (r.height - h) / 2, width: col.width, height: h + 2),
                    options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: attrs)
            }
            if doc.stripeWidth > 0, let s = line.stripe {
                s.setFill()
                NSRect(x: bounds.width - doc.stripeWidth - 4, y: y, width: doc.stripeWidth, height: r.height).fill()
            }
        }
        NSColor.separatorColor.setFill()
        NSRect(x: bounds.width - 1, y: rect.minY, width: 1, height: rect.height).fill()
    }

    override func mouseDown(with event: NSEvent) {
        guard let tv = codeView else { return }
        // Without a click action the gutter behaves like the start of each line:
        // clicking and dragging there selects whole lines.
        guard let onClick else {
            window?.makeFirstResponder(tv)
            return tv.mouseDown(with: event)
        }
        let p = tv.convert(event.locationInWindow, from: nil)
        var hit: Int?
        tv.forEachLine(in: NSRect(x: 0, y: p.y, width: tv.bounds.width, height: 1)) { i, r in
            if r.minY <= p.y && p.y < r.maxY { hit = i }
        }
        if let hit { onClick(hit) }
    }

    override func resetCursorRects() {
        if onClick != nil { addCursorRect(bounds, cursor: .pointingHand) }
    }
}

final class CodeScrollView: NSScrollView {
    let textView: CodeTextView
    let gutter: GutterView
    private var accessories: [NSView] = []
    private var contentWidth: CGFloat = 0
    /// AppKit shifts the clip view when the gutter is tiled in; keep the code at the
    /// left edge until the user scrolls sideways themselves.
    private var pinLeft = true

    override func scrollWheel(with event: NSEvent) {
        if abs(event.scrollingDeltaX) > abs(event.scrollingDeltaY) { pinLeft = false }
        super.scrollWheel(with: event)
    }

    private func pin() {
        guard pinLeft, contentView.bounds.origin.x != 0 else { return }
        contentView.scroll(to: NSPoint(x: 0, y: contentView.bounds.origin.y))
        reflectScrolledClipView(contentView)
    }

    init() {
        let storage = NSTextStorage()
        let layout = NSLayoutManager()
        layout.allowsNonContiguousLayout = true
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        container.widthTracksTextView = false
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        textView = CodeTextView(frame: .zero, textContainer: container)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 10, height: 0)
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = false
        textView.selectedTextAttributes = [.backgroundColor: NSColor.selectedTextBackgroundColor]
        gutter = GutterView(scrollView: nil, orientation: .verticalRuler)
        super.init(frame: .zero)
        gutter.scrollView = self
        gutter.clientView = textView
        gutter.codeView = textView
        documentView = textView
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        drawsBackground = true
        backgroundColor = .textBackgroundColor
        automaticallyAdjustsContentInsets = false
        contentInsets = NSEdgeInsetsZero
        wantsLayer = true
        layer?.masksToBounds = true
        verticalRulerView = gutter
        hasVerticalRuler = true
        rulersVisible = true
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    required init?(coder: NSCoder) { fatalError() }

    @objc private func scrolled() { gutter.needsDisplay = true }

    func load(_ doc: CodeDocument, accessory: ((Int) -> AnyView?)?, onGutterClick: ((Int) -> Void)?) {
        accessories.forEach { $0.removeFromSuperview() }
        accessories = []
        // Build header accessories first so their headers can leave room for them.
        var hosted: [Int: NSHostingView<AnyView>] = [:]
        for (i, line) in doc.lines.enumerated() {
            if case .header(let h) = line.kind, let view = accessory?(h) {
                let host = NSHostingView(rootView: view)
                host.setFrameSize(host.fittingSize)
                hosted[i] = host
            }
        }
        textView.document = doc
        let advance = ("M" as NSString).size(withAttributes: [.font: CodeMetrics.font]).width
        let longest = doc.lines.map { $0.text.count + $0.text.filter { $0 == "\t" }.count * 3 }.max() ?? 0
        let indent = hosted.values.map { $0.frame.width + 12 }.max() ?? 0
        let headerChars = doc.lines.filter { if case .header = $0.kind { return true } else { return false } }.map(\.text.count).max() ?? 0
        contentWidth = max(CGFloat(longest) * advance, indent + CGFloat(headerChars) * advance)
        textView.textStorage?.setAttributedString(Self.attributed(doc, indents: hosted.mapValues { $0.frame.width + 12 }))
        let columns = doc.columns.reduce(CGFloat(6)) { $0 + $1.width + 6 }
        gutter.ruleThickness = columns + (doc.stripeWidth > 0 ? doc.stripeWidth + 8 : 4)
        gutter.onClick = onGutterClick
        window?.invalidateCursorRects(for: gutter)
        pinLeft = true
        tile()
        fit()
        contentView.scroll(to: .zero)
        reflectScrolledClipView(contentView)
        if let lm = textView.layoutManager, let tc = textView.textContainer {
            for (i, host) in hosted {
                guard let range = Self.charRange(ofLine: i, in: textView) else { continue }
                let glyphs = lm.glyphRange(forCharacterRange: NSRange(location: range.location, length: 0), actualCharacterRange: nil)
                let r = lm.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
                _ = tc
                host.setFrameOrigin(NSPoint(x: textView.textContainerOrigin.x, y: r.minY + textView.textContainerOrigin.y + (r.height - host.frame.height) / 2))
                textView.addSubview(host)
                accessories.append(host)
            }
        }
        gutter.needsDisplay = true
        textView.needsDisplay = true
    }

    private static func charRange(ofLine line: Int, in tv: CodeTextView) -> NSRange? {
        guard let ts = tv.textStorage else { return nil }
        var found: NSRange?
        ts.enumerateAttribute(.codeLine, in: NSRange(location: 0, length: ts.length)) { v, r, stop in
            if (v as? Int) == line { found = r; stop.pointee = true }
        }
        return found
    }

    /// Sizes the text view to its content, but never smaller than the visible area.
    func fit() {
        guard let lm = textView.layoutManager, let tc = textView.textContainer else { return }
        lm.ensureLayout(for: tc)
        let used = lm.usedRect(for: tc)
        let size = NSSize(width: max(contentWidth + 2 * textView.textContainerInset.width + 20, contentSize.width),
                          height: max(used.height + 24, contentSize.height))
        if textView.frame.size != size { textView.setFrameSize(size) }
    }

    override func tile() {
        super.tile()
        // AppKit leaves the clip view under the gutter here; move it beside it.
        if rulersVisible, let r = verticalRulerView, contentView.frame.minX < r.frame.maxX {
            let d = r.frame.maxX - contentView.frame.minX
            var f = contentView.frame
            f.origin.x += d
            f.size.width -= d
            contentView.frame = f
            if let h = horizontalScroller, !h.isHidden {
                var hf = h.frame
                hf.origin.x = max(hf.origin.x, r.frame.maxX)
                hf.size.width = f.width
                h.frame = hf
            }
        }
        fit()
        pin()
    }

    static func attributed(_ doc: CodeDocument, indents: [Int: CGFloat]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let natural = NSLayoutManager().defaultLineHeight(for: CodeMetrics.font)
        let naturalHeader = NSLayoutManager().defaultLineHeight(for: CodeMetrics.headerFont)
        let highlight = Prefs.highlight
        for (i, line) in doc.lines.enumerated() {
            let isHeader: Bool = { if case .header = line.kind { return true } else { return false } }()
            let height = isHeader ? CodeMetrics.headerHeight : CodeMetrics.lineHeight
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = height
            style.maximumLineHeight = height
            style.lineBreakMode = .byClipping
            if let indent = indents[i] { style.firstLineHeadIndent = indent; style.headIndent = indent }
            let font = isHeader ? CodeMetrics.headerFont : CodeMetrics.font
            let base: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: isHeader || line.dim ? NSColor.secondaryLabelColor : NSColor.labelColor,
                .paragraphStyle: style,
                .baselineOffset: (height - (isHeader ? naturalHeader : natural)) / 2,
                .codeLine: i,
            ]
            let start = out.length
            if highlight, let spans = line.spans, !line.dim {
                for s in spans {
                    var a = base
                    if let c = Syntax.nsColors[s.cat] { a[.foregroundColor] = c }
                    if s.cat == 5 { a[.font] = CodeMetrics.bold }
                    out.append(NSAttributedString(string: s.text.replacingOccurrences(of: "\t", with: "    "), attributes: a))
                }
            } else {
                out.append(NSAttributedString(string: line.text.replacingOccurrences(of: "\t", with: "    "), attributes: base))
            }
            // Strip stray newlines inside a line so one CodeLine is always one paragraph.
            let added = NSRange(location: start, length: out.length - start)
            out.mutableString.replaceOccurrences(of: "\n", with: " ", options: [], range: added)
            if i < doc.lines.count - 1 { out.append(NSAttributedString(string: "\n", attributes: base)) }
        }
        return out
    }
}

/// Two code views side by side with locked scrolling (split diff).
final class SplitCodeContainer: NSView {
    let left = CodeScrollView()
    let right = CodeScrollView()
    private let divider = NSBox()
    private var syncing = false

    override init(frame: NSRect) {
        super.init(frame: frame)
        divider.boxType = .separator
        left.hasVerticalScroller = false
        [left, divider, right].forEach(addSubview)
        for (a, b) in [(left, right), (right, left)] {
            NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: a.contentView, queue: .main) { [weak self, weak a, weak b] _ in
                MainActor.assumeIsolated {
                    guard let self, let a, let b, !self.syncing else { return }
                    self.syncing = true
                    b.contentView.scroll(to: a.contentView.bounds.origin)
                    b.reflectScrolledClipView(b.contentView)
                    self.syncing = false
                }
            }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        let half = floor(bounds.width / 2)
        left.frame = NSRect(x: 0, y: 0, width: half, height: bounds.height)
        divider.frame = NSRect(x: half, y: 0, width: 1, height: bounds.height)
        right.frame = NSRect(x: half + 1, y: 0, width: bounds.width - half - 1, height: bounds.height)
    }
}

// MARK: - SwiftUI wrappers

struct CodeView: NSViewRepresentable {
    let document: CodeDocument
    /// Changes whenever the content does; avoids rebuilding the text on every SwiftUI update.
    let version: AnyHashable
    var accessory: ((Int) -> AnyView?)? = nil
    var onGutterClick: ((Int) -> Void)? = nil

    final class Coordinator { var version: AnyHashable? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> CodeScrollView { CodeScrollView() }

    func updateNSView(_ view: CodeScrollView, context: Context) {
        let v = AnyHashable([version, AnyHashable(Prefs.highlight)])
        guard context.coordinator.version != v else { return }
        let reset = context.coordinator.version != nil
        context.coordinator.version = v
        _ = reset
        view.load(document, accessory: accessory, onGutterClick: onGutterClick)
    }
}

struct SplitCodeView: NSViewRepresentable {
    let left: CodeDocument
    let right: CodeDocument
    let version: AnyHashable
    var accessory: ((Int) -> AnyView?)? = nil

    final class Coordinator { var version: AnyHashable? }
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> SplitCodeContainer { SplitCodeContainer() }

    func updateNSView(_ view: SplitCodeContainer, context: Context) {
        let v = AnyHashable([version, AnyHashable(Prefs.highlight)])
        guard context.coordinator.version != v else { return }
        context.coordinator.version = v
        view.left.load(left, accessory: accessory, onGutterClick: nil)
        view.right.load(right, accessory: nil, onGutterClick: nil)
    }
}
