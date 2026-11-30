import SwiftUI

private let rowHeight: CGFloat = 28
private let laneWidth: CGFloat = 16
private let maxLanes = 18

struct GraphView: View {
    let store: RepoStore
    @FocusState private var focused: Bool

    var body: some View {
        let showGraph = store.searchIDs == nil
        let lanes = min(max(store.maxWidth, 1), maxLanes)
        let graphWidth = showGraph ? CGFloat(lanes) * laneWidth + 12 : 0

        GeometryReader { geo in
        // Drop secondary columns as the pane narrows so the message stays readable.
        let cols = Columns(width: geo.size.width - graphWidth)
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                Text("Branch / Tag").frame(width: cols.refs, alignment: .leading).padding(.leading, 10)
                Text("Graph").frame(width: max(graphWidth, showGraph ? 50 : 0), alignment: .leading).opacity(showGraph ? 1 : 0)
                Text("Commit Message").frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 8)
                if cols.author { Text("Author").frame(width: 120, alignment: .leading) }
                if cols.date { Text("Date").frame(width: 80, alignment: .leading) }
                if cols.sha { Text("SHA").frame(width: 66, alignment: .leading) }
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
            .frame(height: 26)
            .background(.bar)
            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        if showGraph, let st = store.status, st.isDirty {
                            WIPRow(store: store, status: st, graphWidth: graphWidth, column: store.headRow?.column ?? 0, refsWidth: cols.refs)
                                .id("WIP")
                        }
                        ForEach(store.visibleRows) { row in
                            CommitRow(row: row, selected: store.selection == .commit(row.id), showGraph: showGraph, graphWidth: graphWidth, lanes: lanes, cols: cols)
                                .id(row.id)
                                .onTapGesture {
                                    focused = true
                                    store.selectCommit(row.id)
                                }
                                .contextMenu { CommitMenu(store: store, row: row) }
                        }
                        if store.hasMore, showGraph {
                            Button("Load more commits") { store.loadMore() }
                                .padding()
                        }
                    }
                }
                .onChange(of: store.scrollTarget) { _, target in
                    guard let target else { return }
                    withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(target, anchor: .center) }
                    store.scrollTarget = nil
                }
            }
            .focusable()
            .focused($focused)
            .focusEffectDisabled()
            .onKeyPress(.upArrow) { store.moveSelection(-1); return .handled }
            .onKeyPress(.downArrow) { store.moveSelection(1); return .handled }
        }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }
}

struct WIPRow: View {
    let store: RepoStore
    let status: StatusInfo
    let graphWidth: CGFloat
    let column: Int
    var refsWidth: CGFloat = 160

    var body: some View {
        HStack(spacing: 0) {
            Spacer().frame(width: refsWidth + 10)
            Canvas { ctx, size in
                let x = CGFloat(column) * laneWidth + laneWidth / 2 + 6
                let mid = size.height / 2
                var line = Path()
                line.move(to: CGPoint(x: x, y: mid + 7))
                line.addLine(to: CGPoint(x: x, y: size.height))
                ctx.stroke(line, with: .color(.secondary), style: StrokeStyle(lineWidth: 2, dash: [3, 3]))
                let r = CGRect(x: x - 7, y: mid - 7, width: 14, height: 14)
                ctx.stroke(Path(ellipseIn: r), with: .color(.secondary), style: StrokeStyle(lineWidth: 2, dash: [3, 2]))
            }
            .frame(width: graphWidth)
            HStack(spacing: 10) {
                Text("// WIP").font(.system(size: 12, weight: .semibold, design: .monospaced)).foregroundStyle(.secondary)
                if !status.unstaged.isEmpty { Label("\(status.unstaged.count)", systemImage: "pencil").foregroundStyle(Palette.modified) }
                if !status.staged.isEmpty { Label("\(status.staged.count)", systemImage: "checkmark.circle").foregroundStyle(Palette.added) }
                if !status.conflicted.isEmpty { Label("\(status.conflicted.count)", systemImage: "exclamationmark.triangle").foregroundStyle(Palette.removed) }
            }
            .font(.system(size: 12))
            .padding(.leading, 8)
            Spacer()
        }
        .frame(height: rowHeight)
        .contentShape(Rectangle())
        .rowHighlight(selected: store.selection == .wip)
        .onTapGesture { store.selectWIP() }
    }
}

struct CommitRow: View {
    let row: GraphRow
    let selected: Bool
    let showGraph: Bool
    let graphWidth: CGFloat
    let lanes: Int
    var cols = Columns(width: 2000)

    var body: some View {
        HStack(spacing: 0) {
            RefPills(refs: row.refs, color: Palette.lane(row.color))
                .frame(width: cols.refs, alignment: .leading)
                .padding(.leading, 10)
            if showGraph {
                GraphCell(row: row)
                    .frame(width: graphWidth, height: rowHeight)
                    .clipped()
            }
            Text(row.summary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 8)
            if cols.author { Text(row.author).lineLimit(1).foregroundStyle(.secondary).frame(width: 120, alignment: .leading) }
            if cols.date { Text(Fmt.ago(row.time)).lineLimit(1).foregroundStyle(.secondary).frame(width: 80, alignment: .leading) }
            if cols.sha { Text(row.shortId).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).frame(width: 66, alignment: .leading) }
        }
        .font(.system(size: 12.5))
        .frame(height: rowHeight)
        .contentShape(Rectangle())
        .rowHighlight(selected: selected)
    }
}

/// Combines a local branch and its remote counterpart into one pill.
struct RefPills: View {
    let refs: [RefLabel]
    let color: Color

    private struct Pill: Hashable {
        var name: String
        var local = false
        var remote = false
        var tag = false
        var head = false
        var current = false
    }

    private var pills: [Pill] {
        var out: [Pill] = []
        for r in refs {
            let display = r.kind == "remote" ? String(r.name.split(separator: "/", maxSplits: 1).last ?? Substring(r.name)) : r.name
            if r.kind != "tag", let i = out.firstIndex(where: { $0.name == display && !$0.tag }) {
                if r.kind == "remote" { out[i].remote = true } else { out[i].local = true }
                out[i].current = out[i].current || r.isCurrent
                continue
            }
            var p = Pill(name: r.kind == "remote" ? r.name : display)
            switch r.kind {
            case "local": p.local = true; p.name = display
            case "remote": p.remote = true; p.name = display
            case "tag": p.tag = true
            default: p.head = true
            }
            p.current = r.isCurrent
            out.append(p)
        }
        return out
    }

    var body: some View {
        let all = pills
        HStack(spacing: 4) {
            if let first = all.first { pill(first) }
            if all.count > 1 {
                Text("+\(all.count - 1)")
                    .font(.system(size: 10, weight: .bold))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().fill(color.opacity(0.25)))
                    .help(all.dropFirst().map(\.name).joined(separator: "\n"))
            }
        }
    }

    private func pill(_ p: Pill) -> some View {
        HStack(spacing: 3) {
            if p.current { Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)) }
            if p.tag { Image(systemName: "tag.fill").font(.system(size: 8)) }
            if p.head { Image(systemName: "scope").font(.system(size: 8)) }
            Text(p.name).lineLimit(1).truncationMode(.middle)
            if p.local { Image(systemName: "laptopcomputer").font(.system(size: 8)) }
            if p.remote { Image(systemName: "cloud.fill").font(.system(size: 8)) }
        }
        .font(.system(size: 11, weight: p.current ? .bold : .medium))
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(p.tag ? 0.18 : 0.30)))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(color.opacity(0.8), lineWidth: p.current ? 1.2 : 0))
        .help(p.name)
    }
}

struct GraphCell: View {
    let row: GraphRow

    var body: some View {
        let avatar = Prefs.avatars ? AvatarStore.shared.image(for: row.email) : nil
        Canvas { ctx, size in
            let h = size.height
            let mid = h / 2
            func x(_ c: Int) -> CGFloat { CGFloat(c) * laneWidth + laneWidth / 2 + 6 }
            func segment(_ e: Edge, _ y0: CGFloat, _ y1: CGFloat) {
                var p = Path()
                let a = CGPoint(x: x(e.from), y: y0)
                let b = CGPoint(x: x(e.to), y: y1)
                p.move(to: a)
                if e.from == e.to {
                    p.addLine(to: b)
                } else {
                    let dy = y1 - y0
                    p.addCurve(to: b, control1: CGPoint(x: a.x, y: y0 + dy * 0.75), control2: CGPoint(x: b.x, y: y1 - dy * 0.75))
                }
                ctx.stroke(p, with: .color(Palette.lane(e.color)), style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
            for e in row.top { segment(e, 0, mid) }
            for e in row.bottom { segment(e, mid, h) }

            let cx = x(row.column)
            let color = Palette.lane(row.color)
            if row.parents.count > 1 {
                let r = CGRect(x: cx - 4.5, y: mid - 4.5, width: 9, height: 9)
                ctx.fill(Path(ellipseIn: r), with: .color(color))
            } else if let avatar {
                let r = CGRect(x: cx - 9, y: mid - 9, width: 18, height: 18)
                ctx.drawLayer { layer in
                    layer.clip(to: Path(ellipseIn: r))
                    layer.draw(Image(nsImage: avatar), in: r)
                }
                ctx.stroke(Path(ellipseIn: r.insetBy(dx: -1, dy: -1)), with: .color(color), lineWidth: 2)
            } else {
                let r = CGRect(x: cx - 8, y: mid - 8, width: 16, height: 16)
                ctx.fill(Path(ellipseIn: r), with: .color(color))
                ctx.stroke(Path(ellipseIn: r), with: .color(.black.opacity(0.25)), lineWidth: 1)
                ctx.draw(Text(Fmt.initials(row.author).prefix(1)).font(.system(size: 9, weight: .heavy)).foregroundColor(.white), at: CGPoint(x: cx, y: mid))
            }
        }
    }
}

struct CommitMenu: View {
    let store: RepoStore
    let row: GraphRow

    var body: some View {
        let current = store.status?.branch ?? "HEAD"
        let branches = row.refs.filter { $0.kind == "local" && !$0.isCurrent }
        ForEach(branches, id: \.self) { b in
            if let info = store.refs?.local.first(where: { $0.name == b.name }) {
                Button("Check Out \(b.name)") { store.checkout(info) }
            }
        }
        Button("Check Out Commit (detached)") { store.checkoutCommit(row.id) }
        Button("Create Branch Here…") { store.newBranch(from: row.id) }
        Button("Create Tag Here…") { store.newTag(at: row.id) }
        Divider()
        ForEach(branches, id: \.self) { b in
            Button("Merge \(b.name) into \(current)") { store.merge(b.name) }
            Button("Rebase \(current) onto \(b.name)") { store.rebase(onto: b.name) }
        }
        Button("Interactive Rebase from Here…") { store.interactiveRebase(from: row) }
        Button("Cherry-pick Commit") { store.cherryPick(row.id) }
        Button("Revert Commit") { store.revert(row.id) }
        Menu("Reset \(current) to This Commit") {
            Button("Soft: keep all changes staged") { store.reset(row.id, mode: "soft") }
            Button("Mixed: keep working copy, unstage") { store.reset(row.id, mode: "mixed") }
            Button("Hard: discard all changes") { store.reset(row.id, mode: "hard") }
        }
        Divider()
        Button("Copy SHA") { store.copy(row.id) }
        Button("Copy Message") { store.copy(row.summary) }
    }
}

/// Which graph columns fit in the available width.
struct Columns {
    let refs: CGFloat
    let author: Bool
    let date: Bool
    let sha: Bool

    init(width: CGFloat) {
        refs = width < 620 ? 110 : 160
        author = width >= 700
        date = width >= 560
        sha = width >= 820
    }
}
