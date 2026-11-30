use leviathan_core::dispatch;
use serde_json::{json, Value};
use std::fs;
use std::path::{Path, PathBuf};
use std::process::Command;

fn git(dir: &Path, args: &[&str]) -> String {
    let o = Command::new("git").current_dir(dir).args(args).output().unwrap();
    assert!(o.status.success(), "git {args:?}: {}", String::from_utf8_lossy(&o.stderr));
    String::from_utf8_lossy(&o.stdout).trim().to_string()
}

struct Repo {
    _tmp: tempfile::TempDir,
    dir: PathBuf,
}

impl Repo {
    fn new() -> Repo {
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path().join("r");
        fs::create_dir_all(&dir).unwrap();
        git(&dir, &["init", "-q", "-b", "main"]);
        for (k, v) in [("user.name", "T"), ("user.email", "t@example.com"), ("commit.gpgsign", "false")] {
            git(&dir, &["config", k, v]);
        }
        std::env::set_var("LEVIATHAN_BACKUP_DIR", tmp.path().join("backups"));
        Repo { _tmp: tmp, dir }
    }
    fn call(&self, method: &str, mut p: Value) -> Value {
        p["path"] = json!(self.dir.to_str().unwrap());
        dispatch(method, &p).unwrap_or_else(|e| panic!("{method}: {}", e.0))
    }
    fn try_call(&self, method: &str, mut p: Value) -> Result<Value, String> {
        p["path"] = json!(self.dir.to_str().unwrap());
        dispatch(method, &p).map_err(|e| e.0)
    }
    fn commit(&self, file: &str, content: &str, msg: &str) -> String {
        fs::write(self.dir.join(file), content).unwrap();
        git(&self.dir, &["add", "-A"]);
        git(&self.dir, &["commit", "-qm", msg]);
        git(&self.dir, &["rev-parse", "HEAD"])
    }
    fn log(&self) -> Vec<String> {
        git(&self.dir, &["log", "--format=%s"]).lines().map(String::from).collect()
    }
}

#[test]
fn interactive_rebase_reword_squash_drop_reorder() {
    let r = Repo::new();
    let base = r.commit("a", "1", "base");
    let c1 = r.commit("b", "1", "one");
    let c2 = r.commit("c", "1", "two");
    let c3 = r.commit("d", "1", "three");
    let c4 = r.commit("e", "1", "four");

    let plan = r.call("rebase.plan", json!({ "base": base }));
    let ids: Vec<&str> = plan["commits"].as_array().unwrap().iter().map(|c| c["id"].as_str().unwrap()).collect();
    assert_eq!(ids, vec![c1.as_str(), c2.as_str(), c3.as_str(), c4.as_str()]);

    // reorder four before three, reword one, squash two into one with a new message, drop three
    r.call("rebase.interactive", json!({ "base": base, "steps": [
        { "action": "reword", "id": c1, "message": "one (reworded)" },
        { "action": "squash", "id": c2, "message": "one + two" },
        { "action": "pick", "id": c4 },
        { "action": "drop", "id": c3 },
    ]}));
    assert_eq!(r.log(), vec!["four", "one + two", "base"]);
    assert!(!r.dir.join("d").exists());
    assert_eq!(r.call("status", json!({}))["state"], "clean");

    // squashing the oldest commit is rejected up front
    let err = r.try_call("rebase.interactive", json!({ "base": base, "steps": [{ "action": "squash", "id": c4 }] })).unwrap_err();
    assert!(err.contains("oldest"));
}

#[test]
fn discard_is_undoable_through_backups() {
    let r = Repo::new();
    r.commit("f.txt", "original\n", "init");
    fs::write(r.dir.join("f.txt"), "precious edit\n").unwrap();
    fs::write(r.dir.join("new.txt"), "untracked\n").unwrap();
    let out = r.call("discard", json!({ "files": ["f.txt", "new.txt"] }));
    assert_eq!(fs::read_to_string(r.dir.join("f.txt")).unwrap(), "original\n");
    assert!(!r.dir.join("new.txt").exists());
    r.call("backup.restore", json!({ "backup": out["backup"] }));
    assert_eq!(fs::read_to_string(r.dir.join("f.txt")).unwrap(), "precious edit\n");
    assert_eq!(fs::read_to_string(r.dir.join("new.txt")).unwrap(), "untracked\n");

    // hunk discard also returns a backup
    let out = r.call("hunk.discard", json!({ "file": "f.txt", "hunk": 0 }));
    assert_eq!(fs::read_to_string(r.dir.join("f.txt")).unwrap(), "original\n");
    r.call("backup.restore", json!({ "backup": out["backup"] }));
    assert_eq!(fs::read_to_string(r.dir.join("f.txt")).unwrap(), "precious edit\n");
}

#[test]
fn merge_conflict_editor_flow_and_undo_primitives() {
    let r = Repo::new();
    let base = r.commit("f.txt", "top\nmiddle\nbottom\n", "base");
    git(&r.dir, &["checkout", "-qb", "other"]);
    r.commit("f.txt", "top\ntheirs\nbottom\n", "theirs");
    git(&r.dir, &["checkout", "-q", "main"]);
    let ours = r.commit("f.txt", "top\nours\nbottom\n", "ours");

    assert!(r.try_call("merge", json!({ "target": "other" })).is_err());
    let st = r.call("status", json!({}));
    assert_eq!(st["state"], "merge");
    assert_eq!(st["conflicted"][0]["path"], "f.txt");

    let c = r.call("conflict.get", json!({ "file": "f.txt" }));
    assert_eq!(c["conflicts"], 1);
    let seg = &c["segments"][1];
    assert_eq!(seg["kind"], "conflict");
    assert_eq!(seg["ours"], json!(["ours"]));
    assert_eq!(seg["theirs"], json!(["theirs"]));

    r.call("conflict.save", json!({ "file": "f.txt", "content": "top\nours\ntheirs\nbottom\n", "stage": true }));
    let st = r.call("status", json!({}));
    assert!(st["conflicted"].as_array().unwrap().is_empty());
    r.call("op.continue", json!({}));
    assert_eq!(r.call("status", json!({}))["state"], "clean");
    assert_eq!(fs::read_to_string(r.dir.join("f.txt")).unwrap(), "top\nours\ntheirs\nbottom\n");

    // undoing the merge commit: soft reset + resume the merge, then committing again recreates it
    let merge_commit = git(&r.dir, &["rev-parse", "HEAD"]);
    let theirs = git(&r.dir, &["rev-parse", "other"]);
    r.call("reset", json!({ "target": ours, "mode": "soft" }));
    r.call("merge.resume", json!({ "target": theirs, "message": "Merge other" }));
    assert_eq!(r.call("status", json!({}))["state"], "merge");
    let redo = r.call("commit", json!({ "message": "Merge other" }));
    assert_eq!(redo["parents"], json!([ours, theirs]));
    assert_ne!(git(&r.dir, &["rev-parse", "HEAD"]), merge_commit);

    // undo of a merge = reset --keep to the previous head
    r.call("reset", json!({ "target": ours, "mode": "keep" }));
    assert_eq!(git(&r.dir, &["rev-parse", "HEAD"]), ours);

    // undo of a branch delete = ref.set back to the old tip
    r.call("branch.delete", json!({ "name": "other", "force": true }));
    r.call("ref.set", json!({ "name": "refs/heads/other", "target": base }));
    assert_eq!(git(&r.dir, &["rev-parse", "other"]), base);

    // undo of a stash drop = stash.store
    fs::write(r.dir.join("f.txt"), "dirty\n").unwrap();
    r.call("stash.save", json!({ "message": "keep me", "untracked": false }));
    let stash = r.call("refs", json!({}))["stashes"][0].clone();
    r.call("stash.drop", json!({ "index": 0 }));
    r.call("stash.store", json!({ "target": stash["target"], "message": stash["message"] }));
    assert_eq!(r.call("refs", json!({}))["stashes"][0]["target"], stash["target"]);
}

#[test]
fn lfs_patterns_submodules_and_forge_detection() {
    let r = Repo::new();
    fs::write(r.dir.join(".gitattributes"), "*.psd filter=lfs diff=lfs merge=lfs -text\n# *.zip filter=lfs\n*.txt text\n").unwrap();
    r.commit("x", "1", "init");
    let info = r.call("lfs.info", json!({}));
    assert_eq!(info["patterns"], json!(["*.psd"]));
    assert_eq!(r.call("submodules", json!({}))["submodules"], json!([]));
    assert_eq!(r.call("forge.status", json!({}))["provider"], Value::Null);
    git(&r.dir, &["remote", "add", "origin", "git@github.com:example/demo.git"]);
    assert_eq!(r.call("forge.status", json!({}))["provider"], "github");
    assert_eq!(r.call("pr.default_base", json!({}))["base"], "main");
}

#[test]
fn highlighted_diff_and_blame() {
    let r = Repo::new();
    r.commit("lib.rs", "fn a() {}\n", "init");
    fs::write(r.dir.join("lib.rs"), "fn a() {}\n// note\n").unwrap();
    let d = r.call("diff.workdir", json!({ "file": "lib.rs", "staged": false }));
    let added = &d["hunks"][0]["lines"][1];
    assert_eq!(added["origin"], "+");
    assert_eq!(added["spans"][0][0], 1, "comment category");
    let plain = r.call("diff.workdir", json!({ "file": "lib.rs", "staged": false, "highlight": false }));
    assert!(plain["hunks"][0]["lines"][1].get("spans").is_none());
    let b = r.call("blame", json!({ "file": "lib.rs" }));
    assert_eq!(b["spans"][0][0], json!([5, "fn"]));
}
