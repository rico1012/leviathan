import SwiftUI

private let rowHeight: CGFloat = 36
private let laneWidth: CGFloat = 26
private let lineWidth: CGFloat = 3
private let elbowRadius: CGFloat = 5
private let nodeRadius: CGFloat = 13
private let graphInset: CGFloat = 10
private func laneX(_ c: Int) -> CGFloat { CGFloat(c) * laneWidth + laneWidth / 2 + graphInset }
private let maxLanes = 18

struct GraphView: View {
    let store: RepoStore
    @FocusState private var focused: Bool

    var body: some View {
        let showGraph = store.searchIDs == nil
        let lanes = min(max(store.maxWidth, 1), maxLanes)
        let graphWidth = showGraph ? CGFloat(lanes) * laneWidth + graphInset * 2 : 0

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
                let x = laneX(column)
                let mid = size.height / 2
                var line = Path()
                line.move(to: CGPoint(x: x, y: mid + nodeRadius))
                line.addLine(to: CGPoint(x: x, y: size.height))
                ctx.stroke(line, with: .color(.secondary.opacity(0.8)), style: StrokeStyle(lineWidth: lineWidth, dash: [3, 4]))
                let r = CGRect(x: x - nodeRadius + 1, y: mid - nodeRadius + 1, width: 2 * nodeRadius - 2, height: 2 * nodeRadius - 2)
                ctx.stroke(Path(ellipseIn: r), with: .color(.secondary), style: StrokeStyle(lineWidth: 2, dash: [3, 2.5]))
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
            HStack(spacing: 0) {
                RefPills(refs: row.refs, color: Palette.lane(row.color))
                    .layoutPriority(1)
                if showGraph, !row.refs.isEmpty {
                    // Connector from the label to its commit, continued inside the graph cell.
                    Rectangle().fill(Palette.lane(row.color)).frame(height: 2).frame(minWidth: 6)
                }
            }
            .frame(width: cols.refs, alignment: .leading)
            .padding(.leading, 10)
            if showGraph {
                GraphCell(row: row, isHead: row.refs.contains { $0.isCurrent || $0.kind == "head" })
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
        .background(alignment: .leading) { band }
        .contentShape(Rectangle())
        .rowHighlight()
    }

    /// The branch-coloured band behind each commit: it starts at the commit's node
    /// and runs across the row, stronger when the row is selected.
    private var band: some View {
        let start = 10 + cols.refs + (showGraph ? laneX(row.column) : 0)
        let color = Palette.lane(row.color)
        return HStack(spacing: 0) {
            Color.clear.frame(width: start)
            UnevenRoundedRectangle(topLeadingRadius: (rowHeight - 6) / 2, bottomLeadingRadius: (rowHeight - 6) / 2)
                .fill(LinearGradient(colors: [color.opacity(selected ? 0.36 : 0.16), color.opacity(selected ? 0.22 : 0.05)],
                                     startPoint: .leading, endPoint: .trailing))
                .padding(.vertical, 3)
        }
        .allowsHitTesting(false)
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
                    .foregroundStyle(Color.black.opacity(0.82))
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                    .background(RoundedRectangle(cornerRadius: 4).fill(color.opacity(0.55)))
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
        .font(.system(size: 11, weight: p.current ? .bold : .semibold))
        .foregroundStyle(p.tag ? Color.primary : Color.black.opacity(0.82))
        .padding(.horizontal, 7)
        .frame(height: 22)
        .background(RoundedRectangle(cornerRadius: 4).fill(p.tag ? color.opacity(0.16) : color.opacity(p.current ? 1 : 0.78)))
        .overlay(RoundedRectangle(cornerRadius: 4).stroke(p.current ? Color.white.opacity(0.85) : color.opacity(p.tag ? 0.8 : 0), lineWidth: p.current ? 1.5 : 1))
        .help(p.name)
    }
}

struct GraphCell: View {
    let row: GraphRow
    var isHead = false

    var body: some View {
        let avatar = Prefs.avatars ? AvatarStore.shared.image(for: row.email) : nil
        Canvas { ctx, size in
            let h = size.height
            let mid = h / 2
            let bg = Color(nsColor: .textBackgroundColor)
            let style = StrokeStyle(lineWidth: lineWidth, lineCap: .round, lineJoin: .round)

            // Orthogonal elbows: straight along a lane, tight corner, straight across.
            // Joining a commit (top half) comes down the side lane and turns in.
            // Leaving a commit (bottom half) goes out sideways, then down the lane.
            func segment(_ e: Edge, _ y0: CGFloat, _ y1: CGFloat) {
                var p = Path()
                let a = CGPoint(x: laneX(e.from), y: y0)
                let b = CGPoint(x: laneX(e.to), y: y1)
                p.move(to: a)
                if abs(a.x - b.x) < 0.5 {
                    p.addLine(to: b)
                } else {
                    let verticalFirst = y0 == 0
                    let corner = verticalFirst ? CGPoint(x: a.x, y: b.y) : CGPoint(x: b.x, y: a.y)
                    let legIn = hypot(corner.x - a.x, corner.y - a.y)
                    let legOut = hypot(b.x - corner.x, b.y - corner.y)
                    let r = min(elbowRadius, legIn / 2, legOut / 2)
                    if r >= 1 {
                        p.addArc(tangent1End: corner, tangent2End: b, radius: r)
                    } else {
                        p.addLine(to: corner)
                    }
                    p.addLine(to: b)
                }
                ctx.stroke(p, with: .color(Palette.lane(e.color)), style: style)
            }
            let cx = laneX(row.column)
            let color = Palette.lane(row.color)

            // Connector from the branch label, underneath the lanes it crosses.
            if !row.refs.isEmpty {
                var p = Path()
                p.move(to: CGPoint(x: 0, y: mid))
                p.addLine(to: CGPoint(x: cx, y: mid))
                ctx.stroke(p, with: .color(color), lineWidth: 2)
            }

            // Pass-through lanes first, then the lines touching this commit on top.
            let touches = { (e: Edge) in e.from == row.column || e.to == row.column }
            for e in row.top where !touches(e) { segment(e, 0, mid) }
            for e in row.bottom where !touches(e) { segment(e, mid, h) }
            for e in row.top where touches(e) { segment(e, 0, mid) }
            for e in row.bottom where touches(e) { segment(e, mid, h) }

            if row.parents.count > 1 {
                // Merge commits are small, so the branch lines read first.
                let r = CGRect(x: cx - 7, y: mid - 7, width: 14, height: 14)
                ctx.fill(Path(ellipseIn: r.insetBy(dx: -2.5, dy: -2.5)), with: .color(bg))
                ctx.fill(Path(ellipseIn: r), with: .color(color))
                return
            }
            let r = CGRect(x: cx - nodeRadius, y: mid - nodeRadius, width: nodeRadius * 2, height: nodeRadius * 2)
            if isHead {
                ctx.fill(Path(ellipseIn: r.insetBy(dx: -6, dy: -6)), with: .color(color.opacity(0.22)))
            }
            // A ring of background separates the node from the lines behind it.
            ctx.fill(Path(ellipseIn: r.insetBy(dx: -2, dy: -2)), with: .color(bg))
            ctx.fill(Path(ellipseIn: r), with: .color(color))
            let inner = r.insetBy(dx: 2.5, dy: 2.5)
            if let avatar {
                ctx.drawLayer { layer in
                    layer.clip(to: Path(ellipseIn: inner))
                    layer.draw(Image(nsImage: avatar), in: inner)
                }
            } else {
                ctx.draw(Text(Fmt.initials(row.author)).font(.system(size: 10, weight: .heavy)).foregroundColor(.black.opacity(0.78)), at: CGPoint(x: cx, y: mid))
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
