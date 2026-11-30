//! Pull / merge requests via the GitHub (`gh`) and GitLab (`glab`) CLIs, so the
//! user's existing login is reused and no tokens pass through this app.
use crate::bail;
use crate::cli::{exec, find_tool};
use crate::error::{Error, Result};
use git2::Repository;
use serde_json::{json, Value};

struct Forge {
    kind: &'static str,
    bin: &'static str,
}

fn remote_url(repo: &Repository) -> Option<String> {
    let remotes = repo.remotes().ok()?;
    let name = if remotes.iter().flatten().any(|r| r == "origin") {
        "origin".to_string()
    } else {
        remotes.iter().flatten().next()?.to_string()
    };
    repo.find_remote(&name).ok()?.url().map(String::from)
}

fn detect(repo: &Repository) -> Option<(Forge, String)> {
    let url = remote_url(repo)?;
    let lower = url.to_lowercase();
    if lower.contains("github") {
        Some((Forge { kind: "github", bin: "gh" }, url))
    } else if lower.contains("gitlab") {
        Some((Forge { kind: "gitlab", bin: "glab" }, url))
    } else {
        None
    }
}

fn require(repo: &Repository) -> Result<(Forge, String)> {
    let (forge, _) = detect(repo).ok_or_else(|| Error::msg("no GitHub or GitLab remote found"))?;
    let bin = find_tool(forge.bin).ok_or_else(|| {
        Error(format!("the {} CLI is not installed. Install it with: brew install {}", forge.bin, forge.bin))
    })?;
    Ok((forge, bin))
}

/// GitHub hides private repos from accounts without access ("Could not resolve to a
/// Repository"). When `gh` has several accounts logged in, retry with each one's token
/// and remember which account worked for this remote.
fn run_gh(bin: &str, wd: &std::path::Path, url: &str, args: &[&str]) -> Result<crate::cli::Output> {
    use std::collections::HashMap;
    use std::sync::Mutex;
    static WORKS: Mutex<Option<HashMap<String, String>>> = Mutex::new(None);
    let remembered = WORKS.lock().unwrap().as_ref().and_then(|m| m.get(url).cloned());
    let with_user = |user: &str| -> Option<Result<crate::cli::Output>> {
        let token = exec(bin, wd, &["auth", "token", "--hostname", "github.com", "--user", user], None, &[]).ok()?;
        let token = token.stdout.trim().to_string();
        (!token.is_empty()).then(|| exec(bin, wd, args, None, &[("GH_TOKEN", token.as_str())]))
    };
    if let Some(user) = &remembered {
        if let Some(Ok(out)) = with_user(user) { return Ok(out); }
    }
    let first = exec(bin, wd, args, None, &[]);
    match &first {
        Err(e) if e.0.contains("Could not resolve to a Repository") => {}
        _ => return first,
    }
    for user in gh_accounts(bin, wd) {
        if remembered.as_deref() == Some(user.as_str()) { continue; }
        if let Some(Ok(out)) = with_user(&user) {
            WORKS.lock().unwrap().get_or_insert_with(HashMap::new).insert(url.to_string(), user);
            return Ok(out);
        }
    }
    first.map_err(|e| Error(format!("{}\nNone of your GitHub CLI accounts can see this repository. Sign in with one that can: gh auth login", e.0)))
}

/// Accounts logged in to github.com, from `gh auth status`.
fn gh_accounts(bin: &str, wd: &std::path::Path) -> Vec<String> {
    let text = match exec(bin, wd, &["auth", "status", "--hostname", "github.com"], None, &[]) {
        Ok(o) => format!("{}{}", o.stdout, o.stderr),
        Err(e) => e.0,
    };
    text.lines()
        .filter_map(|l| l.split_once("account ").map(|(_, rest)| rest.split_whitespace().next().unwrap_or("").to_string()))
        .filter(|u| !u.is_empty())
        .collect()
}

pub fn status(repo: &Repository) -> Result<Value> {
    let Some((forge, url)) = detect(repo) else {
        return Ok(json!({ "provider": Value::Null }));
    };
    let bin = find_tool(forge.bin);
    let wd = crate::ops::workdir(repo)?;
    let authenticated = bin.as_ref().map_or(false, |b| exec(b, &wd, &["auth", "status"], None, &[]).is_ok());
    Ok(json!({
        "provider": forge.kind,
        "cli": forge.bin,
        "installed": bin.is_some(),
        "authenticated": authenticated,
        "remote_url": url,
    }))
}

pub fn list(repo: &Repository) -> Result<Value> {
    let (forge, bin) = require(repo)?;
    let wd = crate::ops::workdir(repo)?;
    let url = remote_url(repo).unwrap_or_default();
    let mut prs = Vec::new();
    if forge.kind == "github" {
        let out = run_gh(&bin, &wd, &url, &["pr", "list", "--state", "open", "--limit", "100", "--json",
            "number,title,author,headRefName,baseRefName,isDraft,url,updatedAt,reviewDecision,isCrossRepository"])?;
        let v: Value = serde_json::from_str(&out.stdout)?;
        for p in v.as_array().cloned().unwrap_or_default() {
            prs.push(json!({
                "number": p["number"],
                "title": p["title"],
                "author": p["author"]["login"],
                "head": p["headRefName"],
                "base": p["baseRefName"],
                "draft": p["isDraft"].as_bool().unwrap_or(false),
                "url": p["url"],
                "updated_at": p["updatedAt"],
                "review": p["reviewDecision"].as_str().unwrap_or(""),
                "cross": p["isCrossRepository"].as_bool().unwrap_or(false),
            }));
        }
    } else {
        let out = exec(&bin, &wd, &["mr", "list", "--output", "json", "--per-page", "100"], None, &[])?;
        let v: Value = serde_json::from_str(&out.stdout)?;
        for p in v.as_array().cloned().unwrap_or_default() {
            prs.push(json!({
                "number": p["iid"],
                "title": p["title"],
                "author": p["author"]["username"],
                "head": p["source_branch"],
                "base": p["target_branch"],
                "draft": p["draft"].as_bool().or(p["work_in_progress"].as_bool()).unwrap_or(false),
                "url": p["web_url"],
                "updated_at": p["updated_at"],
                "review": "",
                "cross": p["source_project_id"] != p["target_project_id"],
            }));
        }
    }
    Ok(json!({ "provider": forge.kind, "prs": prs }))
}

pub fn create(repo: &Repository, title: &str, body: &str, base: &str, draft: bool) -> Result<Value> {
    let (forge, bin) = require(repo)?;
    let wd = crate::ops::workdir(repo)?;
    let head = repo.head()?;
    if !head.is_branch() {
        bail!("check out a branch to open a pull request");
    }
    let branch = head.shorthand().unwrap_or("").to_string();
    let mut args: Vec<&str> = if forge.kind == "github" {
        vec!["pr", "create", "--title", title, "--body", body, "--base", base, "--head", &branch]
    } else {
        vec!["mr", "create", "--title", title, "--description", body, "--target-branch", base, "--source-branch", &branch, "--yes"]
    };
    if draft {
        args.push("--draft");
    }
    let out = if forge.kind == "github" {
        run_gh(&bin, &wd, &remote_url(repo).unwrap_or_default(), &args)?
    } else {
        exec(&bin, &wd, &args, None, &[])?
    };
    let url = out.stdout.lines().rev().find(|l| l.starts_with("http")).unwrap_or("").to_string();
    Ok(json!({ "output": out.stdout.trim(), "url": url }))
}

pub fn checkout(repo: &Repository, number: u64) -> Result<Value> {
    let (forge, bin) = require(repo)?;
    let wd = crate::ops::workdir(repo)?;
    let n = number.to_string();
    let sub = if forge.kind == "github" { "pr" } else { "mr" };
    let out = if forge.kind == "github" {
        run_gh(&bin, &wd, &remote_url(repo).unwrap_or_default(), &[sub, "checkout", &n])?
    } else {
        exec(&bin, &wd, &[sub, "checkout", &n], None, &[])?
    };
    Ok(crate::ops::out(format!("{}{}", out.stdout, out.stderr)))
}

/// The remote's default branch (from refs/remotes/<remote>/HEAD), or main/master.
pub fn default_base(repo: &Repository) -> Result<Value> {
    for remote in repo.remotes()?.iter().flatten() {
        if let Ok(r) = repo.find_reference(&format!("refs/remotes/{remote}/HEAD")) {
            if let Some(t) = r.symbolic_target() {
                let prefix = format!("refs/remotes/{remote}/");
                return Ok(json!({ "base": t.trim_start_matches(&prefix) }));
            }
        }
    }
    for c in ["main", "master", "develop"] {
        if repo.find_branch(c, git2::BranchType::Local).is_ok() {
            return Ok(json!({ "base": c }));
        }
    }
    Ok(json!({ "base": "main" }))
}
