//! Thin wrapper around external tools: the user's `git` binary (network and
//! history-rewriting commands, so credential helpers, SSH agents, hooks and
//! signing behave exactly like in the terminal) plus `gh` / `glab` / `git-lfs`.
use crate::error::{Error, Result};
use std::io::Write;
use std::path::Path;
use std::process::{Command, Stdio};

const TOOL_DIRS: [&str; 4] = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"];

/// Locates an executable in the usual Homebrew / system locations, then $PATH.
pub fn find_tool(name: &str) -> Option<String> {
    let home_local = std::env::var("HOME").map(|h| format!("{h}/.local/bin")).unwrap_or_default();
    let path_var = std::env::var("PATH").unwrap_or_default();
    TOOL_DIRS
        .iter()
        .map(|d| d.to_string())
        .chain(std::iter::once(home_local))
        .chain(path_var.split(':').map(String::from))
        .filter(|d| !d.is_empty())
        .map(|d| format!("{d}/{name}"))
        .find(|p| Path::new(p).is_file())
}

fn git_bin() -> String {
    if let Ok(p) = std::env::var("LEVIATHAN_GIT") {
        return p;
    }
    find_tool("git").unwrap_or_else(|| "git".to_string())
}

fn augmented_path() -> String {
    let base = std::env::var("PATH").unwrap_or_default();
    let extra = TOOL_DIRS.join(":") + ":/usr/sbin:/sbin";
    if base.is_empty() { extra } else { format!("{base}:{extra}") }
}

pub struct Output {
    pub stdout: String,
    pub stderr: String,
}

/// Runs a program; non-zero exit becomes an error carrying stderr (or stdout).
pub fn exec(bin: &str, cwd: &Path, args: &[&str], stdin: Option<&str>, envs: &[(&str, &str)]) -> Result<Output> {
    let mut cmd = Command::new(bin);
    cmd.current_dir(cwd)
        .args(args)
        .env("PATH", augmented_path())
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("GIT_EDITOR", "true")
        .env("GIT_SEQUENCE_EDITOR", "true")
        .env("GIT_MERGE_AUTOEDIT", "no")
        .env("GH_PROMPT_DISABLED", "1")
        .env("NO_COLOR", "1")
        .env("CLICOLOR", "0")
        .stdin(if stdin.is_some() { Stdio::piped() } else { Stdio::null() })
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    for (k, v) in envs {
        cmd.env(k, v);
    }
    let mut child = cmd.spawn().map_err(|e| Error::msg(format!("failed to launch {bin}: {e}")))?;
    if let Some(input) = stdin {
        if let Some(mut si) = child.stdin.take() {
            si.write_all(input.as_bytes())?;
        }
    }
    let out = child.wait_with_output()?;
    let stdout = String::from_utf8_lossy(&out.stdout).to_string();
    let stderr = String::from_utf8_lossy(&out.stderr).to_string();
    if out.status.success() {
        Ok(Output { stdout, stderr })
    } else {
        let msg = [stderr.trim(), stdout.trim()].iter().filter(|s| !s.is_empty()).cloned().collect::<Vec<_>>().join("\n");
        let name = Path::new(bin).file_name().map(|n| n.to_string_lossy().to_string()).unwrap_or_default();
        Err(Error(if msg.is_empty() { format!("{name} {} failed", args.join(" ")) } else { msg }))
    }
}

fn merged(o: Output) -> String {
    let mut s = o.stdout;
    if !o.stderr.trim().is_empty() {
        if !s.is_empty() && !s.ends_with('\n') {
            s.push('\n');
        }
        s.push_str(&o.stderr);
    }
    s
}

pub fn git(cwd: &Path, args: &[&str]) -> Result<String> {
    run(cwd, args, None)
}

pub fn run(cwd: &Path, args: &[&str], stdin: Option<&str>) -> Result<String> {
    exec(&git_bin(), cwd, args, stdin, &[]).map(merged)
}

pub fn git_env(cwd: &Path, args: &[&str], envs: &[(&str, &str)]) -> Result<String> {
    exec(&git_bin(), cwd, args, None, envs).map(merged)
}

/// stdout only, for commands whose output is parsed.
pub fn git_stdout(cwd: &Path, args: &[&str]) -> Result<String> {
    exec(&git_bin(), cwd, args, None, &[]).map(|o| o.stdout)
}

/// Quotes a value for the POSIX shell (used for GIT_SEQUENCE_EDITOR / exec lines).
pub fn shell_quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', "'\\''"))
}
