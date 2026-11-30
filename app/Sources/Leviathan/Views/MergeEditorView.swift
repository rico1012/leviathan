import SwiftUI

enum MergePick: Hashable { case ours, theirs, oursThenTheirs, theirsThenOurs, base }

/// Conflict editor: pick a side per conflict (or both), review and edit the
/// result, then save and mark the file resolved.
struct MergeEditorView: View {
    let store: RepoStore
    let file: String

    @State private var data: ConflictFile?
    @State private var picks: [Int: MergePick] = [:]
    @State private var output = ""
    @State private var editedByHand = false
    @State private var applying = false
    @State private var error: String?

    private var conflictIndices: [Int] { data?.segments.indices.filter { data?.segments[$0].kind == "conflict" } ?? [] }
    private var resolvedCount: Int { conflictIndices.filter { picks[$0] != nil }.count }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let error {
                ContentUnavailableView("Can't open merge editor", systemImage: "exclamationmark.triangle", description: Text(error))
            } else if let data {
                VSplitView {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(data.segments.enumerated()), id: \.offset) { i, seg in
                                if seg.kind == "conflict" {
                                    ConflictCard(segment: seg, number: (conflictIndices.firstIndex(of: i) ?? 0) + 1, pick: picks[i]) { choose(i, $0) }
                                } else {
                                    CommonBlock(lines: seg.lines ?? [])
                                }
                            }
                        }
                        .padding(12)
                    }
                    .frame(minHeight: 200)
                    .background(Color(nsColor: .textBackgroundColor))

                    VStack(alignment: .leading, spacing: 0) {
                        HStack {
                            Text("Output").font(.headline)
                            if editedByHand {
                                Text("edited by hand; choosing a side above regenerates it").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            let remaining = output.split(separator: "\n", omittingEmptySubsequences: false).filter { $0.hasPrefix("<<<<<<<") }.count
                            if remaining > 0 {
                                Label("\(remaining) unresolved", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Palette.modified).font(.caption)
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        TextEditor(text: $output)
                            .font(.system(size: 12, design: .monospaced))
                            .scrollContentBackground(.hidden)
                            .background(Color(nsColor: .textBackgroundColor))
                            .onChange(of: output) { _, _ in if !applying { editedByHand = true } }
                    }
                    .frame(minHeight: 160)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: file) { await load() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button { store.center = .graph } label: { Label("Graph", systemImage: "chevron.left") }
                .keyboardShortcut(.escape, modifiers: [])
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Palette.removed)
            Text("Merge Conflict").font(.headline)
            Text(file).font(.system(.callout, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            if data != nil {
                Text("\(resolvedCount) of \(conflictIndices.count) resolved").font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("All Ours") { conflictIndices.forEach { picks[$0] = .ours }; regenerate() }
            Button("All Theirs") { conflictIndices.forEach { picks[$0] = .theirs }; regenerate() }
            Button("Reload") { Task { await load() } }
            Button("Save") { save(resolve: false) }
            Button("Save & Mark Resolved") { save(resolve: true) }
                .buttonStyle(.borderedProminent)
                .tint(Palette.added)
                .keyboardShortcut("s", modifiers: .command)
        }
        .controlSize(.small)
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(.bar)
    }

    private func load() async {
        do {
            data = try await store.loadConflict(file)
            picks = [:]
            error = nil
            regenerate()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func choose(_ i: Int, _ p: MergePick) {
        picks[i] = picks[i] == p ? nil : p
        regenerate()
    }

    private func regenerate() {
        guard let data else { return }
        var lines: [String] = []
        for (i, seg) in data.segments.enumerated() {
            if seg.kind != "conflict" {
                lines += seg.lines ?? []
                continue
            }
            let ours = seg.ours ?? [], theirs = seg.theirs ?? []
            switch picks[i] {
            case .ours: lines += ours
            case .theirs: lines += theirs
            case .oursThenTheirs: lines += ours + theirs
            case .theirsThenOurs: lines += theirs + ours
            case .base: lines += seg.base ?? []
            case nil:
                lines.append("<<<<<<< \(seg.oursLabel ?? "ours")")
                lines += ours
                if let b = seg.base { lines.append("|||||||"); lines += b }
                lines.append("=======")
                lines += theirs
                lines.append(">>>>>>> \(seg.theirsLabel ?? "theirs")")
            }
        }
        applying = true
        output = lines.joined(separator: "\n") + (data.trailingNewline ? "\n" : "")
        editedByHand = false
        DispatchQueue.main.async { applying = false }
    }

    private func save(resolve: Bool) {
        let hasMarkers = output.split(separator: "\n", omittingEmptySubsequences: false).contains { $0.hasPrefix("<<<<<<<") || $0.hasPrefix(">>>>>>>") }
        let go = { Task { _ = await store.saveMerge(file, content: output, resolve: resolve) } }
        if resolve && hasMarkers {
            store.ask("Conflict markers remain", "The output still contains conflict markers. Mark the file resolved anyway?", confirm: "Mark Resolved") { _ = go() }
        } else {
            _ = go()
        }
    }
}

private struct CommonBlock: View {
    let lines: [String]
    @State private var expanded = false

    var body: some View {
        let collapsible = lines.count > 8 && !expanded
        VStack(alignment: .leading, spacing: 0) {
            if collapsible {
                ForEach(Array(lines.prefix(3).enumerated()), id: \.offset) { _, l in codeLine(l) }
                Button("⋯ \(lines.count - 6) unchanged lines") { expanded = true }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 3)
                ForEach(Array(lines.suffix(3).enumerated()), id: \.offset) { _, l in codeLine(l) }
            } else {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, l in codeLine(l) }
            }
        }
        .opacity(0.75)
    }

    private func codeLine(_ l: String) -> some View {
        Text(l.isEmpty ? " " : l.replacingOccurrences(of: "\t", with: "    "))
            .font(.system(size: 12, design: .monospaced))
            .lineLimit(1)
    }
}

private struct ConflictCard: View {
    let segment: ConflictSegment
    let number: Int
    let pick: MergePick?
    let choose: (MergePick) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Conflict \(number)").font(.callout.weight(.semibold))
                if pick != nil { Image(systemName: "checkmark.circle.fill").foregroundStyle(Palette.added) }
                Spacer()
                Button("Both: ours first") { choose(.oursThenTheirs) }
                    .background(pick == .oursThenTheirs ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 5))
                Button("Both: theirs first") { choose(.theirsThenOurs) }
                    .background(pick == .theirsThenOurs ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 5))
                if segment.base != nil {
                    Button("Base") { choose(.base) }
                        .background(pick == .base ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 5))
                }
            }
            .controlSize(.small)
            .padding(8)
            .background(.bar)

            HStack(alignment: .top, spacing: 0) {
                side(title: "Ours", label: segment.oursLabel, lines: segment.ours ?? [], color: Palette.lane(0), selected: pick == .ours || pick == .oursThenTheirs || pick == .theirsThenOurs) { choose(.ours) }
                Divider()
                side(title: "Theirs", label: segment.theirsLabel, lines: segment.theirs ?? [], color: Palette.lane(1), selected: pick == .theirs || pick == .oursThenTheirs || pick == .theirsThenOurs) { choose(.theirs) }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(pick == nil ? Palette.removed.opacity(0.6) : Palette.added.opacity(0.6), lineWidth: 1.5))
    }

    private func side(title: String, label: String?, lines: [String], color: Color, selected: Bool, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: action) {
                HStack(spacing: 6) {
                    Image(systemName: selected ? "checkmark.square.fill" : "square")
                    Text(title).fontWeight(.semibold)
                    if let label, !label.isEmpty { Text(label).foregroundStyle(.secondary).lineLimit(1) }
                    Spacer()
                }
                .font(.callout)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Use \(title.lowercased())")
            VStack(alignment: .leading, spacing: 0) {
                if lines.isEmpty {
                    Text("(no lines)").font(.caption).foregroundStyle(.tertiary).padding(6)
                }
                ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                    Text(l.isEmpty ? " " : l.replacingOccurrences(of: "\t", with: "    "))
                        .font(.system(size: 12, design: .monospaced))
                        .lineLimit(1)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(.bottom, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(color.opacity(selected ? 0.20 : 0.07))
    }
}
