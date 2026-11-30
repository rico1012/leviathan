//! Parses conflict markers in a working-tree file for the merge editor.
use crate::error::Result;
use git2::Repository;
use serde::Serialize;
use serde_json::{json, Value};

#[derive(Serialize, Debug, PartialEq)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum Segment {
    Common { lines: Vec<String> },
    Conflict { ours: Vec<String>, base: Option<Vec<String>>, theirs: Vec<String>, ours_label: String, theirs_label: String },
}

pub fn parse_text(text: &str) -> (Vec<Segment>, bool) {
    let trailing_newline = text.ends_with('\n');
    let body = text.strip_suffix('\n').unwrap_or(text);
    let mut segs: Vec<Segment> = Vec::new();
    let mut common: Vec<String> = Vec::new();

    enum St { Normal, Ours, Base, Theirs }
    let mut st = St::Normal;
    let (mut ours, mut base, mut theirs): (Vec<String>, Option<Vec<String>>, Vec<String>) = (vec![], None, vec![]);
    let mut ours_label = String::new();
    let mut raw: Vec<String> = Vec::new();

    for line in body.split('\n') {
        let l = line.trim_end_matches('\r');
        match st {
            St::Normal if l.starts_with("<<<<<<<") => {
                if !common.is_empty() {
                    segs.push(Segment::Common { lines: std::mem::take(&mut common) });
                }
                ours_label = l.trim_start_matches('<').trim().to_string();
                raw = vec![line.to_string()];
                st = St::Ours;
            }
            St::Normal => common.push(line.to_string()),
            St::Ours | St::Base | St::Theirs => {
                raw.push(line.to_string());
                match st {
                    St::Ours if l.starts_with("|||||||") => { base = Some(vec![]); st = St::Base; }
                    St::Ours | St::Base if l.starts_with("=======") => st = St::Theirs,
                    St::Theirs if l.starts_with(">>>>>>>") => {
                        segs.push(Segment::Conflict {
                            ours: std::mem::take(&mut ours),
                            base: base.take(),
                            theirs: std::mem::take(&mut theirs),
                            ours_label: std::mem::take(&mut ours_label),
                            theirs_label: l.trim_start_matches('>').trim().to_string(),
                        });
                        raw.clear();
                        st = St::Normal;
                    }
                    St::Ours => ours.push(line.to_string()),
                    St::Base => base.get_or_insert_with(Vec::new).push(line.to_string()),
                    St::Theirs => theirs.push(line.to_string()),
                    St::Normal => unreachable!(),
                }
            }
        }
    }
    // An unterminated conflict block is kept verbatim.
    common.extend(raw);
    if !common.is_empty() {
        segs.push(Segment::Common { lines: common });
    }
    (segs, trailing_newline)
}

pub fn get(repo: &Repository, file: &str) -> Result<Value> {
    let wd = crate::ops::workdir(repo)?;
    let bytes = std::fs::read(wd.join(file))?;
    let text = String::from_utf8_lossy(&bytes);
    let (segments, trailing_newline) = parse_text(&text);
    let conflicts = segments.iter().filter(|s| matches!(s, Segment::Conflict { .. })).count();
    Ok(json!({ "segments": segments, "trailing_newline": trailing_newline, "conflicts": conflicts }))
}

pub fn save(repo: &Repository, file: &str, content: &str, stage: bool) -> Result<Value> {
    let wd = crate::ops::workdir(repo)?;
    std::fs::write(wd.join(file), content)?;
    if stage {
        crate::status::stage(repo, &[file.to_string()])?;
    }
    Ok(json!({ "output": "" }))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_diff3_conflicts() {
        let t = "a\n<<<<<<< HEAD\nours\n||||||| base\norig\n=======\ntheirs\n>>>>>>> feature\nz\n";
        let (s, nl) = parse_text(t);
        assert!(nl);
        assert_eq!(s.len(), 3);
        assert_eq!(
            s[1],
            Segment::Conflict {
                ours: vec!["ours".into()],
                base: Some(vec!["orig".into()]),
                theirs: vec!["theirs".into()],
                ours_label: "HEAD".into(),
                theirs_label: "feature".into()
            }
        );
    }

    #[test]
    fn unterminated_block_is_kept() {
        let (s, _) = parse_text("x\n<<<<<<< HEAD\ny");
        assert_eq!(s, vec![Segment::Common { lines: vec!["x".into()] }, Segment::Common { lines: vec!["<<<<<<< HEAD".into(), "y".into()] }]);
    }
}
