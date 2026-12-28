//! Source file tracking, byte spans, and line/column resolution.

use std::fmt;
use std::path::PathBuf;

/// Unique identifier for a loaded source file.
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, PartialOrd, Ord, Default)]
pub struct FileId(pub u32);

/// Half-open byte range `[start, end)` within a specific source file.
#[derive(Copy, Clone, Debug, PartialEq, Eq, Hash, Default)]
pub struct Span {
    pub file: FileId,
    pub start: u32,
    pub end: u32,
}

impl Span {
    pub const DUMMY: Span = Span {
        file: FileId(0),
        start: 0,
        end: 0,
    };

    #[inline]
    pub fn new(file: FileId, start: u32, end: u32) -> Self {
        Self { file, start, end }
    }

    #[inline]
    pub fn merge(self, other: Span) -> Span {
        if self.file != other.file {
            return self;
        }
        Span {
            file: self.file,
            start: self.start.min(other.start),
            end: self.end.max(other.end),
        }
    }

    #[inline]
    pub fn is_dummy(self) -> bool {
        self.start == 0 && self.end == 0
    }
}

/// 1-indexed line and column location.
#[derive(Copy, Clone, Debug, PartialEq, Eq)]
pub struct LineCol {
    pub line: usize,
    pub col: usize,
}

impl fmt::Display for LineCol {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}:{}", self.line, self.col)
    }
}

/// A single source file stored in the `SourceMap`.
#[derive(Clone, Debug)]
pub struct SourceFile {
    pub id: FileId,
    pub name: String,
    pub path: Option<PathBuf>,
    pub src: String,
    line_starts: Vec<u32>,
}

impl SourceFile {
    pub fn new(id: FileId, name: String, path: Option<PathBuf>, src: String) -> Self {
        let mut line_starts = vec![0u32];
        for (idx, b) in src.bytes().enumerate() {
            if b == b'\n' {
                line_starts.push((idx + 1) as u32);
            }
        }
        Self {
            id,
            name,
            path,
            src,
            line_starts,
        }
    }

    pub fn line_col(&self, offset: u32) -> LineCol {
        let clamped = offset.min(self.src.len() as u32);
        let line_idx = match self.line_starts.binary_search(&clamped) {
            Ok(i) => i,
            Err(i) => i.saturating_sub(1),
        };
        let line_start = self.line_starts[line_idx] as usize;
        let col = self.src[line_start..clamped as usize].chars().count() + 1;
        LineCol {
            line: line_idx + 1,
            col,
        }
    }

    pub fn line_text(&self, line_1based: usize) -> &str {
        if line_1based == 0 || line_1based > self.line_starts.len() {
            return "";
        }
        let start = self.line_starts[line_1based - 1] as usize;
        let end = if line_1based < self.line_starts.len() {
            self.line_starts[line_1based] as usize
        } else {
            self.src.len()
        };
        self.src[start..end].trim_end_matches(['\r', '\n'])
    }
}

/// Collection of all source files loaded during a compilation session.
#[derive(Clone, Debug, Default)]
pub struct SourceMap {
    files: Vec<SourceFile>,
}

impl SourceMap {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn add_file(&mut self, name: impl Into<String>, src: impl Into<String>) -> FileId {
        let id = FileId(self.files.len() as u32);
        self.files
            .push(SourceFile::new(id, name.into(), None, src.into()));
        id
    }

    pub fn add_disk_file(&mut self, path: PathBuf, src: String) -> FileId {
        let id = FileId(self.files.len() as u32);
        let name = path.display().to_string();
        self.files.push(SourceFile::new(id, name, Some(path), src));
        id
    }

    pub fn get(&self, id: FileId) -> Option<&SourceFile> {
        self.files.get(id.0 as usize)
    }

    pub fn files(&self) -> &[SourceFile] {
        &self.files
    }

    pub fn format_span(&self, span: Span) -> String {
        if let Some(file) = self.get(span.file) {
            let lc = file.line_col(span.start);
            format!("{}:{}", file.name, lc)
        } else {
            "<unknown>:0:0".to_string()
        }
    }
}
