import SwiftUI

struct RebaseItem: Identifiable, Hashable {
    let commit: RebaseCommit
    var action: String = "pick"
    var message: String = ""
    var id: String { commit.id }
}

private let actions: [(String, String, Color)] = [
    ("pick", "Pick", .primary),
    ("reword", "Reword", Palette.renamed),
    ("squash", "Squash", Palette.lane(4)),
    ("fixup", "Fixup", Palette.lane(4)),
    ("drop", "Drop", Palette.removed),
]

/// Interactive rebase editor. Commits are listed newest first, like the graph;
/// squash/fixup meld a commit into the one listed below it (its parent).
struct InteractiveRebaseSheet: View {
    let store: RepoStore
    let request: RebaseRequest
    @Environment(\.dismiss) private var dismiss
    @State private var items: [RebaseItem] = []
    @State private var error: String?
    @State private var loading = true

    private var validation: String? {
        guard let oldestKept = items.last(where: { $0.action != "drop" }) else { return "Every commit is dropped. Use Reset instead." }
        if oldestKept.action == "squash" || oldestKept.action == "fixup" {
            return "The bottom (oldest) kept commit can't be squashed: there's nothing below it to meld into."
        }
        if items.contains(where: { $0.action == "reword" && $0.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return "A reworded commit needs a message."
        }
        return nil
    }

    private var summary: String {
        let counts = Dictionary(grouping: items, by: \.action).mapValues(\.count)
        let order = ["reword", "squash", "fixup", "drop"]
        let parts = order.compactMap { a in counts[a].map { "\($0) \(a == "drop" ? "dropped" : a + "ed")" } }
        return parts.isEmpty ? "\(items.count) commits" : "\(items.count) commits · " + parts.joined(separator: ", ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Interactive Rebase").font(.title2.bold())
                Text("Rebasing \(store.status?.branch ?? "HEAD") \(request.label). Drag to reorder; newest is at the top.")
                    .foregroundStyle(.secondary).font(.callout)
            }
            if loading {
                ProgressView().frame(maxWidth: .infinity, minHeight: 200)
            } else if let error {
                ContentUnavailableView("Can't rebase this range", systemImage: "exclamationmark.triangle", description: Text(error))
                    .frame(minHeight: 200)
            } else {
                List {
                    ForEach($items) { $item in
                        RebaseRow(item: $item)
                            .contextMenu {
                                ForEach(actions, id: \.0) { a in Button(a.1) { item.action = a.0 } }
                                Divider()
                                Button("Move Up") { move(item.id, by: -1) }
                                Button("Move Down") { move(item.id, by: 1) }
                            }
                    }
                    .onMove { items.move(fromOffsets: $0, toOffset: $1) }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .frame(minHeight: 260)
            }
            HStack {
                if let v = validation, !loading, error == nil {
                    Label(v, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Palette.modified).font(.callout)
                } else {
                    Text(summary).foregroundStyle(.secondary).font(.callout)
                }
                Spacer()
                Button("Reset") { Task { await load() } }.disabled(loading)
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Start Rebase") { start() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(loading || error != nil || validation != nil)
            }
        }
        .padding(20)
        .frame(width: 760, height: 560)
        .task { await load() }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let commits = try await store.rebasePlan(base: request.base)
            items = commits.reversed().map { RebaseItem(commit: $0, message: $0.message) }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func move(_ id: String, by delta: Int) {
        guard let i = items.firstIndex(where: { $0.id == id }) else { return }
        let j = i + delta
        guard j >= 0, j < items.count else { return }
        items.swapAt(i, j)
    }

    private func start() {
        let steps: [[String: Any]] = items.reversed().map { item in
            var s: [String: Any] = ["action": item.action, "id": item.id]
            let original = item.commit.message.trimmingCharacters(in: .whitespacesAndNewlines)
            let edited = item.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if item.action == "reword" || ((item.action == "squash" || item.action == "fixup") && edited != original) {
                s["message"] = edited
            }
            return s
        }
        store.runInteractiveRebase(base: request.base, steps: steps)
        dismiss()
    }
}

private struct RebaseRow: View {
    @Binding var item: RebaseItem

    var body: some View {
        let color = actions.first { $0.0 == item.action }?.2 ?? .primary
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                Picker("", selection: $item.action) {
                    ForEach(actions, id: \.0) { a in Text(a.1).tag(a.0) }
                }
                .labelsHidden()
                .frame(width: 100)
                Text(item.commit.shortId).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary)
                Text(item.commit.summary)
                    .lineLimit(1)
                    .strikethrough(item.action == "drop")
                    .foregroundStyle(item.action == "drop" ? .secondary : color == .primary ? .primary : color)
                Spacer()
                if item.action == "squash" || item.action == "fixup" {
                    Label("into commit below", systemImage: "arrow.down.to.line").font(.caption).foregroundStyle(.secondary)
                }
                Text("\(item.commit.author) · \(Fmt.ago(item.commit.time))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            if item.action == "reword" || item.action == "squash" {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.action == "reword" ? "New message" : "Combined message (leave as is to keep git's default)")
                        .font(.caption).foregroundStyle(.secondary)
                    TextEditor(text: $item.message)
                        .font(.system(size: 12))
                        .frame(height: 54)
                        .scrollContentBackground(.hidden)
                        .padding(3)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color(nsColor: .textBackgroundColor)))
                        .overlay(RoundedRectangle(cornerRadius: 5).stroke(.quaternary))
                }
                .padding(.leading, 34)
            }
        }
        .padding(.vertical, 3)
    }
}
