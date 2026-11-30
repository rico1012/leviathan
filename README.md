<p align="center"><img src="assets/icon-1024.png" width="160" alt="Leviathan icon"></p>

# Leviathan

A fast, native macOS Git client with a visual commit graph and built-in code insight.
**SwiftUI** front end, **Rust** engine (libgit2 via `git2`, plus the system `git` CLI).

```
core/   Rust crate `leviathan-core` → static lib exposing a C ABI (lev_call / lev_free)
app/    Swift package: SwiftUI app linking the static lib through the CLeviathan module
scripts/build.sh   builds both and assembles build/Leviathan.app
```

## Build & run

Requires Xcode 15+ (macOS 14+) and Rust (`rustup`).

```sh
make run        # build core + app, assemble build/Leviathan.app, open it
make test       # Rust unit + end-to-end workflow tests
open build/Leviathan.app --args /path/to/repo   # open a repo directly
```

## Features

| Area | What's there |
| --- | --- |
| Repos | Open, clone, init, recent list, auto-refresh via FSEvents |
| Commit graph | Lane layout computed in Rust, colored lanes, merge nodes, author initials, branch/tag pills (local + remote merged), `// WIP` row, keyboard ↑/↓, load more |
| Staging | Unstaged / staged lists, stage/unstage/discard file, **stage / unstage / discard individual hunks**, stage all |
| Commit | Summary + description, 72-char counter, amend (prefills message), ⌘↩. Runs real `git commit`, so hooks and GPG/SSH signing work |
| Diffs | Unified and split views, line numbers, binary/large-file handling, rename detection |
| Branches | Create (at HEAD/any commit), checkout (double-click; remote branches auto-track), rename, delete (local / remote, force fallback), set upstream, ahead/behind counts |
| Merge / rebase | Merge into current, rebase current onto, cherry-pick, revert, reset soft/mixed/hard |
| Conflicts | Banner for in-progress merge/rebase/cherry-pick/revert with Continue/Abort; per-file Ours/Theirs/Mark resolved |
| Remotes | Fetch all (prune), pull (merge / ff-only / rebase), push (auto `-u` for new branches, force-with-lease), add/remove remotes |
| Stash & tags | Stash (with message / untracked), apply, pop, drop; create lightweight/annotated tags, push, delete |
| Code insight | **Blame** with per-hunk author/date/summary and an age heatmap, **file history** (follows renames) with diff per revision, commit **search** by message/author/SHA |
| Interactive rebase | Right-click a commit → *Interactive Rebase from Here…*: drag to reorder, pick / reword / squash / fixup / drop, edit messages, validation before start (autostash) |
| Undo / redo | ⌥⌘Z / ⇧⌥⌘Z and toolbar buttons for commit, amend, merge commits, merge, rebase, pull, cherry-pick, revert, checkout, branch/tag delete, stash drop and discards (discarded files are backed up for 7 days in `~/Library/Application Support/Leviathan/backups`) |
| Pull requests | GitHub via `gh`, GitLab via `glab` (detected from the remote, uses their existing login): list with draft/review state, PR badges on branches, check out, open in browser, create (pushes first) |
| 3-way merge editor | Opens for conflicted files: per-conflict Ours / Theirs / Both / Base, editable result, Save or Save & Mark Resolved (⌘S) |
| Submodules & LFS | Submodule list with state, init/update/sync/add, open in a new tab; LFS patterns, track/untrack, pull/fetch/prune, pointer-file banners in diffs, install hint when git-lfs is missing |
| Tabs | Native macOS window tabs (⌘T), `open -a Leviathan <folder>` opens a tab, a repo is only ever open once, tabs restore on relaunch |
| Avatars & highlighting | GitHub/Gravatar avatars in graph and inspector; syntect syntax highlighting in diffs and blame (plus fallbacks for Swift, Kotlin, TS, Dart, Zig, TOML). Both toggleable in Settings (⌘,) |

## Architecture notes

- Reads (graph, status, diffs, blame, search) and index edits (staging, hunks) use libgit2: fast and no subprocesses.
- Network and history-rewriting commands shell out to `git`, so SSH agents, credential helpers (osxkeychain), hooks, LFS and signing behave exactly like in the terminal. `LEVIATHAN_GIT` overrides the git binary.
- Each FFI call is stateless JSON: `lev_call("graph", {"path": ..., "limit": 2000})` → `{"ok": ...}` or `{"error": "..."}`.
- Developer aid: `LEVIATHAN_SNAPSHOT=/tmp/shot.png` renders the window to a PNG after launch.

## License

MIT, see [LICENSE](LICENSE).
