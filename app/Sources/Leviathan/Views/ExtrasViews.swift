import SwiftUI

// MARK: - Pull requests

struct PullRequestSection: View {
    let store: RepoStore
    let forge: ForgeStatus
    @AppStorage("sidebarExpanded.pullRequests") private var expanded = true

    var body: some View {
        Section(isExpanded: $expanded) {
            if forge.installed != true {
                Hint(text: "Install the \(forge.name) CLI to see \(forge.noun.lowercased())s:", code: "brew install \(forge.cli ?? "gh")")
            } else if forge.authenticated != true {
                Hint(text: "Sign in to \(forge.name) from Terminal:", code: "\(forge.cli ?? "gh") auth login")
                Button("Check Again") { Task { await store.loadForge() } }.controlSize(.small)
            } else if let err = store.prError {
                Text(err).font(.caption).foregroundStyle(Palette.removed).lineLimit(4)
            } else if store.prs.isEmpty {
                Text(store.prLoading ? "Loading…" : "No open \(forge.noun.lowercased())s").font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(store.prs) { pr in PullRequestRow(store: store, pr: pr) }
            }
        } header: {
            HStack {
                Label(forge.noun + "s", systemImage: "arrow.triangle.pull")
                Spacer()
                if store.prLoading { ProgressView().controlSize(.mini) }
                Button { Task { await store.loadPRs() } } label: { Image(systemName: "arrow.clockwise") }.buttonStyle(.borderless).help("Refresh")
                Button { store.showCreatePR = true } label: { Image(systemName: "plus") }.buttonStyle(.borderless).help("Create \(forge.noun)")
                    .disabled(forge.authenticated != true)
            }
        }
    }
}

private struct Hint: View {
    let text: String
    let code: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(text).font(.caption).foregroundStyle(.secondary)
            Text(code).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                .padding(4).background(RoundedRectangle(cornerRadius: 4).fill(.quaternary))
        }
    }
}

struct PullRequestRow: View {
    let store: RepoStore
    let pr: PullRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(verbatim: "#\(pr.number)").font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                if pr.draft { Text("DRAFT").font(.system(size: 8, weight: .bold)).padding(.horizontal, 3).background(Capsule().fill(.quaternary)) }
                reviewIcon
                Text(pr.title).lineLimit(1)
            }
            Text(verbatim: "\(pr.cross == true ? "\(pr.author ?? "fork"):" : "")\(pr.head) → \(pr.base)\(pr.author.map { " · \($0)" } ?? "")").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { store.checkoutPR(pr) }
        .onTapGesture {
            if let b = store.refs?.local.first(where: { $0.name == pr.head }) ?? store.refs?.remote.first(where: { $0.name.hasSuffix("/" + pr.head) }) {
                store.jumpToCommit(b.target)
            }
        }
        .help("\(pr.title)\nDouble-click to check out")
        .contextMenu {
            Button("Check Out") { store.checkoutPR(pr) }
            Button("Open in Browser") { store.openURL(pr.url) }
            Button("Copy URL") { store.copy(pr.url) }
        }
    }

    @ViewBuilder private var reviewIcon: some View {
        switch pr.review {
        case "APPROVED": Image(systemName: "checkmark.seal.fill").foregroundStyle(Palette.added).help("Approved")
        case "CHANGES_REQUESTED": Image(systemName: "exclamationmark.bubble.fill").foregroundStyle(Palette.removed).help("Changes requested")
        case "REVIEW_REQUIRED": Image(systemName: "eye").foregroundStyle(.secondary).help("Review required")
        default: EmptyView()
        }
    }
}

struct CreatePRSheet: View {
    let store: RepoStore
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var bodyText = ""
    @State private var base = ""
    @State private var draft = false
    @State private var working = false

    private var noun: String { store.forge?.noun ?? "Pull Request" }
    private var branch: String { store.status?.branch ?? "" }
    private var bases: [String] {
        let local = store.refs?.local.map(\.name) ?? []
        let remote = store.refs?.remote.compactMap { b in b.remote.map { String(b.name.dropFirst($0.count + 1)) } } ?? []
        return Array(Set(local + remote)).filter { $0 != branch }.sorted()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Create \(noun)").font(.title2.bold())
            if branch.isEmpty {
                Text("Check out a branch first.").foregroundStyle(Palette.removed)
            } else {
                Text("From **\(branch)**\(store.status?.upstream == nil ? " (will be pushed first)" : (store.status?.ahead ?? 0) > 0 ? " (\(store.status?.ahead ?? 0) unpushed commits will be pushed)" : "")")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Form {
                Picker("Into", selection: $base) {
                    ForEach(bases.contains(base) || base.isEmpty ? bases : [base] + bases, id: \.self) { Text($0).tag($0) }
                }
                TextField("Title", text: $title)
                Toggle("Create as draft", isOn: $draft)
            }
            Text("Description").font(.callout.weight(.medium))
            TextEditor(text: $bodyText)
                .font(.system(size: 12))
                .frame(height: 140)
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.quaternary))
            HStack {
                if working { ProgressView().controlSize(.small); Text(store.busyLabel + "…").foregroundStyle(.secondary).font(.callout) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create \(noun)") {
                    working = true
                    Task {
                        let ok = await store.createPR(title: title, body: bodyText, base: base, draft: draft)
                        working = false
                        if ok { dismiss() }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(working || branch.isEmpty || title.trimmingCharacters(in: .whitespaces).isEmpty || base.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 560)
        .task {
            base = await store.defaultBase()
            if title.isEmpty {
                title = store.headRow?.summary ?? branch
                if let d: CommitDetail = try? await Core.call("commit.detail", ["path": store.path, "id": store.headID ?? ""]) { bodyText = d.body }
            }
        }
    }
}

// MARK: - Submodules

struct SubmoduleSection: View {
    let store: RepoStore
    @AppStorage("sidebarExpanded.submodules") private var expanded = true

    var body: some View {
        Section(isExpanded: $expanded) {
            ForEach(store.submodules) { s in
                HStack(spacing: 6) {
                    Image(systemName: icon(s.state)).foregroundStyle(color(s.state)).font(.system(size: 11))
                    Text(s.path).lineLimit(1)
                    Spacer()
                    if let h = s.workdirId ?? s.headId { Text(String(h.prefix(7))).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary) }
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { store.openSubmodule(s) }
                .help(help(s))
                .contextMenu {
                    Button("Open in New Tab") { store.openSubmodule(s) }.disabled(s.state == "uninitialized")
                    Button(s.state == "uninitialized" ? "Initialize & Update" : "Update") { store.updateSubmodule(s) }
                    if let u = s.url { Button("Copy URL") { store.copy(u) } }
                    Button("Reveal in Finder") { store.reveal(s.path) }
                }
            }
        } header: {
            HStack {
                Label("Submodules", systemImage: "shippingbox")
                Spacer()
                Menu {
                    Button("Update All (init + recursive)") { store.updateSubmodule(nil) }
                    Button("Sync URLs") { store.syncSubmodules() }
                    Divider()
                    Button("Add Submodule…") { store.addSubmodule() }
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }
    }

    private func icon(_ s: String) -> String {
        switch s {
        case "uninitialized": "circle.dashed"
        case "moved": "arrow.triangle.2.circlepath"
        case "dirty": "pencil.circle.fill"
        default: "checkmark.circle.fill"
        }
    }

    private func color(_ s: String) -> Color {
        switch s {
        case "uninitialized": .secondary
        case "moved": Palette.renamed
        case "dirty": Palette.modified
        default: Palette.added
        }
    }

    private func help(_ s: Submodule) -> String {
        let state = switch s.state {
        case "uninitialized": "Not initialized. Use Update."
        case "moved": "Checked-out commit differs from the one recorded in this repo."
        case "dirty": "Has uncommitted changes."
        default: "Up to date."
        }
        return "\(s.url ?? "")\n\(state)\nDouble-click to open."
    }
}

// MARK: - Git LFS

struct LFSSection: View {
    let store: RepoStore
    let info: LFSInfo
    @AppStorage("sidebarExpanded.lfs") private var expanded = true

    var body: some View {
        Section(isExpanded: $expanded) {
            if !info.installed {
                Hint(text: "This repo uses Git LFS but it isn't installed:", code: "brew install git-lfs")
            }
            ForEach(info.patterns, id: \.self) { p in
                Label(p, systemImage: "doc.badge.arrow.up")
                    .lineLimit(1)
                    .contextMenu { Button("Stop Tracking") { store.lfsUntrack(p) }.disabled(!info.installed) }
            }
            if info.installed {
                let missing = info.files.filter { !$0.downloaded }.count
                HStack {
                    Text("\(info.files.count) LFS file\(info.files.count == 1 ? "" : "s")" + (missing > 0 ? " · \(missing) not downloaded" : ""))
                        .font(.caption).foregroundStyle(missing > 0 ? Palette.modified : .secondary)
                    Spacer()
                    if missing > 0 { Button("Pull") { store.lfsOp("pull") }.controlSize(.mini) }
                }
            }
        } header: {
            HStack {
                Label("Git LFS", systemImage: "externaldrive.badge.icloud")
                Spacer()
                if info.installed {
                    Menu {
                        Button("Track Pattern…") { store.lfsTrack() }
                        Divider()
                        Button("Pull LFS Objects") { store.lfsOp("pull") }
                        Button("Fetch LFS Objects") { store.lfsOp("fetch") }
                        Button("Prune Old Objects") { store.lfsOp("prune") }
                        Divider()
                        Button("Install LFS Hooks in This Repo") { store.lfsOp("install") }
                    } label: { Image(systemName: "ellipsis.circle") }
                        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                }
            }
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @AppStorage("avatarsEnabled") private var avatars = true
    @AppStorage("syntaxHighlighting") private var highlighting = true

    var body: some View {
        Form {
            Section("Appearance") {
                Toggle("Show author avatars", isOn: $avatars)
                    .onChange(of: avatars) { _, _ in AvatarStore.shared.reset() }
                Text("Avatars come from GitHub (for GitHub no-reply emails) or Gravatar, which receives an MD5 hash of each author's email. Images are cached on this Mac.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Syntax highlighting in diffs and blame", isOn: $highlighting)
            }
            Section("Integrations") {
                Text("Pull requests use the GitHub CLI (gh) or GitLab CLI (glab) and their existing login. Leviathan never stores tokens.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 300)
    }
}
