//! Interactive rebase driven by a prepared todo list (no editor round-trips).
use crate::bail;
use crate::cli::{git_env, shell_quote};
use crate::error::Result;
use git2::{Oid, Repository, Sort};
use serde::Deserialize;
use serde_json::{json, Value};
use std::fs;

/// Commits that an interactive rebase onto `base` would replay, oldest first.
/// `base == None` means rebase from the root commit.
pub fn plan(repo: &Repository, base: Option<&str>) -> Result<Value> {
    let mut walk = repo.revwalk()?;
    walk.set_sorting(Sort::TOPOLOGICAL | Sort::REVERSE)?;
    walk.push_head()?;
    if let Some(b) = base {
        walk.hide(repo.revparse_single(b)?.peel_to_commit()?.id())?;
    }
    let mut commits = Vec::new();
    for oid in walk {
        let c = repo.find_commit(oid?)?;
        if c.parent_count() > 1 {
            bail!("the range contains merge commits ({}); interactive rebase of merges isn't supported", &c.id().to_string()[..7]);
        }
        let id = c.id().to_string();
        commits.push(json!({
            "id": id,
            "short_id": &id[..7],
            "summary": c.summary().unwrap_or(""),
            "message": c.message().unwrap_or("").trim_end(),
            "author": c.author().name().unwrap_or(""),
            "time": c.time().seconds(),
        }));
        if commits.len() > 500 {
            bail!("more than 500 commits to rebase; pick a more recent base");
        }
    }
    if commits.is_empty() {
        bail!("nothing to rebase: HEAD has no commits after the chosen base");
    }
    Ok(json!({ "commits": commits }))
}

#[derive(Deserialize)]
pub struct Step {
    pub action: String,
    pub id: String,
    pub message: Option<String>,
}

pub fn run(repo: &Repository, base: Option<&str>, steps: &[Step]) -> Result<Value> {
    let wd = crate::ops::workdir(repo)?;
    if steps.iter().all(|s| s.action == "drop") {
        bail!("all commits are dropped; use reset instead");
    }
    if let Some(first) = steps.iter().find(|s| s.action != "drop") {
        if first.action == "squash" || first.action == "fixup" {
            bail!("the oldest kept commit can't be squashed: there is nothing before it to squash into");
        }
    }
    let nanos = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
    let dir = std::env::temp_dir().join(format!("leviathan-rebase-{nanos}"));
    fs::create_dir_all(&dir)?;

    let mut todo = String::new();
    for (i, s) in steps.iter().enumerate() {
        Oid::from_str(&s.id)?;
        let action = match s.action.as_str() {
            "pick" | "reword" | "squash" | "fixup" | "drop" | "edit" => s.action.as_str(),
            other => bail!("unknown rebase action '{other}'"),
        };
        // reword is a pick followed by an amend with the new message.
        let verb = if action == "reword" { "pick" } else { action };
        todo.push_str(&format!("{verb} {}\n", s.id));
        if let Some(msg) = s.message.as_ref().filter(|m| !m.trim().is_empty()) {
            if matches!(action, "reword" | "squash" | "fixup") {
                let file = dir.join(format!("msg-{i}"));
                fs::write(&file, msg)?;
                todo.push_str(&format!(
                    "exec git commit --amend --allow-empty --no-verify --cleanup=strip -F {}\n",
                    shell_quote(&file.to_string_lossy())
                ));
            }
        }
    }
    let todo_path = dir.join("git-rebase-todo");
    fs::write(&todo_path, &todo)?;
    let editor = format!("cp {}", shell_quote(&todo_path.to_string_lossy()));

    let mut args = vec!["rebase", "-i", "--autostash"];
    match base {
        Some(b) => args.push(b),
        None => args.push("--root"),
    }
    let out = git_env(&wd, &args, &[("GIT_SEQUENCE_EDITOR", editor.as_str())])?;
    Ok(crate::ops::out(out))
}
