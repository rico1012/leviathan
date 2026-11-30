import AppKit
import SwiftUI

struct WelcomeView: View {
    let open: (String) -> Void
    var openInNewTab: (String) -> Void = { _ in }
    let pick: () -> Void

    @State private var recents = Recents.all
    @State private var showClone = false
    @State private var showInit = false
    @State private var error: String?

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 18) {
                Spacer()
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 96, height: 96)
                    .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
                    .padding(.leading, -8)
                Text("Leviathan").font(.system(size: 40, weight: .bold, design: .rounded))
                Text("A fast, native Git client.").font(.title3).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 10) {
                    WelcomeButton(icon: "folder", title: "Open a repository", subtitle: "Browse to a folder on this Mac", action: pick)
                    WelcomeButton(icon: "arrow.down.circle", title: "Clone a repository", subtitle: "From GitHub, GitLab or any URL") { showClone = true }
                    WelcomeButton(icon: "plus.rectangle.on.folder", title: "Start a new repository", subtitle: "Run git init in a folder") { showInit = true }
                }
                .padding(.top, 12)
                Spacer()
            }
            .padding(48)
            .frame(maxWidth: .infinity, alignment: .leading)

            Divider()

            VStack(alignment: .leading, spacing: 0) {
                Text("Recent").font(.headline).padding(.horizontal, 20).padding(.vertical, 16)
                if recents.isEmpty {
                    Text("Repositories you open appear here.").foregroundStyle(.secondary).padding(.horizontal, 20)
                    Spacer()
                } else {
                    List {
                        ForEach(recents, id: \.self) { path in
                            Button { open(path) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "folder.fill").foregroundStyle(Palette.lane(0))
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(path.fileName).font(.body.weight(.medium))
                                        Text(path.replacingOccurrences(of: NSHomeDirectory(), with: "~")).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.vertical, 4)
                            .contextMenu {
                                Button("Open in New Tab") { openInNewTab(path) }
                                Button("Remove from Recents") { Recents.remove(path); recents = Recents.all }
                                Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) }
                            }
                        }
                    }
                    .listStyle(.inset)
                }
            }
            .frame(width: 380)
            .background(.background.secondary)
        }
        .sheet(isPresented: $showClone) { CloneSheet { path in showClone = false; open(path) } }
        .sheet(isPresented: $showInit) { InitSheet { path in showInit = false; open(path) } }
    }
}

private struct WelcomeButton: View {
    let icon: String
    let title: String
    let subtitle: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: icon).font(.title2).frame(width: 32).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.semibold))
                    Text(subtitle).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(12)
            .frame(width: 360)
            .contentShape(Rectangle())
            .rowHighlight()
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
    }
}

struct CloneSheet: View {
    let done: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var url = ""
    @State private var parent = (NSHomeDirectory() as NSString).appendingPathComponent("Developer")
    @State private var folder = ""
    @State private var working = false
    @State private var error: String?

    private var derivedName: String {
        let last = url.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? ""
        return last.hasSuffix(".git") ? String(last.dropLast(4)) : last
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Clone a Repository").font(.title2.bold())
            Form {
                TextField("URL", text: $url, prompt: Text("https://github.com/owner/repo.git"))
                HStack {
                    TextField("Where", text: $parent)
                    Button("Choose…") {
                        let p = NSOpenPanel()
                        p.canChooseDirectories = true
                        p.canChooseFiles = false
                        p.canCreateDirectories = true
                        if p.runModal() == .OK, let u = p.url { parent = u.path }
                    }
                }
                TextField("Folder name", text: $folder, prompt: Text(derivedName.isEmpty ? "repo" : derivedName))
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
            HStack {
                if working { ProgressView().controlSize(.small); Text("Cloning…").foregroundStyle(.secondary) }
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Clone") { clone() }.keyboardShortcut(.defaultAction).disabled(url.isEmpty || working)
            }
        }
        .padding(24)
        .frame(width: 520)
    }

    private func clone() {
        let name = folder.isEmpty ? derivedName : folder
        let dest = (parent as NSString).appendingPathComponent(name)
        working = true
        error = nil
        Task {
            do {
                let info: RepoInfo = try await Core.call("repo.clone", ["url": url, "dest": dest])
                done(info.path)
            } catch { self.error = error.localizedDescription }
            working = false
        }
    }
}

struct InitSheet: View {
    let done: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var dir = ""
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Repository").font(.title2.bold())
            HStack {
                TextField("Folder", text: $dir, prompt: Text("/path/to/project"))
                Button("Choose…") {
                    let p = NSOpenPanel()
                    p.canChooseDirectories = true
                    p.canChooseFiles = false
                    p.canCreateDirectories = true
                    if p.runModal() == .OK, let u = p.url { dir = u.path }
                }
            }
            if let error { Text(error).foregroundStyle(.red).font(.callout) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create") {
                    Task {
                        do {
                            let info: RepoInfo = try await Core.call("repo.init", ["path": dir])
                            done(info.path)
                        } catch { self.error = error.localizedDescription }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(dir.isEmpty)
            }
        }
        .padding(24)
        .frame(width: 480)
    }
}
