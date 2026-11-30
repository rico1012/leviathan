import SwiftUI

struct RepoView: View {
    @Bindable var store: RepoStore
    let close: () -> Void

    var body: some View {
        NavigationSplitView {
            SidebarView(store: store)
                .navigationSplitViewColumnWidth(min: 200, ideal: 250, max: 380)
        } detail: {
            VStack(spacing: 0) {
                if let st = store.status, st.state != "clean" { OperationBanner(store: store, state: st.state) }
                if let ids = store.searchIDs { SearchBanner(count: ids.count) { store.search = ""; store.searchIDs = nil } }
                HSplitView {
                    CenterView(store: store)
                        .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
                        .layoutPriority(1)
                    InspectorView(store: store)
                        .frame(minWidth: 300, idealWidth: 340, maxWidth: 560, maxHeight: .infinity)
                }
            }
        }
        .navigationTitle(store.name)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .searchable(text: $store.search, placement: .toolbar, prompt: "Search commits, authors, SHAs")
        .onSubmit(of: .search) { store.runSearch() }
        .onChange(of: store.search) { _, new in if new.isEmpty { store.searchIDs = nil } }
        .overlay(alignment: .bottom) { ToastView(store: store) }
        .alert("Git reported a problem", isPresented: Binding(get: { store.errorMessage != nil }, set: { if !$0 { store.errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
            Button("Copy Message") { store.copy(store.errorMessage ?? "") }
        } message: {
            Text(store.errorMessage ?? "")
        }
        .alert(store.confirm?.title ?? "", isPresented: Binding(get: { store.confirm != nil }, set: { if !$0 { store.confirm = nil } }), presenting: store.confirm) { c in
            Button(c.confirm, role: .destructive) { c.action() }
            Button("Cancel", role: .cancel) {}
        } message: { c in Text(c.message) }
        .sheet(item: $store.prompt) { PromptSheet(request: $0) }
        .sheet(item: $store.rebaseRequest) { InteractiveRebaseSheet(store: store, request: $0) }
        .sheet(isPresented: $store.showCreatePR) { CreatePRSheet(store: store) }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in store.scheduleRefresh() }
    }

    private var subtitle: String {
        guard let st = store.status else { return "" }
        let base = st.branch ?? "detached HEAD"
        var parts = [base]
        if st.ahead > 0 { parts.append("↑\(st.ahead)") }
        if st.behind > 0 { parts.append("↓\(st.behind)") }
        return parts.joined(separator: "  ")
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button(action: close) { Label("Repositories", systemImage: "square.grid.2x2") }
                .help("Back to repositories")
        }
        ToolbarItemGroup(placement: .navigation) {
            Button { store.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .help(store.undoStack.last.map { "Undo \($0.label) (⌥⌘Z)" } ?? "Nothing to undo")
                .disabled(!store.canUndo)
            Button { store.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .help(store.redoStack.last.map { "Redo \($0.label) (⇧⌥⌘Z)" } ?? "Nothing to redo")
                .disabled(!store.canRedo)
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if store.busy {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text(store.busyLabel + "…").font(.callout).foregroundStyle(.secondary)
                }
            }
            Button { store.fetch() } label: { Label("Fetch", systemImage: "arrow.triangle.2.circlepath") }
                .help("Fetch all remotes")
            Menu {
                Button("Pull (merge if needed)") { store.pull("merge") }
                Button("Pull (fast-forward only)") { store.pull("ff-only") }
                Button("Pull (rebase)") { store.pull("rebase") }
            } label: {
                Label(store.status.map { $0.behind > 0 ? "Pull \($0.behind)" : "Pull" } ?? "Pull", systemImage: "arrow.down.circle")
            } primaryAction: { store.pull() }
                .help("Pull")
            Menu {
                Button("Push") { store.push() }
                Button("Force Push (with lease)") { store.push(force: true) }
            } label: {
                Label(store.status.map { $0.ahead > 0 ? "Push \($0.ahead)" : "Push" } ?? "Push", systemImage: "arrow.up.circle")
            } primaryAction: { store.push() }
                .help("Push")
            Button { store.newBranch() } label: { Label("Branch", systemImage: "arrow.triangle.branch") }
                .help("Create a branch at HEAD")
            Menu {
                Button("Stash with message…") { store.stash() }
                Button("Pop latest stash") { store.popLatest() }.disabled(store.refs?.stashes.isEmpty ?? true)
            } label: {
                Label("Stash", systemImage: "tray.and.arrow.down")
            } primaryAction: { store.quickStash() }
                .help("Stash all changes")
                .disabled(store.status?.isDirty != true && store.refs?.stashes.isEmpty != false)
            Button { store.popLatest() } label: { Label("Pop", systemImage: "tray.and.arrow.up") }
                .help("Pop the latest stash")
                .disabled(store.refs?.stashes.isEmpty ?? true)
            if let forge = store.forge, forge.provider != nil {
                Button { store.showCreatePR = true } label: { Label(forge.noun, systemImage: "arrow.triangle.pull") }
                    .help(forge.authenticated == true ? "Create a \(forge.noun.lowercased()) for \(store.status?.branch ?? "this branch")" : "Sign in with \(forge.cli ?? "gh") auth login to create \(forge.noun.lowercased())s")
                    .disabled(forge.authenticated != true || store.status?.branch == nil)
            }
        }
    }
}

struct OperationBanner: View {
    let store: RepoStore
    let state: String

    var body: some View {
        let conflicts = store.status?.conflicted.count ?? 0
        HStack(spacing: 10) {
            Image(systemName: conflicts > 0 ? "exclamationmark.triangle.fill" : "arrow.triangle.merge")
            Text(conflicts > 0 ? "\(state.capitalized) in progress: \(conflicts) conflicted file(s)" : "\(state.capitalized) in progress: ready to continue")
                .font(.callout.weight(.semibold))
            Spacer()
            Button("Abort \(state)") { store.abortOp() }
            Button("Continue") { store.continueOp() }
                .buttonStyle(.borderedProminent)
                .disabled(conflicts > 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(conflicts > 0 ? Palette.removed.opacity(0.18) : Palette.modified.opacity(0.18))
    }
}

struct SearchBanner: View {
    let count: Int
    let clear: () -> Void

    var body: some View {
        HStack {
            Image(systemName: "magnifyingglass")
            Text("\(count) matching commit\(count == 1 ? "" : "s")").font(.callout)
            Spacer()
            Button("Clear Search", action: clear)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.accentColor.opacity(0.12))
    }
}

struct ToastView: View {
    let store: RepoStore

    var body: some View {
        if let t = store.toast {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.added)
                Text(t).font(.callout).lineLimit(3)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(.regularMaterial, in: Capsule())
            .shadow(radius: 8, y: 2)
            .padding(.bottom, 18)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .onTapGesture { store.toast = nil }
        }
    }
}

struct CenterView: View {
    let store: RepoStore

    var body: some View {
        switch store.center {
        case .graph: GraphView(store: store)
        case .diff: DiffView(store: store)
        case .blame(let f): BlameView(store: store, file: f)
        case .history(let f): HistoryView(store: store, file: f)
        case .merge(let f): MergeEditorView(store: store, file: f)
        }
    }
}

struct PromptSheet: View {
    @State var request: PromptRequest
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(request.title).font(.title2.bold())
            if let m = request.message { Text(m).foregroundStyle(.secondary).font(.callout) }
            Form {
                ForEach($request.fields) { $f in
                    TextField(f.label, text: $f.value, prompt: Text(f.placeholder))
                }
                ForEach($request.toggles) { $t in
                    Toggle(t.label, isOn: $t.value)
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(request.confirm) {
                    request.action(request.fields.map { $0.value.trimmingCharacters(in: .whitespaces) }, request.toggles.map(\.value))
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(request.fields.first.map { $0.value.trimmingCharacters(in: .whitespaces).isEmpty } ?? false)
            }
        }
        .padding(24)
        .frame(width: 440)
    }
}
