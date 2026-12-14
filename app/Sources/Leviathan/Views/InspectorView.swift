import SwiftUI

struct InspectorView: View {
    let store: RepoStore

    var body: some View {
        Group {
            switch store.selection {
            case .wip: WorkingTreePanel(store: store)
            case .commit: CommitDetailPanel(store: store)
            case nil: ContentUnavailableView("Nothing selected", systemImage: "point.3.connected.trianglepath.dotted", description: Text("Select a commit or your work in progress."))
            }
        }
        .background(.background)
    }
}

// MARK: - Working tree / commit composer

struct WorkingTreePanel: View {
    @Bindable var store: RepoStore

    var body: some View {
        let st = store.status
        VStack(spacing: 0) {
            HStack {
                Text("\(st?.changeCount ?? 0) file change\(st?.changeCount == 1 ? "" : "s") on")
                Text(st?.branch ?? "detached HEAD").fontWeight(.semibold)
                Spacer()
            }
            .font(.callout)
            .padding(12)
            Divider()

            ScrollView {
                LazyVStack(spacing: 0, pinnedViews: [.sectionHeaders]) {
                    if let c = st?.conflicted, !c.isEmpty {
                        Section {
                            ForEach(c.keyed("conflict")) { k in let f = k.file;
                                FileRow(file: f, selected: store.diffSource == .unstaged(f.path) && store.center == .diff) { store.openDiff(.unstaged(f.path)) }
                                    .contextMenu {
                                        Button("Use Ours (current branch)") { store.take("ours", f) }
                                        Button("Use Theirs (incoming)") { store.take("theirs", f) }
                                        Button("Open Merge Editor") { store.openMerge(f.path) }
                                        Button("Mark Resolved (stage)") { store.markResolved(f) }
                                        Divider()
                                        Button("Open File") { store.openFile(f.path) }
                                    }
                                    .overlay(alignment: .trailing) {
                                        HStack(spacing: 4) {
                                            Button("Ours") { store.take("ours", f) }
                                            Button("Theirs") { store.take("theirs", f) }
                                            Button("Resolved") { store.markResolved(f) }
                                        }
                                        .controlSize(.mini)
                                        .padding(.trailing, 8)
                                    }
                            }
                        } header: {
                            SectionHeader(title: "Conflicts", count: c.count) { EmptyView() }
                        }
                    }

                    Section {
                        ForEach((st?.unstaged ?? []).keyed("unstaged")) { k in let f = k.file;
                            FileRow(file: f, selected: store.diffSource == .unstaged(f.path) && store.center == .diff, actionIcon: "plus.circle.fill", actionHelp: "Stage file", action: { store.stage(f) }) {
                                store.openDiff(.unstaged(f.path))
                            }
                            .contextMenu { fileMenu(f, staged: false) }
                        }
                        if st?.unstaged.isEmpty ?? true { EmptyHint(text: "No unstaged changes") }
                    } header: {
                        SectionHeader(title: "Unstaged Files", count: st?.unstaged.count) {
                            if !(st?.unstaged.isEmpty ?? true) {
                                Button("Discard All") { store.discardAll() }.controlSize(.small)
                                Button("Stage All") { store.stageAll() }.controlSize(.small).buttonStyle(.borderedProminent).tint(Palette.added)
                            }
                        }
                    }

                    Section {
                        ForEach((st?.staged ?? []).keyed("staged")) { k in let f = k.file;
                            FileRow(file: f, selected: store.diffSource == .staged(f.path) && store.center == .diff, actionIcon: "minus.circle.fill", actionHelp: "Unstage file", action: { store.unstage(f) }) {
                                store.openDiff(.staged(f.path))
                            }
                            .contextMenu { fileMenu(f, staged: true) }
                        }
                        if st?.staged.isEmpty ?? true { EmptyHint(text: "Stage files or hunks to commit them") }
                    } header: {
                        SectionHeader(title: "Staged Files", count: st?.staged.count) {
                            if !(st?.staged.isEmpty ?? true) {
                                Button("Unstage All") { store.unstageAll() }.controlSize(.small)
                            }
                        }
                    }
                }
            }

            Divider()
            CommitComposer(store: store)
        }
    }

    @ViewBuilder
    private func fileMenu(_ f: FileEntry, staged: Bool) -> some View {
        if staged {
            Button("Unstage") { store.unstage(f) }
        } else {
            Button("Stage") { store.stage(f) }
            Button("Discard Changes…", role: .destructive) { store.discard(f) }
        }
        Divider()
        if f.status != "untracked" && f.status != "added" {
            Button("Blame") { store.openBlame(f.path) }
            Button("File History") { store.openHistory(f.path) }
        }
        Button("Open File") { store.openFile(f.path) }
        Button("Reveal in Finder") { store.reveal(f.path) }
        Button("Copy Path") { store.copy(f.path) }
    }
}

struct EmptyHint: View {
    let text: String
    var body: some View {
        Text(text).font(.callout).foregroundStyle(.tertiary).frame(maxWidth: .infinity).padding(.vertical, 14)
    }
}

struct FileRow: View {
    let file: FileEntry
    let selected: Bool
    var actionIcon: String? = nil
    var actionHelp: String = ""
    var action: (() -> Void)? = nil
    let open: () -> Void
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 6) {
            StatusIcon(status: file.status)
            Text(file.path.fileName).lineLimit(1)
            Text(file.oldPath.map { "← \($0)" } ?? file.path.directory)
                .lineLimit(1).truncationMode(.head).foregroundStyle(.secondary).font(.system(size: 11))
            Spacer(minLength: 4)
            if let actionIcon, let action, hovering || selected {
                Button(action: action) { Image(systemName: actionIcon) }
                    .buttonStyle(.borderless)
                    .help(actionHelp)
            }
        }
        .font(.system(size: 12.5))
        .padding(.horizontal, 12)
        .frame(height: 26)
        .contentShape(Rectangle())
        .background(selected ? Color.accentColor.opacity(0.22) : hovering ? Color.primary.opacity(0.05) : .clear)
        .onHover { hovering = $0 }
        .onTapGesture(perform: open)
    }
}

struct CommitComposer: View {
    @Bindable var store: RepoStore

    var body: some View {
        let stagedCount = store.status?.staged.count ?? 0
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Commit").font(.headline)
                Spacer()
                Toggle("Amend previous commit", isOn: $store.amend)
                    .toggleStyle(.checkbox)
                    .font(.callout)
                    .onChange(of: store.amend) { _, _ in store.prefillAmend() }
            }
            HStack(alignment: .firstTextBaseline) {
                TextField("Summary", text: $store.commitSummary)
                    .textFieldStyle(.roundedBorder)
                Text("\(72 - store.commitSummary.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(store.commitSummary.count > 72 ? Palette.removed : .secondary)
            }
            TextEditor(text: $store.commitBody)
                .font(.system(size: 12))
                .frame(height: 70)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
                .overlay(alignment: .topLeading) {
                    if store.commitBody.isEmpty { Text("Description").foregroundStyle(.tertiary).padding(8).allowsHitTesting(false) }
                }
            Button {
                store.commit()
            } label: {
                Text(store.amend ? "Amend Previous Commit" : stagedCount == 0 ? "Stage changes to commit" : "Commit changes to \(stagedCount) file\(stagedCount == 1 ? "" : "s")")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(Palette.added)
            .controlSize(.large)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(store.busy || (!store.amend && (stagedCount == 0 || store.commitSummary.trimmingCharacters(in: .whitespaces).isEmpty)))
            .help("⌘↩")
        }
        .padding(12)
    }
}

// MARK: - Commit details

struct CommitDetailPanel: View {
    let store: RepoStore

    var body: some View {
        if let d = store.detail {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 6) {
                        Text("commit").foregroundStyle(.secondary)
                        Text(d.shortId).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                        Button { store.copy(d.id) } label: { Image(systemName: "doc.on.doc") }.buttonStyle(.borderless).help("Copy full SHA")
                        Spacer()
                    }
                    .font(.callout)
                    if !d.parents.isEmpty {
                        HStack(spacing: 6) {
                            Text(d.parents.count > 1 ? "parents" : "parent").foregroundStyle(.secondary)
                            ForEach(d.parents, id: \.self) { p in
                                Button(String(p.prefix(7))) { store.jumpToCommit(p) }
                                    .buttonStyle(.link)
                                    .font(.system(.callout, design: .monospaced))
                                    .fixedSize()
                            }
                            if d.parents.count > 1 { Text("· merge").foregroundStyle(.secondary) }
                        }
                        .font(.callout)
                        .lineLimit(1)
                    }

                    Text(d.summary).font(.title3.weight(.semibold)).textSelection(.enabled)
                    if !d.body.isEmpty {
                        Text(d.body).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                    }

                    HStack(spacing: 10) {
                        Avatar(name: d.author, email: d.email, size: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.author).fontWeight(.medium)
                            Text("authored \(Fmt.date(d.time))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .help(d.email)
                    if d.committer != d.author || abs(d.commitTime - d.time) > 60 {
                        Text("committed by \(d.committer) · \(Fmt.date(d.commitTime))").font(.caption).foregroundStyle(.secondary)
                    }

                    HStack {
                        Button("Cherry-pick") { store.cherryPick(d.id) }
                        Button("Revert") { store.revert(d.id) }
                        Button("Branch…") { store.newBranch(from: d.id) }
                        Menu("More") {
                            Button("Check Out (detached)") { store.checkoutCommit(d.id) }
                            Button("Create Tag…") { store.newTag(at: d.id) }
                            Divider()
                            Button("Reset Soft") { store.reset(d.id, mode: "soft") }
                            Button("Reset Mixed") { store.reset(d.id, mode: "mixed") }
                            Button("Reset Hard…") { store.reset(d.id, mode: "hard") }
                            Divider()
                            Button("Copy SHA") { store.copy(d.id) }
                            Button("Copy Message") { store.copy(d.message) }
                        }
                        .fixedSize()
                    }
                    .controlSize(.small)

                    Divider()
                    let adds = d.files.reduce(0) { $0 + $1.additions }
                    let dels = d.files.reduce(0) { $0 + $1.deletions }
                    HStack {
                        Text("\(d.files.count) changed file\(d.files.count == 1 ? "" : "s")").font(.headline)
                        Spacer()
                        Text("+\(adds)").foregroundStyle(Palette.added)
                        Text("−\(dels)").foregroundStyle(Palette.removed)
                    }
                    .font(.callout.monospacedDigit())

                    CommitFileBrowser(store: store, commitID: d.id, files: d.files)
                }
                .padding(14)
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// Path list or folder tree for the files in a commit.
struct CommitFileBrowser: View {
    let store: RepoStore
    let commitID: String
    let files: [FileStat]
    @AppStorage("commitFileLayout") private var layout = "path"
    @State private var preparedFor = ""
    @State private var expanded: Set<String> = []

    var body: some View {
        let tree = commitFileTree(files)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Spacer(minLength: 0)
                Picker("File list", selection: $layout) {
                    Label("Path", systemImage: "list.bullet").tag("path")
                    Label("Tree", systemImage: "list.bullet.indent").tag("tree")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 168)
                Spacer(minLength: 0)
            }
            .controlSize(.small)

            if layout == "tree" {
                Button("Expand All") { expanded = directoryPaths(in: files) }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                VStack(spacing: 0) {
                    ForEach(visibleRows(tree, depth: 0)) { row in
                        if let file = row.node.file {
                            fileRow(file, indent: CGFloat(row.depth) * 14 + 12)
                        } else {
                            folderRow(row)
                        }
                    }
                }
            } else {
                VStack(spacing: 0) {
                    ForEach(files) { f in fileRow(f) }
                }
            }
        }
        .onChange(of: commitID, initial: true) { _, id in
            guard preparedFor != id else { return }
            preparedFor = id
            expanded = directoryPaths(in: files)
        }
    }

    private func fileRow(_ file: FileStat, indent: CGFloat = 0) -> some View {
        CommitFileRow(file: file, selected: store.center == .diff && store.diffSource == .commit(id: commitID, file: file.path), showDirectory: indent == 0, indent: indent) {
            store.openDiff(.commit(id: commitID, file: file.path))
        }
        .contextMenu {
            Button("Blame") { store.openBlame(file.path) }
            Button("File History") { store.openHistory(file.path) }
            Button("Open File") { store.openFile(file.path) }
            Button("Copy Path") { store.copy(file.path) }
        }
    }

    private func folderRow(_ row: CommitFileRowModel) -> some View {
        let open = expanded.contains(row.node.path)
        return HStack(spacing: 4) {
            Image(systemName: open ? "chevron.down" : "chevron.right")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.secondary)
                .frame(width: 12)
            Text(row.node.name).lineLimit(1)
            Spacer(minLength: 4)
            Image(systemName: "pencil")
                .font(.system(size: 10))
                .foregroundStyle(Palette.modified)
            Text("\(row.node.fileCount)")
                .foregroundStyle(.secondary)
        }
        .font(.system(size: 12.5).monospacedDigit())
        .padding(.leading, 6 + CGFloat(row.depth) * 14)
        .padding(.trailing, 6)
        .frame(height: 26)
        .contentShape(Rectangle())
        .rowHighlight()
        .onTapGesture {
            if open { expanded.remove(row.node.path) } else { expanded.insert(row.node.path) }
        }
    }

    private func visibleRows(_ nodes: [CommitFileNode], depth: Int) -> [CommitFileRowModel] {
        var rows: [CommitFileRowModel] = []
        for node in nodes {
            rows.append(CommitFileRowModel(node: node, depth: depth))
            if node.file == nil, expanded.contains(node.path) {
                rows.append(contentsOf: visibleRows(node.children, depth: depth + 1))
            }
        }
        return rows
    }
}

private struct CommitFileRowModel: Identifiable {
    let node: CommitFileNode
    let depth: Int
    var id: String { node.path }
}

private struct CommitFileNode {
    var name: String
    var path: String
    var file: FileStat?
    var children: [CommitFileNode]

    var fileCount: Int {
        if file != nil { return 1 }
        return children.reduce(0) { $0 + $1.fileCount }
    }
}

private func commitFileTree(_ files: [FileStat]) -> [CommitFileNode] {
    var root = CommitFileNode(name: "", path: "", file: nil, children: [])
    for file in files {
        let parts = file.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty else { continue }
        insertCommitFile(file, parts: parts, into: &root, prefix: "")
    }
    return sortedCommitNodes(root.children)
}

private func insertCommitFile(_ file: FileStat, parts: [String], into node: inout CommitFileNode, prefix: String) {
    let name = parts[0]
    let path = prefix.isEmpty ? name : prefix + "/" + name
    if parts.count == 1 {
        node.children.append(CommitFileNode(name: name, path: file.path, file: file, children: []))
        return
    }
    if let i = node.children.firstIndex(where: { $0.file == nil && $0.name == name }) {
        insertCommitFile(file, parts: Array(parts.dropFirst()), into: &node.children[i], prefix: path)
    } else {
        var dir = CommitFileNode(name: name, path: path, file: nil, children: [])
        insertCommitFile(file, parts: Array(parts.dropFirst()), into: &dir, prefix: path)
        node.children.append(dir)
    }
}

private func sortedCommitNodes(_ nodes: [CommitFileNode]) -> [CommitFileNode] {
    nodes.map { node in
        var copy = node
        copy.children = sortedCommitNodes(node.children)
        return copy
    }.sorted { a, b in
        let ad = a.file == nil, bd = b.file == nil
        if ad != bd { return ad }
        return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
}

private func directoryPaths(in files: [FileStat]) -> Set<String> {
    var dirs: Set<String> = []
    for file in files {
        let parts = file.path.split(separator: "/", omittingEmptySubsequences: true).dropLast()
        var path = ""
        for part in parts {
            path = path.isEmpty ? String(part) : path + "/" + part
            dirs.insert(path)
        }
    }
    return dirs
}

struct CommitFileRow: View {
    let file: FileStat
    let selected: Bool
    var showDirectory = true
    var indent: CGFloat = 0
    let open: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            StatusIcon(status: file.status)
            Text(file.path.fileName).lineLimit(1)
            if showDirectory {
                Text(file.path.directory).lineLimit(1).truncationMode(.head).foregroundStyle(.secondary).font(.system(size: 11))
            }
            Spacer(minLength: 4)
            if file.additions > 0 { Text("+\(file.additions)").foregroundStyle(Palette.added) }
            if file.deletions > 0 { Text("−\(file.deletions)").foregroundStyle(Palette.removed) }
        }
        .font(.system(size: 12.5).monospacedDigit())
        .padding(.leading, 6 + indent)
        .padding(.trailing, 6)
        .frame(height: 26)
        .contentShape(Rectangle())
        .rowHighlight(selected: selected)
        .onTapGesture(perform: open)
        .help(file.oldPath.map { "Renamed from \($0)" } ?? file.path)
    }
}

/// Files appear in several lists of one lazy stack; give each list its own identities
/// so a file moving between lists doesn't reuse the wrong row.
struct KeyedFile: Identifiable {
    let section: String
    let file: FileEntry
    var id: String { section + ":" + file.path }
}

extension Array where Element == FileEntry {
    func keyed(_ section: String) -> [KeyedFile] { map { KeyedFile(section: section, file: $0) } }
}
