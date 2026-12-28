// examples/linear_resources.grace — `must` linear obligations, checked `use mut`,
// conditional-Drop `Vec[AuditFile]`, and structural multi-error unions.

use std.fs
use std.io.IoError

pub enum ConfigError {
    EmptyFile
    InvalidPort(str)
}

pub must struct AuditFile {
    file: fs.File
}

impl AuditFile {
    pub fn open_append(path: Path) -> AuditFile with fs.Write throws IoError {
        let file = fs.File.open_append(path)?
        AuditFile { file }
    }

    pub fn append_line(mut self, line: str) throws IoError {
        self.file.write_all(line.as_bytes())?
        self.file.write_all(b"\n")?
    }

    pub fn close(take self) throws IoError {
        self.file.sync()?
        self.file.close()?
    }
}

pub fn log_event(path: Path, entry: str) with fs.Write throws IoError {
    use mut audit = AuditFile.open_append(path)?
    audit.append_line(entry)?
}

pub fn flush_all(paths: [Path], msg: str) with fs.Write throws IoError {
    var open_files: Vec[AuditFile] = []
    for p in paths {
        open_files.push(AuditFile.open_append(p)?)
    }
    for take mut f in open_files {
        f.append_line(msg)?
        f.close()?
    }
}

pub fn load_port(path: Path) -> u16 with fs.Read throws IoError | ConfigError {
    let text = fs.read_text(path)?
    let trimmed = text.trim()
    if trimmed.is_empty() { throw .EmptyFile }
    std.parse.u16(trimmed) ?? throw .InvalidPort(trimmed.to_owned())
}

test "checked use mut writes and closes file cleanly" {
    with fs.memory({:}) {
        log_event(Path.from("audit.log"), "boot ok")?
        assert fs.read_text("audit.log")? == "boot ok\n"
    }
}

test "multi-error structural union catch formats cleanly" {
    with fs.memory({"port.txt": "not-a-number\n"}) {
        let res = try load_port(Path.from("port.txt"))
        let summary = match res {
            .Ok(port) => "port=$port"
            .Err(IoError { kind: .NotFound, .. }) => "missing"
            .Err(ConfigError.InvalidPort(bad)) => "bad port: $bad"
            .Err(other) => "error: $other"
        }
        assert summary == "bad port: not-a-number"
    }
}
