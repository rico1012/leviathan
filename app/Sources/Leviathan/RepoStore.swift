import AppKit
import Foundation
import Observation

enum Selection: Hashable { case wip, commit(String) }

enum DiffSource: Hashable {
    case commit(id: String, file: String)
    case unstaged(String)
    case staged(String)

    var file: String {
        switch self {
        case .commit(_, let f), .unstaged(let f), .staged(let f): return f
        }
    }
}

enum CenterMode: Hashable { case graph, diff, blame(String), history(String), merge(String) }

struct PromptField: Identifiable {
    let id = UUID()
    let label: String
    var value: String = ""
    var placeholder: String = ""
}

struct PromptToggle: Identifiable {
    let id = UUID()
    let label: String
    var value: Bool
}

struct PromptRequest: Identifiable {
    let id = UUID()
    let title: String
    var message: String? = nil
    var fields: [PromptField] = []
    var toggles: [PromptToggle] = []
    let confirm: String
    let action: (_ fields: [String], _ toggles: [Bool]) -> Void
}

struct ConfirmRequest: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let confirm: String
    let action: () -> Void
}

struct RebaseRequest: Identifiable {
    let id = UUID()
    /// nil = rebase from the root commit.
    let base: String?
    let label: String
}

/// One core call, used for undo/redo steps.
struct Step {
    let method: String
    let params: [String: Any]
    init(_ method: String, _ params: [String: Any] = [:]) {
        self.method = method
        self.params = params
    }
}

struct UndoEntry {
    let label: String
    let undo: [Step]
    let redo: Step
    let rebuild: (OpOutput) -> [Step]?
}

@MainActor @Observable
final class RepoStore {
    let path: String
    let name: String

    var rows: [GraphRow] = []
    var maxWidth = 1
    var hasMore = false
    var limit = 2000
    var status: StatusInfo?
    var refs: RefsInfo?
    var submodules: [Submodule] = []
    var lfs: LFSInfo?
    var forge: ForgeStatus?
    var prs: [PullRequest] = []
    var prError: String?
    var prLoading = false

    var selection: Selection?
    var detail: CommitDetail?
    var center: CenterMode = .graph
    var diff: FileDiff?
    var diffSource: DiffSource?
    var blame: BlameResult?
    var history: [HistoryEntry] = []
    var historySelection: String?
    var scrollTarget: String?

    var search = ""
    var searchIDs: Set<String>?

    var commitSummary = ""
    var commitBody = ""
    var amend = false

    var busy = false
    var busyLabel = ""
    var toast: String?
    var errorMessage: String?
    var prompt: PromptRequest?
    var confirm: ConfirmRequest?
    var rebaseRequest: RebaseRequest?
    var showCreatePR = false

    var undoStack: [UndoEntry] = []
    var redoStack: [UndoEntry] = []

    /// Set by the window so the store can open other repositories (submodules) in a tab.
    @ObservationIgnored var openInNewTab: ((String) -> Void)?
    @ObservationIgnored private var watcher: FSWatcher?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    @ObservationIgnored private var refreshing = false

    init(info: RepoInfo) {
        path = info.path
        name = info.name
        watcher = FSWatcher(path: info.path) { [weak self] in self?.scheduleRefresh() }
        Task { await loadForge() }
    }

    private func p(_ extra: [String: Any] = [:]) -> [String: Any] {
        var d = extra
        d["path"] = path
        return d
    }

    var headRow: GraphRow? { rows.first { $0.id == status?.headId } }
    var headID: String? { status?.headId }
    /// Where HEAD points: the branch name, or the commit when detached.
    var headRef: String? { status?.branch ?? status?.headId }

    // MARK: Loading

    func refresh() async {
        if refreshing { return }
        refreshing = true
        defer { refreshing = false }
        do {
            async let g = Core.call("graph", p(["limit": limit]), as: GraphResult.self)
            async let s = Core.call("status", p(), as: StatusInfo.self)
            async let r = Core.call("refs", p(), as: RefsInfo.self)
            let (graph, st, rf) = try await (g, s, r)
            rows = graph.rows
            maxWidth = graph.maxWidth
            hasMore = graph.hasMore
            status = st
            refs = rf
            if st.state != "clean", commitSummary.isEmpty, let msg = st.preparedMessage {
                let lines = msg.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
                commitSummary = String(lines.first ?? "")
                commitBody = lines.count > 1 ? lines[1].split(separator: "\n").filter { !$0.hasPrefix("#") }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) : ""
            }
            if selection == nil { selection = st.isDirty ? .wip : rows.first.map { .commit($0.id) } }
            // A selected commit that left history (undo, rebase, reset) falls back to HEAD.
            if case .commit(let id) = selection, !rows.contains(where: { $0.id == id }), refs?.stashes.contains(where: { $0.target == id }) != true {
                selection = (st.headId ?? rows.first?.id).map { .commit($0) }
            }
            if case .commit(let id) = selection, detail?.id != id { await loadDetail(id) }
            if center == .diff, let src = diffSource {
                switch src {
                case .staged, .unstaged: await loadDiff(src)
                case .commit: break
                }
            }
            if case .merge(let f) = center, !st.conflicted.contains(where: { $0.path == f }) { center = .graph }
        } catch {
            errorMessage = error.localizedDescription
        }
        if let s: SubmoduleList = try? await Core.call("submodules", p()) { submodules = s.submodules }
        if let l: LFSInfo = try? await Core.call("lfs.info", p()) { lfs = l }
    }

    func scheduleRefresh() {
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, !Task.isCancelled, !self.busy else { return }
            await self.refresh()
        }
    }

    func loadMore() {
        limit += 2000
        Task { await refresh() }
    }

    func loadDetail(_ id: String) async {
        do { detail = try await Core.call("commit.detail", p(["id": id])) } catch { errorMessage = error.localizedDescription }
    }

    func loadDiff(_ src: DiffSource) async {
        let hl = Prefs.highlight
        do {
            switch src {
            case .commit(let id, let file): diff = try await Core.call("diff.commit", p(["id": id, "file": file, "highlight": hl]))
            case .unstaged(let file): diff = try await Core.call("diff.workdir", p(["file": file, "staged": false, "highlight": hl]))
            case .staged(let file): diff = try await Core.call("diff.workdir", p(["file": file, "staged": true, "highlight": hl]))
            }
        } catch { errorMessage = error.localizedDescription }
    }

    // MARK: Navigation

    func selectWIP() {
        selection = .wip
        if center != .graph, diffSource.map({ if case .commit = $0 { return true } else { return false } }) ?? false { center = .graph }
    }

    func selectCommit(_ id: String) {
        selection = .commit(id)
        Task { await loadDetail(id) }
    }

    func jumpToCommit(_ id: String) {
        center = .graph
        selectCommit(id)
        scrollTarget = id
    }

    func moveSelection(_ delta: Int) {
        let visible = visibleRows
        let idx: Int
        switch selection {
        case .commit(let id): idx = visible.firstIndex { $0.id == id } ?? -1
        default: idx = -1
        }
        let next = idx + delta
        if next < 0 {
            if status?.isDirty == true, searchIDs == nil { selectWIP() }
            return
        }
        guard next < visible.count else { return }
        selectCommit(visible[next].id)
        scrollTarget = visible[next].id
    }

    var visibleRows: [GraphRow] {
        guard let ids = searchIDs else { return rows }
        return rows.filter { ids.contains($0.id) }
    }

    func openDiff(_ src: DiffSource) {
        if case .unstaged(let f) = src, status?.conflicted.contains(where: { $0.path == f }) == true {
            openMerge(f)
            return
        }
        diffSource = src
        center = .diff
        diff = nil
        Task { await loadDiff(src) }
    }

    func openMerge(_ file: String) {
        diffSource = .unstaged(file)
        center = .merge(file)
    }

    func openBlame(_ file: String) {
        center = .blame(file)
        blame = nil
        Task {
            do { blame = try await Core.call("blame", p(["file": file, "highlight": Prefs.highlight])) } catch {
                errorMessage = error.localizedDescription
                center = .graph
            }
        }
    }

    func openHistory(_ file: String) {
        center = .history(file)
        history = []
        historySelection = nil
        Task {
            do {
                let r: HistoryResult = try await Core.call("file.history", p(["file": file]))
                history = r.entries
                if let first = r.entries.first { selectHistory(first.id, file: file) }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    func selectHistory(_ id: String, file: String) {
        historySelection = id
        diff = nil
        diffSource = .commit(id: id, file: file)
        Task { await loadDiff(.commit(id: id, file: file)) }
    }

    func runSearch() {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { searchIDs = nil; return }
        Task {
            do {
                let r: SearchResult = try await Core.call("search", p(["query": q]))
                searchIDs = Set(r.ids)
                if let first = visibleRows.first { selectCommit(first.id); scrollTarget = first.id }
            } catch { errorMessage = error.localizedDescription }
        }
    }

    // MARK: Running operations

    func showToast(_ text: String) {
        toast = text
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    /// Runs a core call, shows its result, refreshes. Returns nil on failure.
    @discardableResult
    func run(_ method: String, _ params: [String: Any] = [:], label: String, success: String? = nil) async -> OpOutput? {
        busy = true
        busyLabel = label
        defer { busy = false }
        do {
            let out: OpOutput = try await Core.call(method, p(params))
            let text = out.output.trimmingCharacters(in: .whitespacesAndNewlines)
            let tail = text.split(separator: "\n").suffix(2).joined(separator: "\n")
            showToast(success ?? (tail.isEmpty ? "\(label) complete" : tail))
            await refresh()
            return out
        } catch {
            errorMessage = error.localizedDescription
            await refresh()
            return nil
        }
    }

    /// Runs an operation and, if `undo` produces steps, records it in the undo journal.
    func act(_ method: String, _ params: [String: Any] = [:], label: String, success: String? = nil,
             undo: ((OpOutput) -> [Step]?)? = nil, then: (@MainActor () -> Void)? = nil) {
        Task {
            guard let out = await run(method, params, label: label, success: success) else { return }
            if let undo, let steps = undo(out), !steps.isEmpty {
                undoStack.append(UndoEntry(label: label, undo: steps, redo: Step(method, params), rebuild: undo))
                if undoStack.count > 50 { undoStack.removeFirst() }
                redoStack.removeAll()
            }
            then?()
        }
    }

    // MARK: Undo / redo

    var canUndo: Bool { !undoStack.isEmpty && !busy }
    var canRedo: Bool { !redoStack.isEmpty && !busy }

    func undo() {
        guard let e = undoStack.popLast() else { return }
        Task {
            for step in e.undo {
                guard await run(step.method, step.params, label: "Undo \(e.label)", success: "Undid \(e.label.lowercased())") != nil else { return }
            }
            redoStack.append(e)
        }
    }

    func redo() {
        guard let e = redoStack.popLast() else { return }
        Task {
            guard let out = await run(e.redo.method, e.redo.params, label: e.label, success: "Redid \(e.label.lowercased())") else { return }
            if let steps = e.rebuild(out), !steps.isEmpty {
                undoStack.append(UndoEntry(label: e.label, undo: steps, redo: e.redo, rebuild: e.rebuild))
            }
        }
    }

    /// Undo for operations that move the current branch: return it to `prev`, keeping local changes.
    private func restoreHead(_ prev: String?, mode: String = "keep") -> (OpOutput) -> [Step]? {
        { _ in prev.map { [Step("reset", ["target": $0, "mode": mode])] } }
    }

    private func restoreCheckout(_ prev: String?) -> (OpOutput) -> [Step]? {
        { _ in prev.map { [Step("checkout", ["target": $0])] } }
    }

    private let restoreBackup: (OpOutput) -> [Step]? = { out in out.backup.map { [Step("backup.restore", ["backup": $0])] } }

    func ask(_ title: String, _ message: String, confirm: String, action: @escaping () -> Void) {
        self.confirm = ConfirmRequest(title: title, message: message, confirm: confirm, action: action)
    }

    // MARK: Working tree

    func stage(_ f: FileEntry) { act("stage", ["files": [f.path] + (f.oldPath.map { [$0] } ?? [])], label: "Stage", success: "Staged \(f.path.fileName)") }
    func unstage(_ f: FileEntry) { act("unstage", ["files": [f.path] + (f.oldPath.map { [$0] } ?? [])], label: "Unstage", success: "Unstaged \(f.path.fileName)") }
    func stageAll() { act("stage.all", label: "Stage all", success: "Staged all changes") }
    func unstageAll() { act("unstage.all", label: "Unstage all", success: "Unstaged all changes") }
    func discard(_ f: FileEntry) {
        ask("Discard changes to \(f.path.fileName)?", f.status == "untracked" ? "This untracked file will be deleted. You can undo this." : "Unstaged changes in this file will be thrown away. You can undo this.", confirm: "Discard") {
            self.act("discard", ["files": [f.path]], label: "Discard", success: "Discarded \(f.path.fileName)", undo: self.restoreBackup)
        }
    }
    func discardAll() {
        guard let files = status?.unstaged.map(\.path), !files.isEmpty else { return }
        ask("Discard all unstaged changes?", "\(files.count) file(s) will be reset and untracked files deleted. You can undo this.", confirm: "Discard All") {
            self.act("discard", ["files": files], label: "Discard all", success: "Discarded all unstaged changes", undo: self.restoreBackup)
        }
    }
    func hunk(_ action: String, file: String, index: Int) {
        if action == "discard" {
            act("hunk.discard", ["file": file, "hunk": index], label: "Discard hunk", success: "Discarded hunk", undo: restoreBackup)
        } else {
            act("hunk.\(action)", ["file": file, "hunk": index], label: "Hunk \(action)")
        }
    }

    func commit() {
        let msg = [commitSummary, commitBody].filter { !$0.isEmpty }.joined(separator: "\n\n")
        let wasAmend = amend
        let prev = headID
        act("commit", ["message": msg, "amend": amend], label: wasAmend ? "Amend" : "Commit", success: wasAmend ? "Amended commit" : "Committed",
            undo: { out in
                guard let prev else { return nil }
                var steps = [Step("reset", ["target": prev, "mode": "soft"])]
                // Undoing a merge commit returns to the in-progress merge.
                if !wasAmend, let parents = out.parents, parents.count > 1 {
                    steps.append(Step("merge.resume", ["target": parents[1], "message": msg]))
                }
                return steps
            }) {
            self.commitSummary = ""
            self.commitBody = ""
            self.amend = false
            if self.status?.isDirty == false, let first = self.rows.first { self.selectCommit(first.id) }
        }
    }

    func prefillAmend() {
        guard amend, commitSummary.isEmpty, let head = status?.headId else { return }
        Task {
            if let d: CommitDetail = try? await Core.call("commit.detail", p(["id": head])) {
                commitSummary = d.summary
                commitBody = d.body
            }
        }
    }

    // MARK: Branches

    func checkout(_ b: BranchInfo) {
        act("checkout", ["target": b.name, "remote": b.remote != nil], label: "Checkout", success: "Checked out \(b.name)", undo: restoreCheckout(headRef))
    }
    func checkoutCommit(_ id: String) {
        ask("Check out this commit?", "You will be in 'detached HEAD' state. Create a branch to keep any commits you make.", confirm: "Checkout") {
            self.act("checkout", ["target": id], label: "Checkout", success: "HEAD detached at \(id.prefix(7))", undo: self.restoreCheckout(self.headRef))
        }
    }
    func newBranch(from start: String? = nil) {
        prompt = PromptRequest(
            title: "Create Branch",
            message: start.map { "Starting at \($0.prefix(10))" },
            fields: [PromptField(label: "Name", placeholder: "feature/my-change")],
            toggles: [PromptToggle(label: "Check out after creating", value: true)],
            confirm: "Create"
        ) { f, t in
            let name = f[0].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            var params: [String: Any] = ["name": name, "checkout": t[0]]
            if let start { params["start"] = start }
            let prev = self.headRef
            self.act("branch.create", params, label: "Create branch", success: "Created \(name)") { _ in
                var steps: [Step] = []
                if t[0], let prev { steps.append(Step("checkout", ["target": prev])) }
                steps.append(Step("branch.delete", ["name": name, "force": true]))
                return steps
            }
        }
    }
    func renameBranch(_ b: BranchInfo) {
        prompt = PromptRequest(title: "Rename \(b.name)", fields: [PromptField(label: "New name", value: b.name)], confirm: "Rename") { f, _ in
            self.act("branch.rename", ["old": b.name, "new": f[0]], label: "Rename branch", success: "Renamed to \(f[0])") { _ in
                [Step("branch.rename", ["old": f[0], "new": b.name])]
            }
        }
    }
    func deleteBranch(_ b: BranchInfo) {
        if let remote = b.remote {
            ask("Delete \(b.name) on \(remote)?", "This deletes the branch on the remote server for everyone.", confirm: "Delete Remote Branch") {
                self.act("branch.delete", ["name": b.name, "remote": remote], label: "Delete branch", success: "Deleted \(b.name)")
            }
            return
        }
        let restore: (OpOutput) -> [Step]? = { _ in [Step("ref.set", ["name": "refs/heads/\(b.name)", "target": b.target])] }
        ask("Delete branch \(b.name)?", "You can undo this.", confirm: "Delete") {
            Task {
                if await self.run("branch.delete", ["name": b.name], label: "Delete branch", success: "Deleted \(b.name)") != nil {
                    self.undoStack.append(UndoEntry(label: "Delete branch", undo: restore(OpOutput(output: "")) ?? [], redo: Step("branch.delete", ["name": b.name, "force": true]), rebuild: restore))
                    self.redoStack.removeAll()
                } else {
                    self.errorMessage = nil
                    self.ask("Force delete \(b.name)?", "The branch is not fully merged. You can still undo this.", confirm: "Force Delete") {
                        self.act("branch.delete", ["name": b.name, "force": true], label: "Delete branch", success: "Deleted \(b.name)", undo: restore)
                    }
                }
            }
        }
    }
    func merge(_ target: String) {
        let cur = status?.branch ?? "HEAD"
        act("merge", ["target": target], label: "Merge", success: "Merged \(target) into \(cur)", undo: restoreHead(headID))
    }
    func rebase(onto: String) {
        let cur = status?.branch ?? "HEAD"
        ask("Rebase \(cur) onto \(onto)?", "Commits on \(cur) will be rewritten on top of \(onto). You can undo this.", confirm: "Rebase") {
            self.act("rebase", ["onto": onto], label: "Rebase", success: "Rebased \(cur) onto \(onto)", undo: self.restoreHead(self.headID))
        }
    }
    func setUpstream(_ b: BranchInfo, _ upstream: String) {
        act("branch.upstream", ["name": b.name, "upstream": upstream], label: "Set upstream", success: "\(b.name) now tracks \(upstream)")
    }

    // MARK: Interactive rebase

    func interactiveRebase(from row: GraphRow) {
        rebaseRequest = RebaseRequest(base: row.parents.first, label: row.parents.isEmpty ? "from the root commit" : "onto \(row.parents[0].prefix(7))")
    }

    func rebasePlan(base: String?) async throws -> [RebaseCommit] {
        var params: [String: Any] = [:]
        if let base { params["base"] = base }
        let plan: RebasePlan = try await Core.call("rebase.plan", p(params))
        return plan.commits
    }

    /// `steps` are oldest first, as git expects.
    func runInteractiveRebase(base: String?, steps: [[String: Any]]) {
        var params: [String: Any] = ["steps": steps]
        if let base { params["base"] = base }
        act("rebase.interactive", params, label: "Interactive rebase", success: "Rebase complete", undo: restoreHead(headID))
    }

    // MARK: Commits

    func cherryPick(_ id: String) { act("cherry_pick", ["id": id], label: "Cherry-pick", success: "Cherry-picked \(id.prefix(7))", undo: restoreHead(headID)) }
    func revert(_ id: String) { act("revert", ["id": id], label: "Revert", success: "Reverted \(id.prefix(7))", undo: restoreHead(headID)) }
    func reset(_ id: String, mode: String) {
        let cur = status?.branch ?? "HEAD"
        let run = { self.act("reset", ["target": id, "mode": mode], label: "Reset", success: "Reset \(cur) to \(id.prefix(7)) (\(mode))", undo: self.restoreHead(self.headID, mode: "soft")) }
        if mode == "hard" {
            ask("Hard reset \(cur) to \(id.prefix(7))?", "All uncommitted changes will be lost. Undo restores the branch position, not uncommitted work.", confirm: "Reset Hard", action: run)
        } else { run() }
    }
    func newTag(at id: String) {
        prompt = PromptRequest(
            title: "Create Tag",
            message: "At \(id.prefix(10))",
            fields: [PromptField(label: "Name", placeholder: "v1.0.0"), PromptField(label: "Message (optional, makes it annotated)")],
            confirm: "Create Tag"
        ) { f, _ in
            self.act("tag.create", ["name": f[0], "target": id, "message": f[1]], label: "Create tag", success: "Created tag \(f[0])") { _ in
                [Step("tag.delete", ["name": f[0]])]
            }
        }
    }
    func deleteTag(_ t: TagInfo) {
        ask("Delete tag \(t.name)?", "This only deletes the local tag. You can undo this.", confirm: "Delete") {
            self.act("tag.delete", ["name": t.name], label: "Delete tag", success: "Deleted tag \(t.name)") { _ in
                [Step("ref.set", ["name": "refs/tags/\(t.name)", "target": t.oid])]
            }
        }
    }
    func pushTag(_ t: TagInfo) { act("tag.push", ["name": t.name], label: "Push tag", success: "Pushed tag \(t.name)") }

    // MARK: Stash

    func stash() {
        prompt = PromptRequest(
            title: "Stash Changes",
            fields: [PromptField(label: "Message", placeholder: "WIP on \(status?.branch ?? "HEAD")")],
            toggles: [PromptToggle(label: "Include untracked files", value: true)],
            confirm: "Stash"
        ) { f, t in
            self.act("stash.save", ["message": f[0], "untracked": t[0]], label: "Stash", success: "Stashed changes") { _ in [Step("stash.pop", ["index": 0])] }
        }
    }
    func quickStash() { act("stash.save", ["message": "", "untracked": true], label: "Stash", success: "Stashed changes") { _ in [Step("stash.pop", ["index": 0])] } }
    func stashOp(_ op: String, _ s: StashInfo) {
        switch op {
        case "drop":
            ask("Drop stash?", "\(s.message)\n\nYou can undo this.", confirm: "Drop") {
                self.act("stash.drop", ["index": s.index], label: "Drop stash", success: "Dropped stash") { _ in
                    [Step("stash.store", ["target": s.target, "message": s.message])]
                }
            }
        default:
            act("stash.\(op)", ["index": s.index], label: "Stash \(op)", success: "Stash \(op) complete")
        }
    }
    func popLatest() {
        guard let s = refs?.stashes.first else { showToast("No stashes"); return }
        stashOp("pop", s)
    }

    // MARK: Remote

    func fetch() { act("fetch", label: "Fetch", success: "Fetched all remotes", then: { Task { await self.loadPRs() } }) }
    func pull(_ mode: String = "merge") { act("pull", ["mode": mode], label: "Pull", undo: restoreHead(headID)) }
    func push(force: Bool = false) {
        if force {
            ask("Force push \(status?.branch ?? "")?", "Uses --force-with-lease. Remote commits not in your branch will be overwritten. This can't be undone from here.", confirm: "Force Push") {
                self.act("push", ["force": true], label: "Push", success: "Force pushed")
            }
        } else {
            act("push", label: "Push", success: "Pushed \(status?.branch ?? "")")
        }
    }
    func addRemote() {
        prompt = PromptRequest(title: "Add Remote", fields: [PromptField(label: "Name", value: refs?.remotes.isEmpty == false ? "" : "origin"), PromptField(label: "URL", placeholder: "git@github.com:owner/repo.git")], confirm: "Add") { f, _ in
            self.act("remote.add", ["name": f[0], "url": f[1]], label: "Add remote", success: "Added remote \(f[0])") { _ in [Step("remote.remove", ["name": f[0]])] }
            Task { await self.loadForge() }
        }
    }
    func removeRemote(_ r: RemoteInfo) {
        ask("Remove remote \(r.name)?", "Its remote-tracking branches will be removed locally.", confirm: "Remove") {
            self.act("remote.remove", ["name": r.name], label: "Remove remote", success: "Removed \(r.name)") { _ in
                r.url.map { [Step("remote.add", ["name": r.name, "url": $0])] }
            }
        }
    }

    // MARK: Pull requests

    func loadForge() async {
        forge = try? await Core.call("forge.status", p())
        await loadPRs()
    }

    func loadPRs() async {
        guard let f = forge, f.provider != nil, f.installed == true, f.authenticated == true else { prs = []; return }
        prLoading = true
        defer { prLoading = false }
        do {
            let list: PullRequestList = try await Core.call("pr.list", p())
            prs = list.prs
            prError = nil
        } catch {
            prError = error.localizedDescription
        }
    }

    func pr(for branch: String) -> PullRequest? { prs.first { $0.head == branch && $0.cross != true } }

    func defaultBase() async -> String {
        (try? await Core.call("pr.default_base", p(), as: DefaultBase.self))?.base ?? "main"
    }

    func createPR(title: String, body: String, base: String, draft: Bool) async -> Bool {
        if let st = status, st.upstream == nil || st.ahead > 0 {
            guard await run("push", label: "Push", success: "Pushed \(st.branch ?? "")") != nil else { return false }
        }
        guard let out = await run("pr.create", ["title": title, "body": body, "base": base, "draft": draft], label: "Create \(forge?.noun ?? "Pull Request")") else { return false }
        showToast("Created \(forge?.noun.lowercased() ?? "pull request")\(out.url.map { ": \($0)" } ?? "")")
        await loadPRs()
        return true
    }

    func checkoutPR(_ pr: PullRequest) {
        act("pr.checkout", ["number": pr.number], label: "Checkout #\(pr.number)", success: "Checked out #\(pr.number) (\(pr.head))", undo: restoreCheckout(headRef))
    }

    func openURL(_ s: String) { if let u = URL(string: s) { NSWorkspace.shared.open(u) } }

    // MARK: Submodules & LFS

    func updateSubmodule(_ s: Submodule?) {
        var params: [String: Any] = [:]
        if let s { params["sub"] = s.path }
        act("submodule.update", params, label: "Update submodules", success: "Submodules updated")
    }
    func syncSubmodules() { act("submodule.sync", label: "Sync submodules", success: "Submodule URLs synced") }
    func addSubmodule() {
        prompt = PromptRequest(title: "Add Submodule", fields: [PromptField(label: "URL", placeholder: "https://github.com/owner/lib.git"), PromptField(label: "Path", placeholder: "vendor/lib")], confirm: "Add") { f, _ in
            self.act("submodule.add", ["url": f[0], "sub": f[1]], label: "Add submodule", success: "Added submodule \(f[1])")
        }
    }
    func openSubmodule(_ s: Submodule) {
        openInNewTab?(URL(fileURLWithPath: path).appendingPathComponent(s.path).path)
    }

    func lfsOp(_ op: String) {
        let labels = ["pull": "LFS pull", "fetch": "LFS fetch", "prune": "LFS prune", "install": "Install LFS hooks"]
        act("lfs.\(op)", label: labels[op] ?? "LFS")
    }
    func lfsTrack() {
        prompt = PromptRequest(title: "Track with Git LFS", message: "Adds a pattern to .gitattributes.", fields: [PromptField(label: "Pattern", placeholder: "*.psd")], confirm: "Track") { f, _ in
            self.act("lfs.track", ["pattern": f[0]], label: "LFS track", success: "Tracking \(f[0]) with LFS") { _ in [Step("lfs.untrack", ["pattern": f[0]])] }
        }
    }
    func lfsUntrack(_ pattern: String) {
        act("lfs.untrack", ["pattern": pattern], label: "LFS untrack", success: "Stopped tracking \(pattern)") { _ in [Step("lfs.track", ["pattern": pattern])] }
    }

    // MARK: In-progress operations & conflicts

    func continueOp() { act("op.continue", label: "Continue", success: "Continued \(status?.state ?? "")") }
    func abortOp() {
        ask("Abort \(status?.state ?? "operation")?", "Your branch returns to its state before the operation.", confirm: "Abort") {
            self.act("op.abort", label: "Abort", success: "Aborted")
        }
    }
    func take(_ side: String, _ f: FileEntry) { act("conflict.take", ["file": f.path, "side": side], label: "Resolve", success: "Resolved \(f.path.fileName) using \(side)") }
    func markResolved(_ f: FileEntry) { act("stage", ["files": [f.path]], label: "Resolve", success: "Marked \(f.path.fileName) resolved") }

    func loadConflict(_ file: String) async throws -> ConflictFile {
        try await Core.call("conflict.get", p(["file": file]))
    }

    func saveMerge(_ file: String, content: String, resolve: Bool) async -> Bool {
        let ok = await run("conflict.save", ["file": file, "content": content, "stage": resolve], label: "Save", success: resolve ? "Resolved \(file.fileName)" : "Saved \(file.fileName)") != nil
        if ok, resolve { center = .graph; selection = .wip }
        return ok
    }

    // MARK: Finder helpers

    func reveal(_ file: String) { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path).appendingPathComponent(file)]) }
    func openFile(_ file: String) { NSWorkspace.shared.open(URL(fileURLWithPath: path).appendingPathComponent(file)) }
    func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
        showToast("Copied \(s.count > 12 ? String(s.prefix(10)) : s)")
    }
}

/// Recursive file-system watcher so the UI follows changes made in editors or the terminal.
final class FSWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: @MainActor () -> Void

    init(path: String, onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        var ctx = FSEventStreamContext(version: 0, info: Unmanaged.passUnretained(self).toOpaque(), retain: nil, release: nil, copyDescription: nil)
        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let me = Unmanaged<FSWatcher>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            let relevant = list.prefix(count).contains { p in
                !(p.hasSuffix(".lock") || p.contains("/.git/objects/") || p.contains("/.git/logs/"))
            }
            if relevant { MainActor.assumeIsolated { me.onChange() } }
        }
        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagNoDefer)
        stream = FSEventStreamCreate(nil, callback, &ctx, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4, flags)
        if let stream {
            FSEventStreamSetDispatchQueue(stream, DispatchQueue.main)
            FSEventStreamStart(stream)
        }
    }

    deinit {
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }
}
