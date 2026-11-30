//! Diffs for commits and the working tree, plus hunk-level staging.
use crate::bail;
use crate::error::Result;
use git2::{ApplyLocation, ApplyOptions, Commit, Delta, Diff, DiffFindOptions, DiffOptions, Oid, Patch, Repository};
use serde::Serialize;
use serde_json::{json, Value};
use std::path::Path;

const MAX_LINES: usize = 20_000;

#[derive(Serialize)]
pub struct DiffLine {
    pub origin: String,
    pub old_no: Option<u32>,
    pub new_no: Option<u32>,
    pub content: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub spans: Option<Vec<crate::highlight::Span>>,
}

#[derive(Serialize)]
pub struct Hunk {
    pub header: String,
    pub lines: Vec<DiffLine>,
}

#[derive(Serialize)]
pub struct FileDiff {
    pub path: String,
    pub old_path: Option<String>,
    pub status: String,
    pub binary: bool,
    pub hunks: Vec<Hunk>,
    pub additions: usize,
    pub deletions: usize,
    pub truncated: bool,
}

pub fn delta_status(d: Delta) -> &'static str {
    match d {
        Delta::Added => "added",
        Delta::Deleted => "deleted",
        Delta::Modified => "modified",
        Delta::Renamed => "renamed",
        Delta::Copied => "copied",
        Delta::Typechange => "typechange",
        Delta::Untracked => "untracked",
        Delta::Conflicted => "conflicted",
        _ => "modified",
    }
}

fn base_opts() -> DiffOptions {
    let mut o = DiffOptions::new();
    o.context_lines(3).interhunk_lines(0);
    o
}

fn path_str(p: Option<&Path>) -> Option<String> {
    p.map(|p| p.to_string_lossy().to_string())
}

fn empty_diff(path: &str) -> FileDiff {
    FileDiff {
        path: path.to_string(),
        old_path: None,
        status: "unmodified".into(),
        binary: false,
        hunks: vec![],
        additions: 0,
        deletions: 0,
        truncated: false,
    }
}

fn patch_to_file(diff: &Diff, idx: usize, highlight: bool) -> Result<FileDiff> {
    let delta = diff.get_delta(idx).ok_or_else(|| crate::error::Error::msg("no such delta"))?;
    let path = path_str(delta.new_file().path()).or_else(|| path_str(delta.old_file().path())).unwrap_or_default();
    let old = path_str(delta.old_file().path());
    let status = delta_status(delta.status()).to_string();
    let old_path = if old.as_deref() != Some(path.as_str()) { old } else { None };

    let patch = Patch::from_diff(diff, idx)?;
    let mut fd = FileDiff { path, old_path, status, binary: false, hunks: vec![], additions: 0, deletions: 0, truncated: false };
    let patch = match patch {
        Some(p) => p,
        None => {
            fd.binary = true;
            return Ok(fd);
        }
    };
    if patch.delta().flags().contains(git2::DiffFlags::BINARY) {
        fd.binary = true;
        return Ok(fd);
    }
    let (_, adds, dels) = patch.line_stats()?;
    fd.additions = adds;
    fd.deletions = dels;
    let mut total = 0;
    let mut old_hl = highlight.then(|| crate::highlight::Highlighter::new(&fd.path));
    let mut new_hl = highlight.then(|| crate::highlight::Highlighter::new(&fd.path));
    for h in 0..patch.num_hunks() {
        let (hunk, n) = patch.hunk(h)?;
        let header = String::from_utf8_lossy(hunk.header()).trim_end().to_string();
        let mut lines = Vec::with_capacity(n);
        for l in 0..n {
            let line = patch.line_in_hunk(h, l)?;
            let origin = match line.origin() {
                '+' | '-' | ' ' => line.origin().to_string(),
                '>' | '<' | '=' => "\\".to_string(),
                _ => continue,
            };
            let content = if origin == "\\" {
                "\\ No newline at end of file".to_string()
            } else {
                String::from_utf8_lossy(line.content()).trim_end_matches(['\n', '\r']).to_string()
            };
            // Old and new sides are parsed separately so multi-line constructs stay consistent.
            let spans = match origin.as_str() {
                "-" => old_hl.as_mut().and_then(|h| h.line(&content)),
                "+" => new_hl.as_mut().and_then(|h| h.line(&content)),
                " " => {
                    let _ = old_hl.as_mut().and_then(|h| h.line(&content));
                    new_hl.as_mut().and_then(|h| h.line(&content))
                }
                _ => None,
            };
            lines.push(DiffLine { origin, old_no: line.old_lineno(), new_no: line.new_lineno(), content, spans });
            total += 1;
        }
        fd.hunks.push(Hunk { header, lines });
        if total > MAX_LINES {
            fd.truncated = true;
            break;
        }
    }
    Ok(fd)
}

fn commit_diff<'r>(repo: &'r Repository, c: &Commit) -> Result<Diff<'r>> {
    let tree = c.tree()?;
    let parent_tree = if c.parent_count() > 0 { Some(c.parent(0)?.tree()?) } else { None };
    let mut o = base_opts();
    let mut d = repo.diff_tree_to_tree(parent_tree.as_ref(), Some(&tree), Some(&mut o))?;
    let mut fo = DiffFindOptions::new();
    fo.renames(true);
    d.find_similar(Some(&mut fo))?;
    Ok(d)
}

pub fn commit_detail(repo: &Repository, id: &str) -> Result<Value> {
    let c = repo.find_commit(Oid::from_str(id)?)?;
    let d = commit_diff(repo, &c)?;
    let n = d.deltas().len();
    let mut files = Vec::with_capacity(n);
    for (i, delta) in d.deltas().enumerate() {
        let path = path_str(delta.new_file().path()).or_else(|| path_str(delta.old_file().path())).unwrap_or_default();
        let old = path_str(delta.old_file().path());
        let (mut adds, mut dels) = (0, 0);
        if n <= 400 {
            if let Ok(Some(p)) = Patch::from_diff(&d, i) {
                if let Ok((_, a, r)) = p.line_stats() {
                    adds = a;
                    dels = r;
                }
            }
        }
        files.push(json!({
            "path": path,
            "old_path": if old.as_deref() != Some(path.as_str()) { old } else { None },
            "status": delta_status(delta.status()),
            "additions": adds,
            "deletions": dels,
        }));
    }
    let a = c.author();
    let cm = c.committer();
    let full = c.id().to_string();
    Ok(json!({
        "id": full,
        "short_id": &full[..7],
        "summary": c.summary().unwrap_or(""),
        "message": c.message().unwrap_or(""),
        "author": a.name().unwrap_or(""),
        "email": a.email().unwrap_or(""),
        "time": a.when().seconds(),
        "committer": cm.name().unwrap_or(""),
        "committer_email": cm.email().unwrap_or(""),
        "commit_time": cm.when().seconds(),
        "parents": c.parent_ids().map(|p| p.to_string()).collect::<Vec<_>>(),
        "files": files,
    }))
}

pub fn commit_file_diff(repo: &Repository, id: &str, file: &str, highlight: bool) -> Result<Value> {
    let c = repo.find_commit(Oid::from_str(id)?)?;
    let d = commit_diff(repo, &c)?;
    for (i, delta) in d.deltas().enumerate() {
        let np = path_str(delta.new_file().path());
        let op = path_str(delta.old_file().path());
        if np.as_deref() == Some(file) || op.as_deref() == Some(file) {
            return Ok(serde_json::to_value(patch_to_file(&d, i, highlight)?)?);
        }
    }
    Ok(serde_json::to_value(empty_diff(file))?)
}

fn head_tree(repo: &Repository) -> Option<git2::Tree<'_>> {
    repo.head().ok().and_then(|h| h.peel_to_tree().ok())
}

pub fn workdir_diff(repo: &Repository, file: &str, staged: bool, highlight: bool) -> Result<Value> {
    let mut o = base_opts();
    o.pathspec(file).disable_pathspec_match(true);
    let d = if staged {
        repo.diff_tree_to_index(head_tree(repo).as_ref(), None, Some(&mut o))?
    } else {
        o.include_untracked(true).recurse_untracked_dirs(true).show_untracked_content(true);
        repo.diff_index_to_workdir(None, Some(&mut o))?
    };
    if d.deltas().len() == 0 {
        return Ok(serde_json::to_value(empty_diff(file))?);
    }
    Ok(serde_json::to_value(patch_to_file(&d, 0, highlight)?)?)
}

#[derive(Clone, Copy)]
pub enum HunkAction {
    Stage,
    Unstage,
    Discard,
}

/// Applies exactly one hunk (by index, as shown by `workdir_diff`) to the index
/// or the working tree.
/// Returns a backup id when the working tree was modified (discard), for undo.
pub fn apply_hunk(repo: &Repository, file: &str, hunk: usize, action: HunkAction) -> Result<Option<String>> {
    if let HunkAction::Stage = action {
        if repo.status_file(Path::new(file)).map(|s| s.is_wt_new()).unwrap_or(false) {
            return crate::status::stage(repo, &[file.to_string()]).map(|_| None);
        }
    }
    let mut o = base_opts();
    o.pathspec(file).disable_pathspec_match(true);
    let (diff, loc) = match action {
        HunkAction::Stage => (repo.diff_index_to_workdir(None, Some(&mut o))?, ApplyLocation::Index),
        HunkAction::Unstage => {
            o.reverse(true);
            (repo.diff_tree_to_index(head_tree(repo).as_ref(), None, Some(&mut o))?, ApplyLocation::Index)
        }
        HunkAction::Discard => {
            o.reverse(true);
            (repo.diff_index_to_workdir(None, Some(&mut o))?, ApplyLocation::WorkDir)
        }
    };
    if diff.deltas().len() == 0 {
        bail!("no changes for {file}");
    }
    let backup = match action {
        HunkAction::Discard => Some(crate::backup::save(repo, &[file.to_string()])?),
        _ => None,
    };
    let mut seen = 0usize;
    let mut matched = false;
    {
        let mut ao = ApplyOptions::new();
        ao.hunk_callback(|_h| {
            let keep = seen == hunk;
            if keep {
                matched = true;
            }
            seen += 1;
            keep
        });
        repo.apply(&diff, loc, Some(&mut ao))?;
    }
    if !matched {
        bail!("hunk {hunk} no longer exists; refresh and try again");
    }
    Ok(backup)
}
