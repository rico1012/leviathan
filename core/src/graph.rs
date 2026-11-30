//! Commit graph with lane layout.
//!
//! Each row describes the line segments in its top half (entering from the row
//! above into the node) and bottom half (leaving the node towards the row below),
//! so the UI can draw every row independently inside a lazily rendered list.
use crate::error::Result;
use git2::{Oid, Repository, Sort};
use serde::Serialize;
use serde_json::{json, Value};
use std::collections::HashMap;

#[derive(Serialize, Clone, Copy, Debug, PartialEq, Eq)]
pub struct Edge {
    pub from: usize,
    pub to: usize,
    pub color: usize,
}

#[derive(Serialize, Clone, Debug)]
pub struct RefLabel {
    pub name: String,
    /// head | local | remote | tag
    pub kind: String,
    pub is_current: bool,
}

#[derive(Serialize, Debug)]
pub struct GraphRow {
    pub id: String,
    pub short_id: String,
    pub summary: String,
    pub author: String,
    pub email: String,
    pub time: i64,
    pub parents: Vec<String>,
    pub refs: Vec<RefLabel>,
    pub column: usize,
    pub color: usize,
    pub top: Vec<Edge>,
    pub bottom: Vec<Edge>,
    pub width: usize,
}

pub fn ref_labels(repo: &Repository) -> Result<HashMap<Oid, Vec<RefLabel>>> {
    let mut map: HashMap<Oid, Vec<RefLabel>> = HashMap::new();
    let head = repo.head().ok();
    let head_name = head.as_ref().and_then(|h| h.name().map(String::from));
    if repo.head_detached().unwrap_or(false) {
        if let Some(oid) = head.as_ref().and_then(|h| h.target()) {
            map.entry(oid).or_default().push(RefLabel { name: "HEAD".into(), kind: "head".into(), is_current: true });
        }
    }
    for r in repo.references()? {
        let r = match r { Ok(r) => r, Err(_) => continue };
        let name = match r.name() { Some(n) => n.to_string(), None => continue };
        let (kind, short) = if let Some(s) = name.strip_prefix("refs/heads/") {
            ("local", s.to_string())
        } else if let Some(s) = name.strip_prefix("refs/remotes/") {
            if s.ends_with("/HEAD") { continue; }
            ("remote", s.to_string())
        } else if let Some(s) = name.strip_prefix("refs/tags/") {
            ("tag", s.to_string())
        } else {
            continue;
        };
        let oid = match r.peel_to_commit() { Ok(c) => c.id(), Err(_) => continue };
        let is_current = head_name.as_deref() == Some(name.as_str());
        map.entry(oid).or_default().push(RefLabel { name: short, kind: kind.into(), is_current });
    }
    for v in map.values_mut() {
        let rank = |l: &RefLabel| match (l.is_current, l.kind.as_str()) {
            (true, _) => 0,
            (_, "local") => 1,
            (_, "remote") => 2,
            _ => 3,
        };
        v.sort_by(|a, b| rank(a).cmp(&rank(b)).then(a.name.cmp(&b.name)));
    }
    Ok(map)
}

fn free_slot(lanes: &mut Vec<Option<Oid>>, colors: &mut Vec<usize>) -> usize {
    if let Some(i) = lanes.iter().position(|l| l.is_none()) {
        i
    } else {
        lanes.push(None);
        colors.push(0);
        lanes.len() - 1
    }
}

/// Lays out commits (already in display order) into lanes.
pub fn layout(commits: &[(Oid, Vec<Oid>)]) -> Vec<(usize, usize, Vec<Edge>, Vec<Edge>)> {
    let mut lanes: Vec<Option<Oid>> = Vec::new();
    let mut colors: Vec<usize> = Vec::new();
    let mut next_color = 0usize;
    let mut out = Vec::with_capacity(commits.len());

    for (oid, parents) in commits {
        let oid = *oid;
        let (col, fresh) = match lanes.iter().position(|l| *l == Some(oid)) {
            Some(i) => (i, false),
            None => {
                let i = free_slot(&mut lanes, &mut colors);
                lanes[i] = Some(oid);
                colors[i] = next_color;
                next_color += 1;
                (i, true)
            }
        };
        let color = colors[col];

        let mut top = Vec::new();
        for (i, l) in lanes.iter().enumerate() {
            if let Some(x) = l {
                if *x == oid {
                    if !(i == col && fresh) {
                        top.push(Edge { from: i, to: col, color: colors[i] });
                    }
                } else {
                    top.push(Edge { from: i, to: i, color: colors[i] });
                }
            }
        }
        for i in 0..lanes.len() {
            if i != col && lanes[i] == Some(oid) {
                lanes[i] = None;
            }
        }

        let mut bottom = Vec::new();
        let mut assigned: Vec<usize> = Vec::new();
        if parents.is_empty() {
            lanes[col] = None;
        } else {
            let p0 = parents[0];
            if let Some(j) = lanes.iter().position(|l| *l == Some(p0)) {
                lanes[col] = None;
                bottom.push(Edge { from: col, to: j, color });
            } else {
                lanes[col] = Some(p0);
                assigned.push(col);
                bottom.push(Edge { from: col, to: col, color });
            }
            for p in &parents[1..] {
                if let Some(j) = lanes.iter().position(|l| *l == Some(*p)) {
                    bottom.push(Edge { from: col, to: j, color: colors[j] });
                } else {
                    let j = free_slot(&mut lanes, &mut colors);
                    lanes[j] = Some(*p);
                    colors[j] = next_color;
                    next_color += 1;
                    assigned.push(j);
                    bottom.push(Edge { from: col, to: j, color: colors[j] });
                }
            }
        }
        for (i, l) in lanes.iter().enumerate() {
            if l.is_some() && i != col && !assigned.contains(&i) {
                bottom.push(Edge { from: i, to: i, color: colors[i] });
            }
        }
        while lanes.last().map_or(false, |l| l.is_none()) {
            lanes.pop();
            colors.pop();
        }
        out.push((col, color, top, bottom));
    }
    out
}

pub fn graph(repo: &Repository, limit: usize) -> Result<Value> {
    let mut walk = repo.revwalk()?;
    walk.set_sorting(Sort::TOPOLOGICAL | Sort::TIME)?;
    let _ = walk.push_head();
    for g in ["refs/heads", "refs/remotes", "refs/tags"] {
        let _ = walk.push_glob(g);
    }

    let mut commits = Vec::new();
    let mut has_more = false;
    for oid in walk {
        let oid = match oid { Ok(o) => o, Err(_) => continue };
        if commits.len() >= limit {
            has_more = true;
            break;
        }
        let c = repo.find_commit(oid)?;
        commits.push(c);
    }

    let shape: Vec<(Oid, Vec<Oid>)> = commits.iter().map(|c| (c.id(), c.parent_ids().collect())).collect();
    let laid = layout(&shape);
    let refs = ref_labels(repo)?;

    let mut max_width = 1;
    let mut rows = Vec::with_capacity(commits.len());
    for (c, (col, color, top, bottom)) in commits.iter().zip(laid) {
        let width = top
            .iter()
            .chain(bottom.iter())
            .flat_map(|e| [e.from, e.to])
            .chain(std::iter::once(col))
            .max()
            .unwrap_or(0)
            + 1;
        max_width = max_width.max(width);
        let id = c.id().to_string();
        let author = c.author();
        rows.push(GraphRow {
            short_id: id[..7.min(id.len())].to_string(),
            id,
            summary: c.summary().unwrap_or("").to_string(),
            author: author.name().unwrap_or("").to_string(),
            email: author.email().unwrap_or("").to_string(),
            time: c.time().seconds(),
            parents: c.parent_ids().map(|p| p.to_string()).collect(),
            refs: refs.get(&c.id()).cloned().unwrap_or_default(),
            column: col,
            color,
            top,
            bottom,
            width,
        });
    }
    Ok(json!({ "rows": rows, "max_width": max_width, "has_more": has_more }))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn oid(n: u8) -> Oid {
        Oid::from_bytes(&[n; 20]).unwrap()
    }

    #[test]
    fn linear_history_stays_in_one_lane() {
        let c = vec![(oid(3), vec![oid(2)]), (oid(2), vec![oid(1)]), (oid(1), vec![])];
        let l = layout(&c);
        assert!(l.iter().all(|r| r.0 == 0));
        assert!(l[0].2.is_empty(), "tip has no incoming edge");
        assert!(l[2].3.is_empty(), "root has no outgoing edge");
    }

    #[test]
    fn merge_opens_and_closes_a_lane() {
        // 4 = merge(3, 2); 3 -> 1; 2 -> 1; 1 root
        let c = vec![
            (oid(4), vec![oid(3), oid(2)]),
            (oid(3), vec![oid(1)]),
            (oid(2), vec![oid(1)]),
            (oid(1), vec![]),
        ];
        let l = layout(&c);
        assert_eq!(l[0].0, 0);
        assert_eq!(l[0].3, vec![Edge { from: 0, to: 0, color: 0 }, Edge { from: 0, to: 1, color: 1 }]);
        assert_eq!(l[1].0, 0);
        assert_eq!(l[2].0, 1);
        // commit 2 flows back into lane 0 where commit 1 is already expected
        assert_eq!(l[2].3, vec![Edge { from: 1, to: 0, color: 1 }, Edge { from: 0, to: 0, color: 0 }]);
        assert_eq!(l[3].0, 0);
    }

    #[test]
    fn rows_connect_bottom_to_top() {
        let c = vec![
            (oid(6), vec![oid(4)]),
            (oid(5), vec![oid(3)]),
            (oid(4), vec![oid(2), oid(3)]),
            (oid(3), vec![oid(2)]),
            (oid(2), vec![oid(1)]),
            (oid(1), vec![]),
        ];
        let l = layout(&c);
        for w in l.windows(2) {
            let mut below: Vec<usize> = w[0].3.iter().map(|e| e.to).collect();
            let mut above: Vec<usize> = w[1].2.iter().map(|e| e.from).collect();
            below.sort();
            below.dedup();
            above.sort();
            above.dedup();
            assert_eq!(below, above);
        }
    }
}
