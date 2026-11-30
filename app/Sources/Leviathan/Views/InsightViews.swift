import SwiftUI

/// Blame: per-line authorship with an age heatmap.
struct BlameView: View {
    let store: RepoStore
    let file: String

    var body: some View {
        VStack(spacing: 0) {
            InsightHeader(store: store, title: "Blame", file: file)
            if let b = store.blame {
                let model = BlameModel(b)
                CodeView(document: model.document, version: AnyHashable([AnyHashable(file), AnyHashable(b.lines), AnyHashable(b.hunks)]), onGutterClick: { line in
                    if let h = model.hunk(forLine: line) { store.jumpToCommit(h.id) }
                })
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

struct BlameModel {
    let result: BlameResult
    private let lineToHunk: [Int]
    private let minTime: Int64
    private let maxTime: Int64

    init(_ r: BlameResult) {
        result = r
        var map = Array(repeating: -1, count: r.lines.count)
        for (hi, h) in r.hunks.enumerated() {
            for l in h.startLine..<(h.startLine + h.lineCount) where l - 1 < map.count && l >= 1 {
                map[l - 1] = hi
            }
        }
        lineToHunk = map
        minTime = r.hunks.map(\.time).min() ?? 0
        maxTime = r.hunks.map(\.time).max() ?? 1
    }

    func hunk(forLine i: Int) -> BlameHunk? {
        guard i < lineToHunk.count, lineToHunk[i] >= 0 else { return nil }
        return result.hunks[lineToHunk[i]]
    }

    func index(of h: BlameHunk) -> Int { result.hunks.firstIndex(of: h) ?? 0 }

    /// Blame as a selectable code document: author / age / summary in the gutter at
    /// each hunk start (click it to show the commit), age heat stripe, line numbers.
    var document: CodeDocument {
        var lines: [CodeLine] = []
        for i in 0..<result.lines.count {
            let h = hunk(forLine: i)
            let start = h.map { $0.startLine == i + 1 } ?? false
            lines.append(CodeLine(
                text: result.lines[i],
                spans: result.spans?[safe: i],
                background: h.map { index(of: $0) % 2 == 0 ? nil : NSColor.labelColor.withAlphaComponent(0.035) } ?? nil,
                gutter: start ? [h!.author, Fmt.ago(h!.time), h!.summary, "\(i + 1)"] : ["", "", "", "\(i + 1)"],
                stripe: h.map { NSColor(heat($0.time)) },
                rule: start && i > 0))
        }
        let ui = NSFont.systemFont(ofSize: 11)
        return CodeDocument(lines: lines, columns: [
            GutterColumn(width: 90, alignment: .left, font: ui, color: .labelColor),
            GutterColumn(width: 62, alignment: .left, font: ui),
            GutterColumn(width: 120, alignment: .left, font: ui),
            DiffContent.numberColumn(result.lines.count),
        ], stripeWidth: 3)
    }

    /// Recent changes glow warm, older ones fade to cool.
    func heat(_ t: Int64) -> Color {
        let span = Double(max(maxTime - minTime, 1))
        let f = Double(t - minTime) / span
        return Color(hue: 0.62 - 0.55 * f, saturation: 0.75, brightness: 0.95).opacity(0.35 + 0.65 * f)
    }
}

/// File history: every commit that touched a file, with its diff.
struct HistoryView: View {
    let store: RepoStore
    let file: String
    @AppStorage("diffSplit") private var split = false

    var body: some View {
        VStack(spacing: 0) {
            InsightHeader(store: store, title: "History", file: file)
            HSplitView {
                List(store.history, selection: Binding(get: { store.historySelection }, set: { if let id = $0 { store.selectHistory(id, file: file) } })) { e in
                    HStack(spacing: 8) {
                        Avatar(name: e.author, email: e.email, size: 22)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(e.summary).lineLimit(1)
                            Text("\(e.author) · \(Fmt.ago(e.time)) · \(e.shortId)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .tag(e.id)
                    .contextMenu {
                        Button("Show Commit in Graph") { store.jumpToCommit(e.id) }
                        Button("Copy SHA") { store.copy(e.id) }
                    }
                }
                .frame(minWidth: 240, idealWidth: 300, maxWidth: 420)
                DiffContent(store: store, diff: store.historySelection == nil ? nil : store.diff, source: nil, split: split)
                    .frame(minWidth: 300)
            }
        }
    }
}

struct InsightHeader: View {
    let store: RepoStore
    let title: String
    let file: String

    var body: some View {
        HStack(spacing: 10) {
            Button { store.center = .graph } label: { Label("Graph", systemImage: "chevron.left") }
                .keyboardShortcut(.escape, modifiers: [])
            Text(title).font(.headline)
            Text(file).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            Spacer()
            if title == "Blame" {
                Button("File History") { store.openHistory(file) }
            } else {
                Button("Blame") { store.openBlame(file) }
            }
            Button("Open File") { store.openFile(file) }
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }
}
