//! Syntax highlighting. Lines are split into (category, text) spans so the UI can
//! pick colors that suit light and dark mode. Uses Sublime grammars via syntect,
//! with a small built-in tokenizer for languages syntect doesn't ship (Swift,
//! Kotlin, TypeScript, Dart, TOML, ...).
use std::path::Path;
use std::sync::OnceLock;
use syntect::parsing::{ParseState, Scope, ScopeStack, SyntaxReference, SyntaxSet};

pub type Span = (u8, String);

pub const PLAIN: u8 = 0;
pub const COMMENT: u8 = 1;
pub const STRING: u8 = 2;
pub const NUMBER: u8 = 3;
pub const CONSTANT: u8 = 4;
pub const KEYWORD: u8 = 5;
pub const FUNCTION: u8 = 6;
pub const TYPE: u8 = 7;
pub const TAG: u8 = 8;
pub const ATTRIBUTE: u8 = 9;

const MAX_LINE: usize = 1500;

fn syntaxes() -> &'static SyntaxSet {
    static SS: OnceLock<SyntaxSet> = OnceLock::new();
    SS.get_or_init(SyntaxSet::load_defaults_newlines)
}

fn rules() -> &'static [(Scope, u8)] {
    static R: OnceLock<Vec<(Scope, u8)>> = OnceLock::new();
    R.get_or_init(|| {
        [
            ("storage.type", KEYWORD),
            ("entity.name.function", FUNCTION),
            ("support.function", FUNCTION),
            ("variable.function", FUNCTION),
            ("entity.name.type", TYPE),
            ("entity.name.class", TYPE),
            ("entity.name.struct", TYPE),
            ("entity.name.enum", TYPE),
            ("support.type", TYPE),
            ("support.class", TYPE),
            ("entity.name.tag", TAG),
            ("entity.other.attribute-name", ATTRIBUTE),
            ("meta.annotation", ATTRIBUTE),
            ("comment", COMMENT),
            ("string", STRING),
            ("constant.numeric", NUMBER),
            ("constant", CONSTANT),
            ("variable.language", CONSTANT),
            ("keyword.operator", PLAIN),
            ("keyword", KEYWORD),
            ("storage", KEYWORD),
        ]
        .iter()
        .filter_map(|(s, c)| Scope::new(s).ok().map(|s| (s, *c)))
        .collect()
    })
}

fn categorize(stack: &ScopeStack) -> u8 {
    for scope in stack.as_slice().iter().rev() {
        for (rule, cat) in rules() {
            if rule.is_prefix_of(*scope) {
                return *cat;
            }
        }
    }
    PLAIN
}

fn push(out: &mut Vec<Span>, cat: u8, text: &str) {
    if text.is_empty() {
        return;
    }
    if let Some(last) = out.last_mut() {
        if last.0 == cat {
            last.1.push_str(text);
            return;
        }
    }
    out.push((cat, text.to_string()));
}

// MARK: - Fallback tokenizer for C-like languages

struct Lang {
    keywords: &'static [&'static str],
    constants: &'static [&'static str],
    line_comment: &'static str,
    block_comments: bool,
    single_quote_strings: bool,
}

const SWIFT: Lang = Lang {
    keywords: &["actor", "any", "as", "associatedtype", "async", "await", "break", "case", "catch", "class", "continue", "convenience", "default", "defer", "deinit", "didSet", "do", "dynamic", "else", "enum", "extension", "fallthrough", "fileprivate", "final", "for", "func", "get", "guard", "if", "import", "in", "indirect", "init", "inout", "internal", "is", "lazy", "let", "macro", "mutating", "nonisolated", "open", "operator", "override", "private", "protocol", "public", "repeat", "required", "rethrows", "return", "set", "some", "static", "struct", "subscript", "super", "switch", "throw", "throws", "try", "typealias", "unowned", "var", "weak", "where", "while", "willSet", "consume", "borrowing", "consuming", "package"],
    constants: &["true", "false", "nil", "self", "Self"],
    line_comment: "//",
    block_comments: true,
    single_quote_strings: false,
};
const KOTLIN: Lang = Lang {
    keywords: &["abstract", "annotation", "as", "break", "by", "catch", "class", "companion", "const", "constructor", "continue", "crossinline", "data", "do", "else", "enum", "external", "final", "finally", "for", "fun", "get", "if", "import", "in", "infix", "init", "inline", "inner", "interface", "internal", "is", "lateinit", "object", "open", "operator", "out", "override", "package", "private", "protected", "public", "reified", "return", "sealed", "set", "super", "suspend", "tailrec", "throw", "try", "typealias", "val", "var", "vararg", "when", "where", "while"],
    constants: &["true", "false", "null", "this"],
    line_comment: "//",
    block_comments: true,
    single_quote_strings: true,
};
const TYPESCRIPT: Lang = Lang {
    keywords: &["abstract", "as", "async", "await", "break", "case", "catch", "class", "const", "continue", "declare", "default", "delete", "do", "else", "enum", "export", "extends", "finally", "for", "from", "function", "get", "if", "implements", "import", "in", "infer", "instanceof", "interface", "is", "keyof", "let", "module", "namespace", "new", "of", "private", "protected", "public", "readonly", "return", "satisfies", "set", "static", "switch", "throw", "try", "type", "typeof", "var", "void", "while", "with", "yield"],
    constants: &["true", "false", "null", "undefined", "this", "super"],
    line_comment: "//",
    block_comments: true,
    single_quote_strings: true,
};
const DART: Lang = Lang {
    keywords: &["abstract", "as", "async", "await", "break", "case", "catch", "class", "const", "continue", "default", "do", "else", "enum", "extends", "factory", "final", "finally", "for", "get", "if", "implements", "import", "in", "is", "late", "library", "mixin", "new", "on", "part", "required", "return", "set", "static", "super", "switch", "sync", "throw", "try", "typedef", "var", "void", "while", "with", "yield"],
    constants: &["true", "false", "null", "this"],
    line_comment: "//",
    block_comments: true,
    single_quote_strings: true,
};
const ZIG: Lang = Lang {
    keywords: &["const", "var", "fn", "pub", "return", "if", "else", "while", "for", "switch", "struct", "enum", "union", "error", "try", "catch", "defer", "errdefer", "comptime", "inline", "test", "break", "continue", "and", "or", "orelse", "unreachable", "async", "await"],
    constants: &["true", "false", "null", "undefined"],
    line_comment: "//",
    block_comments: false,
    single_quote_strings: true,
};
const TOML: Lang = Lang {
    keywords: &[],
    constants: &["true", "false"],
    line_comment: "#",
    block_comments: false,
    single_quote_strings: true,
};

fn fallback_lang(path: &str) -> Option<&'static Lang> {
    let ext = Path::new(path).extension()?.to_str()?.to_ascii_lowercase();
    Some(match ext.as_str() {
        "swift" | "swiftinterface" => &SWIFT,
        "kt" | "kts" => &KOTLIN,
        "ts" | "tsx" | "mts" | "cts" => &TYPESCRIPT,
        "dart" => &DART,
        "zig" => &ZIG,
        "toml" => &TOML,
        _ => return None,
    })
}

struct Fallback {
    lang: &'static Lang,
    in_block: bool,
}

impl Fallback {
    fn line(&mut self, s: &str) -> Vec<Span> {
        let mut out = Vec::new();
        let chars: Vec<char> = s.chars().collect();
        let n = chars.len();
        let text = |a: usize, b: usize| chars[a..b].iter().collect::<String>();
        let starts = |i: usize, pat: &str| pat.chars().enumerate().all(|(k, c)| chars.get(i + k) == Some(&c));
        let mut i = 0;
        while i < n {
            if self.in_block {
                let start = i;
                while i < n && !starts(i, "*/") {
                    i += 1;
                }
                if i < n {
                    i += 2;
                    self.in_block = false;
                }
                push(&mut out, COMMENT, &text(start, i));
                continue;
            }
            let c = chars[i];
            if starts(i, self.lang.line_comment) {
                push(&mut out, COMMENT, &text(i, n));
                break;
            }
            if self.lang.block_comments && starts(i, "/*") {
                self.in_block = true;
                let start = i;
                i += 2;
                while i < n && !starts(i, "*/") {
                    i += 1;
                }
                if i < n {
                    i += 2;
                    self.in_block = false;
                }
                push(&mut out, COMMENT, &text(start, i));
                continue;
            }
            if c == '"' || c == '`' || (c == '\'' && self.lang.single_quote_strings) {
                let start = i;
                i += 1;
                while i < n && chars[i] != c {
                    if chars[i] == '\\' {
                        i += 1;
                    }
                    i += 1;
                }
                i = (i + 1).min(n);
                push(&mut out, STRING, &text(start, i));
                continue;
            }
            if c.is_ascii_digit() {
                let start = i;
                while i < n && (chars[i].is_ascii_alphanumeric() || chars[i] == '.' || chars[i] == '_') {
                    i += 1;
                }
                push(&mut out, NUMBER, &text(start, i));
                continue;
            }
            if c == '@' || c == '#' && self.lang.line_comment != "#" {
                let start = i;
                i += 1;
                while i < n && (chars[i].is_alphanumeric() || chars[i] == '_') {
                    i += 1;
                }
                push(&mut out, ATTRIBUTE, &text(start, i));
                continue;
            }
            if c.is_alphabetic() || c == '_' {
                let start = i;
                while i < n && (chars[i].is_alphanumeric() || chars[i] == '_') {
                    i += 1;
                }
                let word = text(start, i);
                let mut j = i;
                while j < n && chars[j] == ' ' {
                    j += 1;
                }
                let cat = if self.lang.keywords.contains(&word.as_str()) {
                    KEYWORD
                } else if self.lang.constants.contains(&word.as_str()) {
                    CONSTANT
                } else if chars.get(j) == Some(&'(') {
                    FUNCTION
                } else if word.chars().next().map_or(false, |f| f.is_uppercase()) {
                    TYPE
                } else {
                    PLAIN
                };
                push(&mut out, cat, &word);
                continue;
            }
            push(&mut out, PLAIN, &c.to_string());
            i += 1;
        }
        out
    }
}

// MARK: - Public stream API

enum Engine {
    Syntect(ParseState, ScopeStack),
    Fallback(Fallback),
}

/// Highlights consecutive lines of one file, carrying parser state between lines.
pub struct Highlighter {
    engine: Option<Engine>,
}

fn syntax_for(path: &str) -> Option<&'static SyntaxReference> {
    let ss = syntaxes();
    let p = Path::new(path);
    let name = p.file_name()?.to_str()?;
    if let Some(ext) = p.extension().and_then(|e| e.to_str()) {
        let ext = match ext.to_ascii_lowercase().as_str() {
            "jsx" | "mjs" | "cjs" => "js".to_string(),
            "h" | "hpp" | "hh" | "cc" | "cxx" | "mm" => "cpp".to_string(),
            "zsh" | "bash" | "fish" => "sh".to_string(),
            "yml" => "yaml".to_string(),
            "gradle" => "groovy".to_string(),
            "plist" | "svg" | "xib" | "storyboard" | "csproj" => "xml".to_string(),
            other => other.to_string(),
        };
        if let Some(s) = ss.find_syntax_by_extension(&ext) {
            return Some(s);
        }
    }
    ss.find_syntax_by_extension(name).or_else(|| match name {
        "Dockerfile" | "Podfile" | "Gemfile" | "Rakefile" | "Fastfile" => ss.find_syntax_by_extension(if name == "Dockerfile" { "sh" } else { "rb" }),
        "Makefile" | "makefile" | "GNUmakefile" => ss.find_syntax_by_name("Makefile"),
        _ => None,
    })
}

impl Highlighter {
    pub fn new(path: &str) -> Self {
        let engine = if let Some(lang) = fallback_lang(path) {
            Some(Engine::Fallback(Fallback { lang, in_block: false }))
        } else {
            syntax_for(path).map(|s| Engine::Syntect(ParseState::new(s), ScopeStack::new()))
        };
        Highlighter { engine }
    }

    pub fn enabled(&self) -> bool {
        self.engine.is_some()
    }

    pub fn line(&mut self, text: &str) -> Option<Vec<Span>> {
        let engine = self.engine.as_mut()?;
        if text.len() > MAX_LINE {
            return None;
        }
        match engine {
            Engine::Fallback(f) => Some(f.line(text)),
            Engine::Syntect(state, stack) => {
                let line = format!("{text}\n");
                let ops = state.parse_line(&line, syntaxes()).ok()?;
                let mut out = Vec::new();
                let mut last = 0;
                for (pos, op) in ops {
                    let pos = pos.min(text.len());
                    if pos > last {
                        push(&mut out, categorize(stack), &text[last..pos]);
                        last = pos;
                    }
                    let _ = stack.apply(&op);
                }
                if last < text.len() {
                    push(&mut out, categorize(stack), &text[last..]);
                }
                Some(out)
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rust_keywords_and_strings() {
        let mut h = Highlighter::new("main.rs");
        let spans = h.line("fn main() { let s = \"hi\"; // done").unwrap();
        assert!(spans.iter().any(|(c, t)| *c == KEYWORD && t.contains("fn")));
        assert!(spans.iter().any(|(c, t)| *c == STRING && t.contains("hi")));
        assert!(spans.iter().any(|(c, t)| *c == COMMENT && t.contains("done")));
        assert_eq!(spans.iter().map(|s| s.1.as_str()).collect::<String>(), "fn main() { let s = \"hi\"; // done");
    }

    #[test]
    fn swift_fallback_tracks_block_comments() {
        let mut h = Highlighter::new("App.swift");
        let a = h.line("@State private var count = 0 /* start").unwrap();
        assert_eq!(a[0], (ATTRIBUTE, "@State".into()));
        assert!(a.iter().any(|(c, t)| *c == KEYWORD && t == "private"));
        assert!(a.iter().any(|(c, t)| *c == NUMBER && t == "0"));
        let b = h.line("still comment */ func go() {}").unwrap();
        assert_eq!(b[0].0, COMMENT);
        assert!(b.iter().any(|(c, t)| *c == FUNCTION && t == "go"));
    }

    #[test]
    fn unknown_files_are_plain() {
        assert!(!Highlighter::new("notes.unknownext").enabled());
    }
}
