//! Working tree status and index manipulation.
use crate::error::Result;
use git2::{BranchType, IndexAddOption, Repository, RepositoryState, ResetType, StatusOptions};
use serde::Serialize;
use serde_json::{json, Value};
use std::path::Path;

#[derive(Serialize, Debug)]
pub struct FileEntry {
    pub path: String,
    pub old_path: Option<String>,
    pub status: String,
}

pub fn state_name(s: RepositoryState) -> &'static str {
    use RepositoryState::*;
    match s {
        Clean => "clean",
        Merge => "merge",
        Revert | RevertSequence => "revert",
        CherryPick | CherryPickSequence => "cherry-pick",
        Bisect => "bisect",
        Rebase | RebaseInteractive | RebaseMerge => "rebase",
        ApplyMailbox | ApplyMailboxOrRebase => "am",
    }
}

fn p2s(p: Option<&Path>) -> Option<String> {
    p.map(|p| p.to_string_lossy().to_string())
}

pub fn status(repo: &Repository) -> Result<Value> {
    let mut opts = StatusOptions::new();
    opts.include_untracked(true)
        .recurse_untracked_dirs(true)
        .renames_head_to_index(true)
        .include_ignored(false);
    let statuses = repo.statuses(Some(&mut opts))?;
    let (mut staged, mut unstaged, mut conflicted) = (vec![], vec![], vec![]);

    for e in statuses.iter() {
        let s = e.status();
        let path = e.path().unwrap_or("").to_string();
        if s.is_conflicted() {
            conflicted.push(FileEntry { path, old_path: None, status: "conflicted".into() });
            continue;
        }
        if s.is_index_new() || s.is_index_modified() || s.is_index_deleted() || s.is_index_renamed() || s.is_index_typechange() {
            let d = e.head_to_index();
            let new_path = d.as_ref().and_then(|d| p2s(d.new_file().path())).unwrap_or_else(|| path.clone());
            let kind = if s.is_index_new() {
                "added"
            } else if s.is_index_deleted() {
                "deleted"
            } else if s.is_index_renamed() {
                "renamed"
            } else if s.is_index_typechange() {
                "typechange"
            } else {
                "modified"
            };
            let old_path = if s.is_index_renamed() { d.as_ref().and_then(|d| p2s(d.old_file().path())) } else { None };
            staged.push(FileEntry { path: new_path, old_path, status: kind.into() });
        }
        if s.is_wt_new() || s.is_wt_modified() || s.is_wt_deleted() || s.is_wt_renamed() || s.is_wt_typechange() {
            let d = e.index_to_workdir();
            let new_path = d.as_ref().and_then(|d| p2s(d.new_file().path())).unwrap_or_else(|| path.clone());
            let kind = if s.is_wt_new() {
                "untracked"
            } else if s.is_wt_deleted() {
                "deleted"
            } else if s.is_wt_renamed() {
                "renamed"
            } else if s.is_wt_typechange() {
                "typechange"
            } else {
                "modified"
            };
            unstaged.push(FileEntry { path: new_path, old_path: None, status: kind.into() });
        }
    }

    let head = repo.head().ok();
    let branch = head.as_ref().filter(|h| h.is_branch()).and_then(|h| h.shorthand()).map(String::from);
    let head_id = head.as_ref().and_then(|h| h.target()).map(|o| o.to_string());
    let (mut upstream, mut ahead, mut behind) = (None, 0usize, 0usize);
    if let Some(name) = &branch {
        if let Ok(b) = repo.find_branch(name, BranchType::Local) {
            if let Ok(up) = b.upstream() {
                upstream = up.name().ok().flatten().map(String::from);
                if let (Some(l), Some(u)) = (b.get().target(), up.get().target()) {
                    if let Ok((a, bh)) = repo.graph_ahead_behind(l, u) {
                        ahead = a;
                        behind = bh;
                    }
                }
            }
        }
    }
    let state = state_name(repo.state());
    let prepared_message = if state != "clean" { repo.message().ok() } else { None };

    Ok(json!({
        "staged": staged,
        "unstaged": unstaged,
        "conflicted": conflicted,
        "state": state,
        "branch": branch,
        "head_id": head_id,
        "upstream": upstream,
        "ahead": ahead,
        "behind": behind,
        "prepared_message": prepared_message,
    }))
}

pub fn stage(repo: &Repository, files: &[String]) -> Result<()> {
    let workdir = repo.workdir().ok_or_else(|| crate::error::Error::msg("bare repository"))?.to_path_buf();
    let mut index = repo.index()?;
    for f in files {
        let p = Path::new(f);
        if workdir.join(p).symlink_metadata().is_ok() {
            index.add_path(p)?;
        } else {
            index.remove_path(p)?;
        }
    }
    index.write()?;
    Ok(())
}

pub fn unstage(repo: &Repository, files: &[String]) -> Result<()> {
    match repo.head().ok().and_then(|h| h.peel_to_commit().ok()) {
        Some(c) => repo.reset_default(Some(c.as_object()), files.iter().map(|s| s.as_str()))?,
        None => {
            let mut index = repo.index()?;
            for f in files {
                index.remove_path(Path::new(f))?;
            }
            index.write()?;
        }
    }
    Ok(())
}

pub fn stage_all(repo: &Repository) -> Result<()> {
    let mut index = repo.index()?;
    index.add_all(["*"].iter(), IndexAddOption::DEFAULT, None)?;
    index.update_all(["*"].iter(), None)?;
    index.write()?;
    Ok(())
}

pub fn unstage_all(repo: &Repository) -> Result<()> {
    match repo.head().ok().and_then(|h| h.peel_to_commit().ok()) {
        Some(c) => repo.reset(c.as_object(), ResetType::Mixed, None)?,
        None => {
            let mut index = repo.index()?;
            index.clear()?;
            index.write()?;
        }
    }
    Ok(())
}

/// Throws away working-tree changes. Untracked files are deleted, tracked files
/// are restored from the index. A backup is taken first; its id is returned.
pub fn discard(repo: &Repository, files: &[String]) -> Result<String> {
    let backup = crate::backup::save(repo, files)?;
    let workdir = repo.workdir().ok_or_else(|| crate::error::Error::msg("bare repository"))?.to_path_buf();
    let mut tracked = Vec::new();
    for f in files {
        let st = repo.status_file(Path::new(f)).unwrap_or(git2::Status::WT_NEW);
        if st.is_wt_new() {
            let full = workdir.join(f);
            if full.is_dir() {
                std::fs::remove_dir_all(&full)?;
            } else if full.symlink_metadata().is_ok() {
                std::fs::remove_file(&full)?;
            }
        } else {
            tracked.push(f.clone());
        }
    }
    if !tracked.is_empty() {
        let mut cb = git2::build::CheckoutBuilder::new();
        cb.force().disable_pathspec_match(true);
        for f in &tracked {
            cb.path(f);
        }
        repo.checkout_index(None, Some(&mut cb))?;
    }
    Ok(backup)
}
