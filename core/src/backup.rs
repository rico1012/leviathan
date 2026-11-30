//! Copies of working-tree files taken before destructive actions (discard), so
//! that they can be undone. Stored under ~/Library/Application Support/Leviathan.
use crate::error::{Error, Result};
use git2::Repository;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

fn root() -> PathBuf {
    if let Ok(dir) = std::env::var("LEVIATHAN_BACKUP_DIR") {
        return PathBuf::from(dir);
    }
    let home = std::env::var("HOME").unwrap_or_else(|_| "/tmp".into());
    PathBuf::from(home).join("Library/Application Support/Leviathan/backups")
}

fn copy_recursive(src: &Path, dst: &Path) -> Result<()> {
    let meta = fs::symlink_metadata(src)?;
    if meta.is_dir() {
        fs::create_dir_all(dst)?;
        for e in fs::read_dir(src)? {
            let e = e?;
            copy_recursive(&e.path(), &dst.join(e.file_name()))?;
        }
    } else {
        if let Some(p) = dst.parent() {
            fs::create_dir_all(p)?;
        }
        fs::copy(src, dst)?;
    }
    Ok(())
}

/// Saves the current working-tree versions of `files`; returns the backup id.
pub fn save(repo: &Repository, files: &[String]) -> Result<String> {
    let wd = repo.workdir().ok_or_else(|| Error::msg("bare repository"))?;
    let nanos = SystemTime::now().duration_since(UNIX_EPOCH).map(|d| d.as_nanos()).unwrap_or(0);
    let id = format!("{nanos}-{}", std::process::id());
    let dir = root().join(&id);
    fs::create_dir_all(dir.join("files"))?;
    let mut manifest = String::new();
    for f in files {
        let src = wd.join(f);
        if fs::symlink_metadata(&src).is_ok() {
            copy_recursive(&src, &dir.join("files").join(f))?;
            manifest.push_str(f);
            manifest.push('\n');
        }
    }
    fs::write(dir.join("manifest"), manifest)?;
    fs::write(dir.join("workdir"), wd.to_string_lossy().as_bytes())?;
    prune_old();
    Ok(id)
}

pub fn restore(repo: &Repository, id: &str) -> Result<()> {
    if id.contains('/') || id.contains("..") {
        return Err(Error::msg("invalid backup id"));
    }
    let wd = repo.workdir().ok_or_else(|| Error::msg("bare repository"))?;
    let dir = root().join(id);
    let manifest = fs::read_to_string(dir.join("manifest")).map_err(|_| Error::msg("backup no longer exists"))?;
    for f in manifest.lines().filter(|l| !l.is_empty()) {
        copy_recursive(&dir.join("files").join(f), &wd.join(f))?;
    }
    Ok(())
}

/// Keeps backups for a week.
fn prune_old() {
    let Ok(entries) = fs::read_dir(root()) else { return };
    let week = std::time::Duration::from_secs(7 * 24 * 3600);
    for e in entries.flatten() {
        if let Ok(age) = e.metadata().and_then(|m| m.modified()).map(|m| m.elapsed().unwrap_or_default()) {
            if age > week {
                let _ = fs::remove_dir_all(e.path());
            }
        }
    }
}
