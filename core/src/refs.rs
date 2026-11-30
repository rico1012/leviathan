//! Branches, remotes, tags and stashes for the sidebar.
use crate::error::Result;
use git2::{BranchType, Repository};
use serde_json::{json, Value};

pub fn refs(repo: &mut Repository) -> Result<Value> {
    let mut stashes = Vec::new();
    let _ = repo.stash_foreach(|index, message, oid| {
        stashes.push(json!({ "index": index, "message": message, "target": oid.to_string() }));
        true
    });

    let mut local = Vec::new();
    for b in repo.branches(Some(BranchType::Local))? {
        let (b, _) = b?;
        let name = b.name()?.unwrap_or("").to_string();
        let target = b.get().target();
        let (mut upstream, mut ahead, mut behind) = (None, 0usize, 0usize);
        if let Ok(up) = b.upstream() {
            upstream = up.name().ok().flatten().map(String::from);
            if let (Some(l), Some(u)) = (target, up.get().target()) {
                if let Ok((a, bh)) = repo.graph_ahead_behind(l, u) {
                    ahead = a;
                    behind = bh;
                }
            }
        }
        local.push(json!({
            "name": name,
            "full_name": b.get().name().unwrap_or(""),
            "target": target.map(|t| t.to_string()).unwrap_or_default(),
            "is_head": b.is_head(),
            "upstream": upstream,
            "ahead": ahead,
            "behind": behind,
            "remote": Value::Null,
        }));
    }

    let mut remote = Vec::new();
    for b in repo.branches(Some(BranchType::Remote))? {
        let (b, _) = b?;
        let name = b.name()?.unwrap_or("").to_string();
        if name.ends_with("/HEAD") {
            continue;
        }
        let remote_name = name.split_once('/').map(|(r, _)| r.to_string());
        let target = b.get().target().or_else(|| b.get().resolve().ok().and_then(|r| r.target()));
        remote.push(json!({
            "name": name,
            "full_name": b.get().name().unwrap_or(""),
            "target": target.map(|t| t.to_string()).unwrap_or_default(),
            "is_head": false,
            "upstream": Value::Null,
            "ahead": 0,
            "behind": 0,
            "remote": remote_name,
        }));
    }

    let mut tags = Vec::new();
    for name in repo.tag_names(None)?.iter().flatten() {
        let target = repo
            .revparse_single(&format!("refs/tags/{name}"))
            .ok()
            .and_then(|o| o.peel_to_commit().ok())
            .map(|c| c.id().to_string())
            .unwrap_or_default();
        let oid = repo.refname_to_id(&format!("refs/tags/{name}")).map(|o| o.to_string()).unwrap_or_default();
        tags.push(json!({ "name": name, "target": target, "oid": oid }));
    }

    let mut remotes = Vec::new();
    for name in repo.remotes()?.iter().flatten() {
        let url = repo.find_remote(name).ok().and_then(|r| r.url().map(String::from));
        remotes.push(json!({ "name": name, "url": url }));
    }

    Ok(json!({
        "local": local,
        "remote": remote,
        "tags": tags,
        "stashes": stashes,
        "remotes": remotes,
        "detached": repo.head_detached().unwrap_or(false),
    }))
}
