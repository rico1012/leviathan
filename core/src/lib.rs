//! Leviathan core: a Git engine exposed to the Swift UI over a tiny C ABI.
//!
//! Every call is `lev_call(method, params_json)` and returns a JSON string that is
//! either `{"ok": <value>}` or `{"error": "<message>"}`. The returned string must be
//! released with `lev_free`.
pub mod backup;
pub mod cli;
pub mod conflict;
pub mod diff;
pub mod extras;
pub mod forge;
pub mod highlight;
pub mod rebase;
pub mod error;
pub mod graph;
pub mod insight;
pub mod ops;
pub mod refs;
pub mod status;

use error::{Error, Result};
use git2::Repository;
use serde_json::{json, Value};
use std::ffi::{CStr, CString};
use std::os::raw::c_char;

fn s(p: &Value, k: &str) -> Result<String> {
    p.get(k).and_then(|v| v.as_str()).map(String::from).ok_or_else(|| Error(format!("missing parameter '{k}'")))
}
fn os(p: &Value, k: &str) -> Option<String> {
    p.get(k).and_then(|v| v.as_str()).map(String::from)
}
fn b(p: &Value, k: &str) -> bool {
    p.get(k).and_then(|v| v.as_bool()).unwrap_or(false)
}
fn u(p: &Value, k: &str, d: usize) -> usize {
    p.get(k).and_then(|v| v.as_u64()).map(|v| v as usize).unwrap_or(d)
}
fn list(p: &Value, k: &str) -> Result<Vec<String>> {
    Ok(p.get(k)
        .and_then(|v| v.as_array())
        .ok_or_else(|| Error(format!("missing parameter '{k}'")))?
        .iter()
        .filter_map(|v| v.as_str().map(String::from))
        .collect())
}
fn open(p: &Value) -> Result<Repository> {
    Ok(Repository::open(s(p, "path")?)?)
}
fn done() -> Value {
    json!({ "output": "" })
}
fn with_backup(id: Option<String>) -> Value {
    json!({ "output": "", "backup": id })
}
fn hl(p: &Value) -> bool {
    p.get("highlight").and_then(|v| v.as_bool()).unwrap_or(true)
}

pub fn dispatch(method: &str, p: &Value) -> Result<Value> {
    use diff::HunkAction;
    match method {
        "version" => Ok(json!({ "version": env!("CARGO_PKG_VERSION") })),
        "repo.open" => ops::open_repo(&s(p, "path")?),
        "repo.init" => ops::init_repo(&s(p, "path")?),
        "repo.clone" => ops::clone(&s(p, "url")?, &s(p, "dest")?),

        "graph" => graph::graph(&open(p)?, u(p, "limit", 2000)),
        "status" => status::status(&open(p)?),
        "refs" => refs::refs(&mut open(p)?),
        "commit.detail" => diff::commit_detail(&open(p)?, &s(p, "id")?),
        "diff.commit" => diff::commit_file_diff(&open(p)?, &s(p, "id")?, &s(p, "file")?, hl(p)),
        "diff.workdir" => diff::workdir_diff(&open(p)?, &s(p, "file")?, b(p, "staged"), hl(p)),

        "stage" => status::stage(&open(p)?, &list(p, "files")?).map(|_| done()),
        "unstage" => status::unstage(&open(p)?, &list(p, "files")?).map(|_| done()),
        "stage.all" => status::stage_all(&open(p)?).map(|_| done()),
        "unstage.all" => status::unstage_all(&open(p)?).map(|_| done()),
        "discard" => status::discard(&open(p)?, &list(p, "files")?).map(|id| with_backup(Some(id))),
        "hunk.stage" => diff::apply_hunk(&open(p)?, &s(p, "file")?, u(p, "hunk", 0), HunkAction::Stage).map(|_| done()),
        "hunk.unstage" => diff::apply_hunk(&open(p)?, &s(p, "file")?, u(p, "hunk", 0), HunkAction::Unstage).map(|_| done()),
        "hunk.discard" => diff::apply_hunk(&open(p)?, &s(p, "file")?, u(p, "hunk", 0), HunkAction::Discard).map(with_backup),
        "backup.restore" => backup::restore(&open(p)?, &s(p, "backup")?).map(|_| done()),

        "commit" => ops::commit(&ops::workdir(&open(p)?)?, &s(p, "message").unwrap_or_default(), b(p, "amend")),
        "checkout" => ops::checkout(&open(p)?, &s(p, "target")?, b(p, "remote")),
        "branch.create" => ops::branch_create(&wd(p)?, &s(p, "name")?, os(p, "start").as_deref(), b(p, "checkout")),
        "branch.delete" => ops::branch_delete(&wd(p)?, &s(p, "name")?, b(p, "force"), os(p, "remote").as_deref()),
        "branch.rename" => cli_out(p, &["branch", "-m", &s(p, "old")?, &s(p, "new")?]),
        "branch.upstream" => cli_out(p, &["branch", "--set-upstream-to", &s(p, "upstream")?, &s(p, "name")?]),
        "merge" => cli_out(p, &["merge", "--no-edit", &s(p, "target")?]),
        "rebase" => cli_out(p, &["rebase", &s(p, "onto")?]),
        "cherry_pick" => cli_out(p, &["cherry-pick", &s(p, "id")?]),
        "revert" => cli_out(p, &["revert", "--no-edit", &s(p, "id")?]),
        "reset" => ops::reset(&wd(p)?, &s(p, "target")?, &s(p, "mode").unwrap_or_else(|_| "mixed".into())),
        "op.continue" => ops::continue_or_abort(&open(p)?, false),
        "op.abort" => ops::continue_or_abort(&open(p)?, true),
        "merge.resume" => ops::merge_resume(&open(p)?, &s(p, "target")?, os(p, "message").as_deref()),
        "conflict.take" => ops::conflict_take(&wd(p)?, &s(p, "file")?, &s(p, "side")?),

        "stash.save" => ops::stash_save(&wd(p)?, &s(p, "message").unwrap_or_default(), b(p, "untracked")),
        "stash.apply" => ops::stash_op(&wd(p)?, "apply", u(p, "index", 0)),
        "stash.pop" => ops::stash_op(&wd(p)?, "pop", u(p, "index", 0)),
        "stash.drop" => ops::stash_op(&wd(p)?, "drop", u(p, "index", 0)),

        "tag.create" => ops::tag_create(&wd(p)?, &s(p, "name")?, &s(p, "target")?, os(p, "message").as_deref()),
        "tag.delete" => cli_out(p, &["tag", "-d", &s(p, "name")?]),
        "tag.push" => cli_out(p, &["push", &os(p, "remote").unwrap_or_else(|| "origin".into()), &format!("refs/tags/{}", s(p, "name")?)]),

        "fetch" => cli_out(p, &["fetch", "--all", "--prune"]),
        "pull" => ops::pull(&open(p)?, &os(p, "mode").unwrap_or_else(|| "merge".into())),
        "push" => ops::push(&open(p)?, b(p, "force")),
        "remote.add" => cli_out(p, &["remote", "add", &s(p, "name")?, &s(p, "url")?]),
        "remote.remove" => cli_out(p, &["remote", "remove", &s(p, "name")?]),

        "blame" => insight::blame(&open(p)?, &s(p, "file")?, hl(p)),

        "ref.set" => cli_out(p, &["update-ref", &s(p, "name")?, &s(p, "target")?]),
        "stash.store" => cli_out(p, &["stash", "store", "-m", &s(p, "message").unwrap_or_default(), &s(p, "target")?]),

        "rebase.plan" => rebase::plan(&open(p)?, os(p, "base").as_deref()),
        "rebase.interactive" => {
            let steps: Vec<rebase::Step> = serde_json::from_value(p.get("steps").cloned().unwrap_or(json!([])))?;
            rebase::run(&open(p)?, os(p, "base").as_deref(), &steps)
        }

        "conflict.get" => conflict::get(&open(p)?, &s(p, "file")?),
        "conflict.save" => conflict::save(&open(p)?, &s(p, "file")?, &s(p, "content")?, b(p, "stage")),

        "submodules" => extras::submodules(&open(p)?),
        "submodule.update" => extras::submodule_update(&wd(p)?, os(p, "sub").as_deref()),
        "submodule.sync" => cli_out(p, &["submodule", "sync", "--recursive"]),
        "submodule.add" => cli_out(p, &["submodule", "add", "--", &s(p, "url")?, &s(p, "sub")?]),

        "lfs.info" => extras::lfs_info(&wd(p)?),
        "lfs.track" => extras::lfs(&wd(p)?, &["track", &s(p, "pattern")?]),
        "lfs.untrack" => extras::lfs(&wd(p)?, &["untrack", &s(p, "pattern")?]),
        "lfs.pull" => extras::lfs(&wd(p)?, &["pull"]),
        "lfs.fetch" => extras::lfs(&wd(p)?, &["fetch", "--all"]),
        "lfs.prune" => extras::lfs(&wd(p)?, &["prune"]),
        "lfs.install" => extras::lfs(&wd(p)?, &["install", "--local"]),

        "forge.status" => forge::status(&open(p)?),
        "pr.list" => forge::list(&open(p)?),
        "pr.create" => forge::create(&open(p)?, &s(p, "title")?, &s(p, "body").unwrap_or_default(), &s(p, "base")?, b(p, "draft")),
        "pr.checkout" => forge::checkout(&open(p)?, u(p, "number", 0) as u64),
        "pr.default_base" => forge::default_base(&open(p)?),
        "file.history" => insight::file_history(&wd(p)?, &s(p, "file")?, u(p, "limit", 500)),
        "search" => insight::search(&open(p)?, &s(p, "query")?, u(p, "max_scan", 50_000)),

        other => Err(Error(format!("unknown method '{other}'"))),
    }
}

fn wd(p: &Value) -> Result<std::path::PathBuf> {
    ops::workdir(&open(p)?)
}

fn cli_out(p: &Value, args: &[&str]) -> Result<Value> {
    Ok(ops::out(cli::git(&wd(p)?, args)?))
}

/// # Safety
/// `method` and `params` must be valid NUL-terminated UTF-8 strings (params may be NULL).
#[no_mangle]
pub unsafe extern "C" fn lev_call(method: *const c_char, params: *const c_char) -> *mut c_char {
    let response = std::panic::catch_unwind(|| {
        let method = if method.is_null() { "" } else { CStr::from_ptr(method).to_str().unwrap_or("") };
        let params: Value = if params.is_null() {
            json!({})
        } else {
            match serde_json::from_str(CStr::from_ptr(params).to_str().unwrap_or("{}")) {
                Ok(v) => v,
                Err(e) => return json!({ "error": format!("invalid params: {e}") }),
            }
        };
        match dispatch(method, &params) {
            Ok(v) => json!({ "ok": v }),
            Err(Error(m)) => json!({ "error": m }),
        }
    })
    .unwrap_or_else(|_| json!({ "error": "internal error (panic in core)" }));
    let text = serde_json::to_string(&response).unwrap_or_else(|_| "{\"error\":\"serialization failed\"}".into());
    CString::new(text).unwrap_or_else(|_| CString::new("{\"error\":\"nul byte in response\"}").unwrap()).into_raw()
}

/// # Safety
/// `ptr` must come from `lev_call` and be freed exactly once.
#[no_mangle]
pub unsafe extern "C" fn lev_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        drop(CString::from_raw(ptr));
    }
}
