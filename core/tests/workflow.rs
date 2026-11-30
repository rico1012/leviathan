use leviathan_core::dispatch;
use serde_json::{json, Value};
use std::fs;
use std::path::Path;
use std::process::Command;

fn call(method: &str, p: Value) -> Value {
    dispatch(method, &p).unwrap_or_else(|e| panic!("{method} failed: {}", e.0))
}

fn git(dir: &Path, args: &[&str]) {
    let ok = Command::new("git").current_dir(dir).args(args).status().unwrap().success();
    assert!(ok, "git {args:?}");
}

#[test]
fn full_workflow() {
    let tmp = tempfile::tempdir().unwrap();
    let dir = tmp.path().join("repo");
    let info = call("repo.init", json!({ "path": dir.to_str().unwrap() }));
    let path = info["path"].as_str().unwrap().to_string();
    let p = |extra: Value| {
        let mut v = extra;
        v["path"] = json!(path);
        v
    };
    git(&dir, &["config", "user.name", "Test"]);
    git(&dir, &["config", "user.email", "test@example.com"]);
    git(&dir, &["config", "commit.gpgsign", "false"]);

    // first commit
    let body: String = (1..=30).map(|i| format!("line {i}\n")).collect();
    fs::write(dir.join("a.txt"), &body).unwrap();
    let st = call("status", p(json!({})));
    assert_eq!(st["unstaged"][0]["status"], "untracked");
    call("stage.all", p(json!({})));
    call("commit", p(json!({ "message": "initial" })));

    // two separate hunks; stage only the second one
    let edited = body.replace("line 2\n", "line two\n").replace("line 28\n", "line twenty-eight\n");
    fs::write(dir.join("a.txt"), &edited).unwrap();
    let d = call("diff.workdir", p(json!({ "file": "a.txt", "staged": false })));
    assert_eq!(d["hunks"].as_array().unwrap().len(), 2);
    call("hunk.stage", p(json!({ "file": "a.txt", "hunk": 1 })));
    let staged = call("diff.workdir", p(json!({ "file": "a.txt", "staged": true })));
    assert_eq!(staged["hunks"].as_array().unwrap().len(), 1);
    assert!(staged["hunks"][0]["header"].as_str().unwrap().contains("@@ -25"));
    let unstaged = call("diff.workdir", p(json!({ "file": "a.txt", "staged": false })));
    assert_eq!(unstaged["hunks"].as_array().unwrap().len(), 1);

    // unstage it again, then discard the first hunk from the working tree
    call("hunk.unstage", p(json!({ "file": "a.txt", "hunk": 0 })));
    assert!(call("status", p(json!({})))["staged"].as_array().unwrap().is_empty());
    call("hunk.discard", p(json!({ "file": "a.txt", "hunk": 0 })));
    let now = fs::read_to_string(dir.join("a.txt")).unwrap();
    assert!(now.contains("line 2\n") && now.contains("line twenty-eight"));

    call("stage", p(json!({ "files": ["a.txt"] })));
    call("commit", p(json!({ "message": "edit\n\nbody text" })));

    // branch, commit, merge -> graph should show a merge with two lanes
    call("branch.create", p(json!({ "name": "feature", "checkout": true })));
    fs::write(dir.join("b.txt"), "feature\n").unwrap();
    call("stage.all", p(json!({})));
    call("commit", p(json!({ "message": "feature work" })));
    let head = call("status", p(json!({})))["branch"].clone();
    assert_eq!(head, "feature");
    let main = call("refs", p(json!({})))["local"]
        .as_array()
        .unwrap()
        .iter()
        .map(|b| b["name"].as_str().unwrap().to_string())
        .find(|n| n != "feature")
        .unwrap();
    call("checkout", p(json!({ "target": main })));
    fs::write(dir.join("c.txt"), "main\n").unwrap();
    call("stage.all", p(json!({})));
    call("commit", p(json!({ "message": "main work" })));
    call("merge", p(json!({ "target": "feature" })));

    let g = call("graph", p(json!({ "limit": 100 })));
    let rows = g["rows"].as_array().unwrap();
    assert_eq!(rows.len(), 5);
    assert_eq!(rows[0]["parents"].as_array().unwrap().len(), 2);
    assert_eq!(g["max_width"], 2);
    assert!(rows[0]["refs"].as_array().unwrap().iter().any(|r| r["is_current"] == true));

    // commit details + per-file diff
    let detail = call("commit.detail", p(json!({ "id": rows[0]["id"] })));
    assert_eq!(detail["parents"].as_array().unwrap().len(), 2);
    let edit_id = rows.iter().find(|r| r["summary"] == "edit").unwrap()["id"].clone();
    let cd = call("diff.commit", p(json!({ "id": edit_id, "file": "a.txt" })));
    assert_eq!(cd["additions"], 1);

    // blame, history, search
    let blame = call("blame", p(json!({ "file": "a.txt" })));
    assert_eq!(blame["lines"].as_array().unwrap().len(), 30);
    let hist = call("file.history", p(json!({ "file": "a.txt" })));
    assert_eq!(hist["entries"].as_array().unwrap().len(), 2);
    let found = call("search", p(json!({ "query": "feature" })));
    assert_eq!(found["ids"].as_array().unwrap().len(), 2, "feature work + merge commit");

    // stash round trip and tags
    fs::write(dir.join("c.txt"), "changed\n").unwrap();
    call("stash.save", p(json!({ "message": "wip", "untracked": true })));
    assert_eq!(call("refs", p(json!({})))["stashes"].as_array().unwrap().len(), 1);
    call("stash.pop", p(json!({ "index": 0 })));
    assert_eq!(fs::read_to_string(dir.join("c.txt")).unwrap(), "changed\n");
    call("tag.create", p(json!({ "name": "v1.0", "target": "HEAD", "message": "release" })));
    assert_eq!(call("refs", p(json!({})))["tags"][0]["name"], "v1.0");

    // errors come back as messages, not panics
    assert!(dispatch("checkout", &p(json!({ "target": "does-not-exist" }))).is_err());
    assert!(dispatch("nope", &json!({})).is_err());
}
