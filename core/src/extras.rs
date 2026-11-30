//! Submodules and Git LFS.
use crate::cli::{git, git_stdout};
use crate::error::Result;
use git2::{Repository, SubmoduleIgnore};
use serde_json::{json, Value};
use std::path::Path;
use std::sync::OnceLock;

pub fn submodules(repo: &Repository) -> Result<Value> {
    let mut list = Vec::new();
    for sm in repo.submodules()? {
        let name = sm.name().unwrap_or("").to_string();
        let path = sm.path().to_string_lossy().to_string();
        let st = repo.submodule_status(&name, SubmoduleIgnore::None).ok();
        let state = match st {
            Some(s) if s.is_wd_uninitialized() => "uninitialized",
            Some(s) if s.is_wd_modified() || s.is_index_modified() => "moved",
            Some(s) if s.is_wd_wd_modified() || s.is_wd_untracked() => "dirty",
            Some(_) => "clean",
            None => "unknown",
        };
        list.push(json!({
            "name": name,
            "path": path,
            "url": sm.url(),
            "branch": sm.branch(),
            "head_id": sm.head_id().map(|o| o.to_string()),
            "workdir_id": sm.workdir_id().map(|o| o.to_string()),
            "state": state,
        }));
    }
    Ok(json!({ "submodules": list }))
}

pub fn submodule_update(wd: &Path, path: Option<&str>) -> Result<Value> {
    let mut args = vec!["submodule", "update", "--init", "--recursive"];
    if let Some(p) = path {
        args.extend(["--", p]);
    }
    Ok(crate::ops::out(git(wd, &args)?))
}

fn lfs_installed(wd: &Path) -> bool {
    static INSTALLED: OnceLock<bool> = OnceLock::new();
    *INSTALLED.get_or_init(|| git(wd, &["lfs", "version"]).is_ok())
}

/// Patterns tracked by LFS according to .gitattributes, and the LFS files at HEAD.
pub fn lfs_info(wd: &Path) -> Result<Value> {
    let attrs = std::fs::read_to_string(wd.join(".gitattributes")).unwrap_or_default();
    let patterns: Vec<String> = attrs
        .lines()
        .map(str::trim)
        .filter(|l| !l.starts_with('#') && l.split_whitespace().any(|t| t == "filter=lfs"))
        .filter_map(|l| l.split_whitespace().next().map(String::from))
        .collect();
    let installed = lfs_installed(wd);
    let mut files = Vec::new();
    if installed && !patterns.is_empty() {
        // Format: "<oid> <*|-> <path>"; '*' = content present locally, '-' = pointer only.
        if let Ok(out) = git_stdout(wd, &["lfs", "ls-files", "--long"]) {
            for line in out.lines() {
                let mut parts = line.splitn(3, ' ');
                if let (Some(oid), Some(mark), Some(path)) = (parts.next(), parts.next(), parts.next()) {
                    files.push(json!({ "oid": oid, "downloaded": mark == "*", "path": path }));
                }
            }
        }
    }
    Ok(json!({ "installed": installed, "patterns": patterns, "files": files }))
}

pub fn lfs(wd: &Path, args: &[&str]) -> Result<Value> {
    let mut full = vec!["lfs"];
    full.extend_from_slice(args);
    Ok(crate::ops::out(git(wd, &full)?))
}
