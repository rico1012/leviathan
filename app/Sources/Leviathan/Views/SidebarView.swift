import SwiftUI

struct SidebarView: View {
    let store: RepoStore
    @State private var filter = ""
    // Owned here so a refs refresh cannot pop the groups back open.
    @AppStorage("sidebarExpanded.local") private var localExpanded = true
    @AppStorage("sidebarExpanded.remote") private var remoteExpanded = true
    @AppStorage("sidebarExpanded.tags") private var tagsExpanded = true
    @AppStorage("sidebarExpanded.stashes") private var stashesExpanded = true

    private func matches(_ s: String) -> Bool { filter.isEmpty || s.localizedCaseInsensitiveContains(filter) }

    var body: some View {
        let refs = store.refs
        VStack(spacing: 0) {
            TextField("Filter", text: $filter)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            List {
                Section(isExpanded: $localExpanded) {
                    ForEach((refs?.local ?? []).filter { matches($0.name) }) { b in
                        BranchRow(branch: b, store: store)
                    }
                } header: {
                    HStack {
                        Label("Local", systemImage: "laptopcomputer")
                        Spacer()
                        Button { store.newBranch() } label: { Image(systemName: "plus") }.buttonStyle(.borderless).help("New branch")
                    }
                }

                Section(isExpanded: $remoteExpanded) {
                    ForEach(refs?.remotes ?? []) { r in
                        RemoteGroup(remote: r, branches: (refs?.remote ?? []).filter { $0.remote == r.name && matches($0.name) }, store: store)
                    }
                } header: {
                    HStack {
                        Label("Remote", systemImage: "cloud")
                        Spacer()
                        Button { store.addRemote() } label: { Image(systemName: "plus") }.buttonStyle(.borderless).help("Add remote")
                    }
                }

                if let forge = store.forge, forge.provider != nil {
                    PullRequestSection(store: store, forge: forge)
                }

                Section(isExpanded: $tagsExpanded) {
                    ForEach((refs?.tags ?? []).filter { matches($0.name) }.reversed()) { t in
                        Label(t.name, systemImage: "tag")
                            .lineLimit(1)
                            .contentShape(Rectangle())
                            .onTapGesture { store.jumpToCommit(t.target) }
                            .contextMenu {
                                Button("Check Out") { store.checkoutCommit(t.target) }
                                Button("Push Tag") { store.pushTag(t) }
                                Button("Copy Name") { store.copy(t.name) }
                                Divider()
                                Button("Delete Tag…", role: .destructive) { store.deleteTag(t) }
                            }
                    }
                } header: { Label("Tags", systemImage: "tag") }

                Section(isExpanded: $stashesExpanded) {
                    ForEach(refs?.stashes ?? []) { s in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.message).lineLimit(1)
                            Text("stash@{\(s.index)}").font(.caption2).foregroundStyle(.secondary)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { store.selectCommit(s.target) }
                        .contextMenu {
                            Button("Apply") { store.stashOp("apply", s) }
                            Button("Pop") { store.stashOp("pop", s) }
                            Divider()
                            Button("Drop…", role: .destructive) { store.stashOp("drop", s) }
                        }
                    }
                } header: { Label("Stashes", systemImage: "tray.full") }

                if !store.submodules.isEmpty {
                    SubmoduleSection(store: store)
                }
                if let lfs = store.lfs, lfs.installed || !lfs.patterns.isEmpty {
                    LFSSection(store: store, info: lfs)
                }
            }
            .listStyle(.sidebar)
        }
    }
}

/// One remote, collapsed independently of the Remote section.
private struct RemoteGroup: View {
    let remote: RemoteInfo
    let branches: [BranchInfo]
    let store: RepoStore
    @AppStorage private var expanded: Bool

    init(remote: RemoteInfo, branches: [BranchInfo], store: RepoStore) {
        self.remote = remote
        self.branches = branches
        self.store = store
        _expanded = AppStorage(wrappedValue: true, "sidebarExpanded.remote.\(remote.name)")
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            ForEach(branches) { b in
                BranchRow(branch: b, store: store)
            }
        } label: {
            Label(remote.name, systemImage: "cloud")
                .help(remote.url ?? "")
                .contextMenu {
                    Button("Fetch") { store.fetch() }
                    if let u = remote.url { Button("Copy URL") { store.copy(u) } }
                    Divider()
                    Button("Remove Remote…", role: .destructive) { store.removeRemote(remote) }
                }
        }
    }
}

struct BranchRow: View {
    let branch: BranchInfo
    let store: RepoStore

    var body: some View {
        let current = store.status?.branch
        HStack(spacing: 6) {
            Image(systemName: branch.isHead ? "checkmark.circle.fill" : "arrow.triangle.branch")
                .foregroundStyle(branch.isHead ? Palette.added : .secondary)
                .font(.system(size: 11))
            Text(branch.remote.map { String(branch.name.dropFirst($0.count + 1)) } ?? branch.name)
                .fontWeight(branch.isHead ? .semibold : .regular)
                .lineLimit(1)
            Spacer(minLength: 4)
            if branch.remote == nil, let pr = store.pr(for: branch.name) {
                Text(verbatim: "#\(pr.number)").font(.system(size: 9, weight: .bold)).padding(.horizontal, 4).padding(.vertical, 1)
                    .background(Capsule().fill(Palette.lane(4).opacity(0.3)))
                    .help("\(store.forge?.noun ?? "Pull request") #\(pr.number): \(pr.title)")
            }
            if branch.ahead > 0 { Text("↑\(branch.ahead)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
            if branch.behind > 0 { Text("↓\(branch.behind)").font(.caption2.monospacedDigit()).foregroundStyle(.secondary) }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { if !branch.isHead { store.checkout(branch) } }
        .onTapGesture { store.jumpToCommit(branch.target) }
        .help(branch.upstream.map { "Tracking \($0). Double-click to check out." } ?? "Double-click to check out")
        .contextMenu {
            if !branch.isHead { Button("Check Out \(branch.name)") { store.checkout(branch) } }
            if let current, !branch.isHead, branch.name != current {
                Divider()
                Button("Merge \(branch.name) into \(current)") { store.merge(branch.name) }
                Button("Rebase \(current) onto \(branch.name)") { store.rebase(onto: branch.name) }
            }
            Divider()
            Button("Create Branch Here…") { store.newBranch(from: branch.name) }
            Button("Create Tag Here…") { store.newTag(at: branch.target) }
            if branch.remote == nil {
                Button("Rename…") { store.renameBranch(branch) }
                if let remotes = store.refs?.remote.filter({ $0.name.hasSuffix("/" + branch.name) }), !remotes.isEmpty, branch.upstream == nil {
                    Menu("Set Upstream") {
                        ForEach(remotes) { r in Button(r.name) { store.setUpstream(branch, r.name) } }
                    }
                }
            }
            if branch.remote == nil, store.forge?.authenticated == true {
                if let pr = store.pr(for: branch.name) {
                    Button("Open \(store.forge?.noun ?? "Pull Request") #\(pr.number)") { store.openURL(pr.url) }
                } else if branch.isHead {
                    Button("Create \(store.forge?.noun ?? "Pull Request")…") { store.showCreatePR = true }
                }
            }
            Button("Copy Branch Name") { store.copy(branch.name) }
            if !branch.isHead {
                Divider()
                Button(branch.remote == nil ? "Delete \(branch.name)…" : "Delete \(branch.name) on Remote…", role: .destructive) { store.deleteBranch(branch) }
            }
        }
    }
}
