import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        // Developer aid: LEVIATHAN_SNAPSHOT=/path/out.png renders the window to a PNG after launch.
        if let out = ProcessInfo.processInfo.environment["LEVIATHAN_SNAPSHOT"] {
            let delay = Double(ProcessInfo.processInfo.environment["LEVIATHAN_SNAPSHOT_DELAY"] ?? "") ?? 4
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { Self.snapshot(to: out) }
            if ProcessInfo.processInfo.environment["LEVIATHAN_SNAPSHOT_REPEAT"] != nil {
                Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in MainActor.assumeIsolated { Self.snapshot(to: out) } }
            }
        }
    }

    static func snapshot(to path: String) {
        guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: { $0.isVisible }),
              let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    /// Set by the first window; opens a repository in a new tab.
    @MainActor static var openInTab: ((String) -> Void)?
    @MainActor static var pendingOpens: [String] = []

    /// `open -a Leviathan <folder>` or dropping a folder on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for url in urls where url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                if let open = Self.openInTab { open(url.path) } else { Self.pendingOpens.append(url.path) }
            }
        }
    }
}

struct RepoStoreKey: FocusedValueKey { typealias Value = RepoStore }
struct OpenRepoKey: FocusedValueKey { typealias Value = () -> Void }

extension FocusedValues {
    var repoStore: RepoStore? {
        get { self[RepoStoreKey.self] }
        set { self[RepoStoreKey.self] = newValue }
    }
    var openRepo: (() -> Void)? {
        get { self[OpenRepoKey.self] }
        set { self[OpenRepoKey.self] = newValue }
    }
}

/// Identifies one tab. The path is restored when the app relaunches.
struct WindowRequest: Codable, Hashable {
    var id = UUID()
    var path: String?
}

@main
struct LeviathanApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        WindowGroup("Leviathan", id: "repo", for: WindowRequest.self) { $request in
            RootView(request: $request)
        } defaultValue: {
            WindowRequest()
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .handlesExternalEvents(matching: [])
        .commands { RepoCommands() }

        Settings { SettingsView() }
    }
}

struct RepoCommands: Commands {
    @FocusedValue(\.repoStore) var store
    @FocusedValue(\.openRepo) var openRepo
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("New Tab") { openWindow(id: "repo", value: WindowRequest()) }
                .keyboardShortcut("t")
            Button("Open Repository…") { openRepo?() }
                .keyboardShortcut("o")
                .disabled(openRepo == nil)
        }
        CommandMenu("Repository") {
            Button(store?.undoStack.last.map { "Undo \($0.label)" } ?? "Undo Git Action") { store?.undo() }
                .keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(store?.canUndo != true)
            Button(store?.redoStack.last.map { "Redo \($0.label)" } ?? "Redo Git Action") { store?.redo() }
                .keyboardShortcut("z", modifiers: [.command, .option, .shift])
                .disabled(store?.canRedo != true)
            Divider()
            Button("Refresh") { Task { await store?.refresh() } }.keyboardShortcut("r")
            Divider()
            Button("Fetch All") { store?.fetch() }.keyboardShortcut("f", modifiers: [.command, .shift])
            Button("Pull") { store?.pull() }.keyboardShortcut("p", modifiers: [.command, .shift])
            Button("Push") { store?.push() }.keyboardShortcut("u", modifiers: [.command, .shift])
            Divider()
            Button("New Branch…") { store?.newBranch() }.keyboardShortcut("b", modifiers: [.command, .shift])
            Button("Create Pull Request…") { store?.showCreatePR = true }
                .disabled(store?.forge?.authenticated != true)
            Button("Stash…") { store?.stash() }.keyboardShortcut("s", modifiers: [.command, .shift])
            Button("Pop Latest Stash") { store?.popLatest() }
            Divider()
            Button("Stage All") { store?.stageAll() }.keyboardShortcut("a", modifiers: [.command, .shift])
            Button("Show Working Changes") { store?.selectWIP() }.keyboardShortcut("0")
            Divider()
            Button("Add Submodule…") { store?.addSubmodule() }
            Button("Track Files with Git LFS…") { store?.lfsTrack() }.disabled(store?.lfs?.installed != true)
        }
    }
}

enum Recents {
    private static let key = "recentRepositories"
    static var all: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
    static func add(_ path: String) {
        var list = all.filter { $0 != path }
        list.insert(path, at: 0)
        UserDefaults.standard.set(Array(list.prefix(15)), forKey: key)
    }
    static func remove(_ path: String) { UserDefaults.standard.set(all.filter { $0 != path }, forKey: key) }
}

/// Which window shows which repository, so a repo is only ever open in one tab.
@MainActor enum OpenRepos {
    private final class Weak { weak var window: NSWindow?; init(_ w: NSWindow) { window = w } }
    private static var map: [String: Weak] = [:]

    static func window(for path: String) -> NSWindow? {
        guard let w = map[path]?.window, w.isVisible else { map[path] = nil; return nil }
        return w
    }
    static func register(_ path: String, _ window: NSWindow?) { if let window { map[path] = Weak(window) } }
    static func unregister(_ path: String, _ window: NSWindow?) { if map[path]?.window === window { map[path] = nil } }
}

/// Makes every window join one native tab group, so repos open as tabs.
struct WindowTabbing: NSViewRepresentable {
    var onWindow: (NSWindow) -> Void = { _ in }

    final class Probe: NSView {
        var onWindow: (NSWindow) -> Void = { _ in }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            onWindow(window)
            window.tabbingMode = .preferred
            window.tabbingIdentifier = "LeviathanRepository"
            // Windows SwiftUI has already shown don't join a group on their own: merge explicitly.
            DispatchQueue.main.async {
                guard window.tabbedWindows?.count ?? 1 <= 1 else { return }
                let host = NSApp.windows.first { other in
                    other !== window && other.isVisible && other.tabbingIdentifier == window.tabbingIdentifier
                }
                host?.addTabbedWindow(window, ordered: .above)
                window.makeKeyAndOrderFront(nil)
            }
        }
    }
    func makeNSView(context: Context) -> NSView {
        let p = Probe()
        p.onWindow = onWindow
        return p
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

@MainActor private var handledLaunchArgument = false

struct RootView: View {
    @Binding var request: WindowRequest
    @State private var store: RepoStore?
    @State private var error: String?
    @State private var hostWindow: NSWindow?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Group {
            if let store {
                RepoView(store: store) {
                    OpenRepos.unregister(store.path, hostWindow)
                    self.store = nil
                    request.path = nil
                }
                .id(store.path)
            } else {
                WelcomeView(open: { path in Task { await open(path) } }, openInNewTab: { openWindow(id: "repo", value: WindowRequest(path: $0)) }, pick: pickFolder)
                    .navigationTitle("New Tab")
            }
        }
        .frame(minWidth: 1080, minHeight: 660)
        .background(WindowTabbing { hostWindow = $0 })
        .onDisappear { if let store { OpenRepos.unregister(store.path, hostWindow) } }
        .task {
            if AppDelegate.openInTab == nil {
                AppDelegate.openInTab = { p in openWindow(id: "repo", value: WindowRequest(path: p)) }
                for p in AppDelegate.pendingOpens { openWindow(id: "repo", value: WindowRequest(path: p)) }
                AppDelegate.pendingOpens = []
            }
            guard store == nil else { return }
            // `open Leviathan.app --args /path/to/repo` opens that repository directly.
            var isDir: ObjCBool = false
            var launchArg: String?
            if !handledLaunchArgument, let arg = CommandLine.arguments.dropFirst().last(where: { !$0.hasPrefix("-") }),
               FileManager.default.fileExists(atPath: arg, isDirectory: &isDir), isDir.boolValue {
                handledLaunchArgument = true
                launchArg = arg
            }
            if let path = request.path {
                await open(path)
                if let launchArg, URL(fileURLWithPath: launchArg).standardized.path != URL(fileURLWithPath: path).standardized.path {
                    openWindow(id: "repo", value: WindowRequest(path: launchArg))
                }
            } else if let launchArg {
                await open(launchArg)
            }
        }
        .focusedSceneValue(\.repoStore, store)
        .focusedSceneValue(\.openRepo, pickFolder)
        .alert("Could not open repository", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(error ?? "") }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Open Repository"
        if panel.runModal() == .OK, let url = panel.url { Task { await open(url.path) } }
    }

    @MainActor
    private func open(_ path: String) async {
        do {
            let info: RepoInfo = try await Core.call("repo.open", ["path": path])
            for _ in 0..<20 where hostWindow == nil { try? await Task.sleep(for: .milliseconds(25)) }
            if let existing = OpenRepos.window(for: info.path), existing !== hostWindow {
                // Already open in another tab: show that one; drop this tab if it was empty.
                existing.makeKeyAndOrderFront(nil)
                if store == nil { hostWindow?.close() }
                return
            }
            Recents.add(info.path)
            if let old = store { OpenRepos.unregister(old.path, hostWindow) }
            OpenRepos.register(info.path, hostWindow)
            let s = RepoStore(info: info)
            s.openInNewTab = { p in openWindow(id: "repo", value: WindowRequest(path: p)) }
            store = s
            request.path = info.path
            await s.refresh()
        } catch {
            self.error = error.localizedDescription
            request.path = nil
        }
    }
}
