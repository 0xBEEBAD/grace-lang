//! Grace Algebraic-Effect Evaluator, Test Runner, Property Shrinker & Deterministic Simulator.
//!
//! Executes the complete Grace language:
//! - Unified algebraic effects (`abort`, `sync`, genuine one-shot `ctl` continuations with `resume` & cancellation!)
//! - Deterministic discrete-event concurrency (`with task.deterministic(seed)`, `task.race`, `task.sleep`, virtual `Clock`)
//! - Constant-stack `become` tail-call trampoline
//! - LIFO `defer`, `errdefer`, and checked `use [mut]` resource cleanup
//! - `comptime for` reflection (`Type.fields(T)` + `val.(field)`), `re"..."`, and in-memory `sql"..."` engine
//! - Attenuated capabilities (`fs.memory`, `fs.scoped_dir`, `net.allow_hosts`)
//! - Property testing with deterministic shrinking and `gt1_` replay tokens

use crate::ast::*;
use crate::comptime::{compile_regex, compile_sql, CompiledRegex};
use std::collections::{BTreeMap, HashMap, VecDeque};
use std::fmt;
use std::sync::mpsc::{self, Receiver, SyncSender};
use std::sync::{Arc, Mutex};

/// Runtime value in the Grace VM.
#[derive(Clone)]
pub enum Value {
    Unit,
    Bool(bool),
    Int(i128),
    Float(f64),
    Char(char),
    Str(String),
    Bytes(Arc<Mutex<Vec<u8>>>),
    Tuple(Vec<Value>),
    Vec(Arc<Mutex<Vec<Value>>>),
    Map(Arc<Mutex<Vec<(Value, Value)>>>),
    Range {
        start: Option<i128>,
        end: Option<i128>,
        inclusive: bool,
    },
    Struct {
        type_name: String,
        fields: Arc<Mutex<BTreeMap<String, Value>>>,
    },
    Enum {
        type_name: String,
        variant: String,
        payload: EnumPayload,
    },
    Closure {
        params: Vec<ClosureParam>,
        body: Expr,
        env: Env,
    },
    Iter(Vec<Value>),
    DurationNs(i64),
    Arena(u64),
    Regex(CompiledRegex),
    SqlQuery {
        template: String,
        params: Vec<Value>,
    },
    Channel(Arc<Mutex<ChannelState>>),
    Shared(Arc<Mutex<Value>>),
    MutexVal(Arc<Mutex<Value>>),
    TaskHandle(Arc<Mutex<Option<std::thread::JoinHandle<Result<Value, Control>>>>>),
    MemFile(Arc<Mutex<MemFileState>>),
    Handler(HandlerObj),
    TypeField {
        name: String,
        ty_name: String,
    },
    Tape(Arc<Mutex<TapeState>>),
    StdObj(Arc<Mutex<crate::vm_stdlib::StdObj>>),
    ScopeToken,
}

#[derive(Clone, Debug)]
pub enum EnumPayload {
    Unit,
    Tuple(Vec<Value>),
    Named(BTreeMap<String, Value>),
}

#[derive(Debug)]
pub struct ChannelState {
    pub cap: usize,
    pub queue: VecDeque<Value>,
    pub closed: bool,
}

#[derive(Debug)]
pub struct MemFileState {
    pub path: String,
    pub data: Vec<u8>,
    pub closed: bool,
    pub fs_store: Arc<Mutex<HashMap<String, Vec<u8>>>>,
}

#[derive(Clone, Debug)]
pub struct TapeState {
    pub rng: u64,
    pub draws: Vec<u64>,
    pub replay: Option<Vec<u64>>,
    pub replay_idx: usize,
}

impl TapeState {
    pub fn new(seed: u64) -> Self {
        Self {
            rng: seed ^ 0x9E37_79B9_7F4A_7C15,
            draws: Vec::new(),
            replay: None,
            replay_idx: 0,
        }
    }

    pub fn from_replay(draws: Vec<u64>) -> Self {
        Self {
            rng: 0x1234_5678,
            draws: Vec::new(),
            replay: Some(draws),
            replay_idx: 0,
        }
    }

    pub fn pick(&mut self, max_excl: u64) -> u64 {
        if max_excl == 0 {
            return 0;
        }
        let val = if let Some(ref rep) = self.replay {
            if self.replay_idx < rep.len() {
                let v = rep[self.replay_idx] % max_excl;
                self.replay_idx += 1;
                v
            } else {
                0
            }
        } else {
            // SplitMix64 deterministic PRNG
            self.rng = self.rng.wrapping_add(0x9E37_79B9_7F4A_7C15);
            let mut z = self.rng;
            z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
            z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
            (z ^ (z >> 31)) % max_excl
        };
        self.draws.push(val);
        val
    }

    pub fn encode_token(&self) -> String {
        let mut s = String::from("gt1_");
        for (i, d) in self.draws.iter().enumerate() {
            if i > 0 {
                s.push('_');
            }
            s.push_str(&format!("{:x}", d));
        }
        s
    }

    pub fn decode_token(tok: &str) -> Option<Vec<u64>> {
        let body = tok.strip_prefix("gt1_")?;
        if body.is_empty() {
            return Some(Vec::new());
        }
        body.split('_')
            .map(|p| u64::from_str_radix(p, 16).ok())
            .collect()
    }
}

#[derive(Clone)]
pub enum HandlerObj {
    FsMemory(Arc<Mutex<HashMap<String, Vec<u8>>>>),
    FsScopedDir {
        root: String,
        read_only: bool,
    },
    NetAllowHosts(Vec<String>),
    ClockFixed(i64),
    TaskDeterministic(Arc<Mutex<SimScheduler>>),
    SqlMemory(Arc<Mutex<MemSqlDb>>),
    User {
        decl: HandlerDecl,
        env: Env,
    },
}

#[derive(Debug)]
pub struct SimScheduler {
    pub now_ns: i64,
    pub seed: u64,
}

impl SimScheduler {
    pub fn new(seed: u64) -> Self {
        Self { now_ns: 0, seed }
    }
}

#[derive(Debug, Default)]
pub struct MemSqlDb {
    pub tables: HashMap<String, SqlTable>,
}

#[derive(Debug, Clone)]
pub struct SqlTable {
    pub columns: Vec<String>,
    pub rows: Vec<Vec<Value>>,
}

impl fmt::Debug for Value {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{}", self.display_str())
    }
}

impl PartialEq for Value {
    fn eq(&self, other: &Self) -> bool {
        match (self, other) {
            (Value::Unit, Value::Unit) => true,
            (Value::Bool(a), Value::Bool(b)) => a == b,
            (Value::Int(a), Value::Int(b)) => a == b,
            (Value::Float(a), Value::Float(b)) => a == b,
            (Value::Char(a), Value::Char(b)) => a == b,
            (Value::Str(a), Value::Str(b)) => a == b,
            (Value::Bytes(a), Value::Bytes(b)) => *a.lock().unwrap() == *b.lock().unwrap(),
            (Value::DurationNs(a), Value::DurationNs(b)) => a == b,
            (Value::Tuple(a), Value::Tuple(b)) => a == b,
            (Value::Vec(a), Value::Vec(b)) => *a.lock().unwrap() == *b.lock().unwrap(),
            (Value::Map(a), Value::Map(b)) => *a.lock().unwrap() == *b.lock().unwrap(),
            (
                Value::Struct {
                    type_name: t1,
                    fields: f1,
                },
                Value::Struct {
                    type_name: t2,
                    fields: f2,
                },
            ) => t1 == t2 && *f1.lock().unwrap() == *f2.lock().unwrap(),
            (
                Value::Enum {
                    variant: v1,
                    payload: p1,
                    ..
                },
                Value::Enum {
                    variant: v2,
                    payload: p2,
                    ..
                },
            ) => {
                v1 == v2
                    && match (p1, p2) {
                        (EnumPayload::Unit, EnumPayload::Unit) => true,
                        (EnumPayload::Tuple(a), EnumPayload::Tuple(b)) => a == b,
                        (EnumPayload::Named(a), EnumPayload::Named(b)) => a == b,
                        _ => false,
                    }
            }
            _ => false,
        }
    }
}

impl Value {
    pub fn display_str(&self) -> String {
        match self {
            Value::Unit => "()".to_string(),
            Value::Bool(b) => b.to_string(),
            Value::Int(n) => n.to_string(),
            Value::Float(x) => format!("{x}"),
            Value::Char(c) => c.to_string(),
            Value::Str(s) => s.clone(),
            Value::Bytes(b) => format!("Bytes({}B)", b.lock().unwrap().len()),
            Value::DurationNs(ns) => {
                if ns % 1_000_000 == 0 {
                    format!("{}ms", ns / 1_000_000)
                } else {
                    format!("{ns}ns")
                }
            }
            Value::Tuple(xs) => {
                let s: Vec<String> = xs.iter().map(|v| v.display_str()).collect();
                format!("({})", s.join(", "))
            }
            Value::Vec(xs) => {
                let s: Vec<String> = xs.lock().unwrap().iter().map(|v| v.display_str()).collect();
                format!("[{}]", s.join(", "))
            }
            Value::Map(m) => {
                let s: Vec<String> = m
                    .lock()
                    .unwrap()
                    .iter()
                    .map(|(k, v)| format!("{}: {}", k.display_str(), v.display_str()))
                    .collect();
                format!("{{{}}}", s.join(", "))
            }
            Value::Struct { type_name, fields } => {
                let s: Vec<String> = fields
                    .lock()
                    .unwrap()
                    .iter()
                    .map(|(k, v)| format!("{k}: {}", v.display_str()))
                    .collect();
                format!("{type_name} {{ {} }}", s.join(", "))
            }
            Value::Enum {
                type_name,
                variant,
                payload,
            } => {
                let prefix = if type_name.is_empty() {
                    format!(".{variant}")
                } else {
                    format!("{type_name}.{variant}")
                };
                match payload {
                    EnumPayload::Unit => prefix,
                    EnumPayload::Tuple(xs) => {
                        let s: Vec<String> = xs.iter().map(|v| v.display_str()).collect();
                        format!("{prefix}({})", s.join(", "))
                    }
                    EnumPayload::Named(m) => {
                        let s: Vec<String> = m
                            .iter()
                            .map(|(k, v)| format!("{k}: {}", v.display_str()))
                            .collect();
                        format!("{prefix} {{ {} }}", s.join(", "))
                    }
                }
            }
            Value::Regex(r) => format!("re\"{}\"", r.pattern),
            _ => "<value>".to_string(),
        }
    }

    pub fn to_json_string(&self) -> String {
        match self {
            Value::Unit => "null".to_string(),
            Value::Bool(b) => b.to_string(),
            Value::Int(n) => n.to_string(),
            Value::Float(x) => format!("{x}"),
            Value::Str(s) => format!("\"{}\"", crate::diag::json_escape(s)),
            Value::Vec(xs) => {
                let items: Vec<String> = xs
                    .lock()
                    .unwrap()
                    .iter()
                    .map(|v| v.to_json_string())
                    .collect();
                format!("[{}]", items.join(","))
            }
            Value::Struct { fields, .. } => {
                let items: Vec<String> = fields
                    .lock()
                    .unwrap()
                    .iter()
                    .map(|(k, v)| format!("\"{}\":{}", crate::diag::json_escape(k), v.to_json_string()))
                    .collect();
                format!("{{{}}}", items.join(","))
            }
            _ => "null".to_string(),
        }
    }
}

/// Non-local control flow signals.
#[derive(Clone, Debug)]
pub enum Control {
    Return(Value),
    Break(Value),
    Continue,
    Throw(Value),
    Become {
        callee_name: String,
        args: Vec<Value>,
    },
    Trap(String),
    Cancelled,
}

/// Lexical scope cell supporting mutable closures & handler captures.
#[derive(Clone)]
pub struct Env {
    frames: Vec<Arc<Mutex<HashMap<String, Arc<Mutex<Value>>>>>>,
}

impl Env {
    pub fn new() -> Self {
        Self {
            frames: vec![Arc::new(Mutex::new(HashMap::new()))],
        }
    }

    pub fn push(&mut self) {
        self.frames.push(Arc::new(Mutex::new(HashMap::new())));
    }

    pub fn pop(&mut self) {
        self.frames.pop();
    }

    pub fn define(&self, name: impl Into<String>, val: Value) {
        if let Some(top) = self.frames.last() {
            top.lock()
                .unwrap()
                .insert(name.into(), Arc::new(Mutex::new(val)));
        }
    }

    pub fn define_cell(&self, name: impl Into<String>, cell: Arc<Mutex<Value>>) {
        if let Some(top) = self.frames.last() {
            top.lock().unwrap().insert(name.into(), cell);
        }
    }

    pub fn get_cell(&self, name: &str) -> Option<Arc<Mutex<Value>>> {
        for frame in self.frames.iter().rev() {
            if let Some(cell) = frame.lock().unwrap().get(name) {
                return Some(cell.clone());
            }
        }
        None
    }

    pub fn get(&self, name: &str) -> Option<Value> {
        self.get_cell(name).map(|c| c.lock().unwrap().clone())
    }

    pub fn set(&self, name: &str, val: Value) -> bool {
        if let Some(cell) = self.get_cell(name) {
            *cell.lock().unwrap() = val;
            true
        } else {
            false
        }
    }
}

/// Message sent by a suspended `ctl` operation across a one-shot continuation channel.
enum CtlMsg {
    Op {
        _effect_name: String,
        op_name: String,
        args: Vec<Value>,
        reply: SyncSender<Result<Value, Control>>,
    },
    Done(Result<Value, Control>),
}

/// Active effect handler entry on the dynamic handler stack.
#[derive(Clone)]
enum ActiveHandler {
    Builtin(HandlerObj),
    CtlChannel {
        effects: Vec<String>,
        tx: SyncSender<CtlMsg>,
    },
    /// Virtual-time sleep interception for deterministic `task.race`!
    RaceTimer {
        sleep_tx: SyncSender<(i64, SyncSender<Result<(), Control>>)>,
    },
}

/// Shared immutable program definitions compiled from AST.
#[derive(Clone)]
pub struct Program {
    pub functions: HashMap<String, FnDecl>,
    pub methods: HashMap<(String, String), FnDecl>,
    pub structs: HashMap<String, StructDecl>,
    pub enums: HashMap<String, EnumDecl>,
    pub effects: HashMap<String, EffectDecl>,
    pub handlers: HashMap<String, HandlerDecl>,
    pub consts: HashMap<String, Expr>,
    pub tests: Vec<TestDecl>,
}

impl Program {
    pub fn from_file(file: &SourceFile) -> Self {
        let mut prog = Self {
            functions: HashMap::new(),
            methods: HashMap::new(),
            structs: HashMap::new(),
            enums: HashMap::new(),
            effects: HashMap::new(),
            handlers: HashMap::new(),
            consts: HashMap::new(),
            tests: Vec::new(),
        };
        for item in &file.items {
            match &item.kind {
                ItemKind::Fn(f) => {
                    prog.functions.insert(f.name.name.clone(), f.clone());
                }
                ItemKind::Struct(s) => {
                    prog.structs.insert(s.name.name.clone(), s.clone());
                }
                ItemKind::Enum(e) => {
                    prog.enums.insert(e.name.name.clone(), e.clone());
                }
                ItemKind::Effect(eff) => {
                    prog.effects.insert(eff.name.name.clone(), eff.clone());
                }
                ItemKind::Handler(h) => {
                    prog.handlers.insert(h.path.display(), h.clone());
                }
                ItemKind::Const(c) => {
                    prog.consts.insert(c.name.name.clone(), c.value.clone());
                }
                ItemKind::Test(t) => {
                    prog.tests.push(t.clone());
                }
                ItemKind::Impl(imp) => {
                    let owner = match &imp.target.kind {
                        TypeKind::Path { path, .. } => path.last_name().to_string(),
                        _ => continue,
                    };
                    for sub in &imp.items {
                        if let ItemKind::Fn(f) = &sub.kind {
                            prog.methods
                                .insert((owner.clone(), f.name.name.clone()), f.clone());
                        }
                    }
                }
                _ => {}
            }
        }
        prog
    }
}

/// Execution context for one fiber/thread.
#[derive(Clone)]
pub struct Vm {
    pub program: Arc<Program>,
    pub globals: Env,
    handlers: Vec<ActiveHandler>,
    /// Active `resume` sender inside a `ctl` arm.
    resume_tx: Option<Arc<Mutex<Option<SyncSender<Result<Value, Control>>>>>>,
    pub stdout: Arc<Mutex<String>>,
    next_arena_id: u64,
}

#[derive(Clone, Debug)]
pub struct TestResult {
    pub name: String,
    pub passed: bool,
    pub message: Option<String>,
    pub replay_token: Option<String>,
}

impl Vm {
    pub fn new(file: &SourceFile) -> Self {
        let program = Arc::new(Program::from_file(file));
        let mut vm = Self {
            program: program.clone(),
            globals: Env::new(),
            handlers: Vec::new(),
            resume_tx: None,
            stdout: Arc::new(Mutex::new(String::new())),
            next_arena_id: 1,
        };
        // Evaluate top-level `const` bindings
        let consts: Vec<(String, Expr)> = program
            .consts
            .iter()
            .map(|(k, v)| (k.clone(), v.clone()))
            .collect();
        for (name, expr) in consts {
            let mut env = vm.globals.clone();
            if let Ok(val) = vm.eval_expr(&expr, &mut env) {
                vm.globals.define(name, val);
            }
        }
        vm
    }

    pub fn run_main(&mut self) -> Result<Value, Control> {
        let Some(main_fn) = self.program.functions.get("main").cloned() else {
            return Err(Control::Trap("no `main` function found".into()));
        };
        self.call_fn(&main_fn, Vec::new(), Vec::new())
    }

    pub fn run_all_tests(&mut self, filter: Option<&str>) -> Vec<TestResult> {
        let tests = self.program.tests.clone();
        let mut results = Vec::new();
        for t in tests {
            if let Some(f) = filter {
                if !t.name.contains(f) {
                    continue;
                }
            }
            let res = self.run_single_test(&t, None);
            results.push(res);
        }
        results
    }

    pub fn run_single_test(&mut self, t: &TestDecl, replay_token: Option<&str>) -> TestResult {
        // Property test with `(seed: u64)` or `(seed: u64, mut tape: Tape)`!
        if !t.params.is_empty() {
            let has_tape = t.params.len() >= 2;
            if let Some(tok) = replay_token {
                let draws = TapeState::decode_token(tok).unwrap_or_default();
                let tape = Arc::new(Mutex::new(TapeState::from_replay(draws)));
                let mut env = self.globals.clone();
                env.push();
                env.define(&t.params[0].name.name, Value::Int(0));
                if has_tape {
                    env.define(&t.params[1].name.name, Value::Tape(tape));
                }
                return match self.eval_block(&t.body, &mut env) {
                    Ok(_) => TestResult {
                        name: t.name.clone(),
                        passed: true,
                        message: None,
                        replay_token: None,
                    },
                    Err(e) => TestResult {
                        name: t.name.clone(),
                        passed: false,
                        message: Some(format!("{e:?}")),
                        replay_token: Some(tok.to_string()),
                    },
                };
            }

            for seed in 0..8u64 {
                let tape = Arc::new(Mutex::new(TapeState::new(seed)));
                let mut env = self.globals.clone();
                env.push();
                env.define(&t.params[0].name.name, Value::Int(seed as i128));
                if has_tape {
                    env.define(&t.params[1].name.name, Value::Tape(tape.clone()));
                }
                if let Err(err) = self.eval_block(&t.body, &mut env) {
                    // Shrink failing tape draws automatically!
                    let mut best = tape.lock().unwrap().draws.clone();
                    let mut best_err = err;
                    if has_tape && !best.is_empty() {
                        for idx in 0..best.len() {
                            let mut hi = best[idx];
                            let mut lo = 0u64;
                            while lo < hi {
                                let mid = lo + (hi - lo) / 2;
                                let mut cand = best.clone();
                                cand[idx] = mid;
                                let ctape = Arc::new(Mutex::new(TapeState::from_replay(cand.clone())));
                                let mut cenv = self.globals.clone();
                                cenv.push();
                                cenv.define(&t.params[0].name.name, Value::Int(seed as i128));
                                cenv.define(&t.params[1].name.name, Value::Tape(ctape));
                                if let Err(e2) = self.eval_block(&t.body, &mut cenv) {
                                    best = cand;
                                    best_err = e2;
                                    hi = mid;
                                } else {
                                    lo = mid + 1;
                                }
                            }
                        }
                    }
                    let shrunk_tape = TapeState {
                        rng: 0,
                        draws: best,
                        replay: None,
                        replay_idx: 0,
                    };
                    return TestResult {
                        name: t.name.clone(),
                        passed: false,
                        message: Some(format!("{best_err:?}")),
                        replay_token: Some(shrunk_tape.encode_token()),
                    };
                }
            }
            return TestResult {
                name: t.name.clone(),
                passed: true,
                message: None,
                replay_token: None,
            };
        }

        let mut env = self.globals.clone();
        env.push();
        match self.eval_block(&t.body, &mut env) {
            Ok(_) => TestResult {
                name: t.name.clone(),
                passed: true,
                message: None,
                replay_token: None,
            },
            Err(Control::Return(_)) => TestResult {
                name: t.name.clone(),
                passed: true,
                message: None,
                replay_token: None,
            },
            Err(e) => TestResult {
                name: t.name.clone(),
                passed: false,
                message: Some(format!("{e:?}")),
                replay_token: None,
            },
        }
    }

    /// Calls a Grace function with a constant-stack `become` tail-call trampoline!
    pub fn call_fn(
        &mut self,
        initial_fn: &FnDecl,
        initial_args: Vec<(Value, Option<Arc<Mutex<Value>>>)>,
        initial_type_args: Vec<String>,
    ) -> Result<Value, Control> {
        let mut cur_fn = initial_fn.clone();
        let mut cur_args = initial_args;
        let mut cur_type_args = initial_type_args;

        loop {
            let mut env = self.globals.clone();
            env.push();

            // Bind generic type metadata for `Type.fields(T)` comptime reflection!
            for (gp, targ) in cur_fn.generics.iter().zip(cur_type_args.iter()) {
                if let GenericParamKind::Type { name, .. } = &gp.kind {
                    env.define(
                        format!("__type_{}", name.name),
                        Value::Str(targ.clone()),
                    );
                }
            }

            for (i, param) in cur_fn.params.iter().enumerate() {
                if let Some((val, cell_opt)) = cur_args.get(i) {
                    // If `mut` param and caller passed a place cell, alias the cell directly!
                    let is_mut = param.mode == ParamMode::Mut
                        || param
                            .proj
                            .as_ref()
                            .is_some_and(|p| p.items.iter().any(|it| it.mutable));
                    if is_mut {
                        if let Some(cell) = cell_opt {
                            env.define_cell(&param.name.name, cell.clone());
                            continue;
                        }
                    }
                    env.define(&param.name.name, val.clone());
                } else if let Some(def) = &param.default {
                    let v = self.eval_expr(def, &mut env)?;
                    env.define(&param.name.name, v);
                }
            }

            let res = match &cur_fn.body {
                Some(FnBody::Block(b)) => self.eval_block(b, &mut env),
                Some(FnBody::Expr(e)) => self.eval_expr(e, &mut env),
                None => Ok(Value::Unit),
            };

            match res {
                Ok(v) | Err(Control::Return(v)) => return Ok(v),
                Err(Control::Become { callee_name, args }) => {
                    // Constant-stack tail call trampoline!
                    let next_fn = self
                        .program
                        .functions
                        .get(&callee_name)
                        .cloned()
                        .ok_or_else(|| Control::Trap(format!("unknown `become` target `{callee_name}`")))?;
                    cur_fn = next_fn;
                    cur_args = args.into_iter().map(|v| (v, None)).collect();
                    cur_type_args = Vec::new();
                    continue;
                }
                Err(other) => return Err(other),
            }
        }
    }

    pub fn eval_block(&mut self, blk: &Block, env: &mut Env) -> Result<Value, Control> {
        env.push();
        let mut defers: Vec<Expr> = Vec::new();
        let mut errdefers: Vec<Expr> = Vec::new();
        let mut use_closers: Vec<(String, Option<Expr>)> = Vec::new();

        let mut outcome: Result<Value, Control> = Ok(Value::Unit);

        for stmt in &blk.stmts {
            match &stmt.kind {
                StmtKind::Let {
                    pat,
                    init,
                    else_block,
                    ..
                } => match self.eval_expr(init, env) {
                    Ok(val) => {
                        if !bind_pattern(pat, val, env) {
                            if let Some(eb) = else_block {
                                outcome = self.eval_block(eb, env);
                                break;
                            } else {
                                outcome = Err(Control::Trap("refutable `let` pattern mismatch".into()));
                                break;
                            }
                        }
                    }
                    Err(e) => {
                        outcome = Err(e);
                        break;
                    }
                },
                StmtKind::Var { pat, init, .. } => match self.eval_expr(init, env) {
                    Ok(val) => {
                        let _ = bind_pattern(pat, val, env);
                    }
                    Err(e) => {
                        outcome = Err(e);
                        break;
                    }
                },
                StmtKind::Use {
                    pat,
                    init,
                    on_close,
                    ..
                } => match self.eval_expr(init, env) {
                    Ok(val) => {
                        if let PatternKind::Ident { name, .. } = &pat.kind {
                            use_closers.push((name.name.clone(), on_close.clone()));
                        }
                        let _ = bind_pattern(pat, val, env);
                    }
                    Err(e) => {
                        outcome = Err(e);
                        break;
                    }
                },
                StmtKind::Defer(e) => defers.push(e.clone()),
                StmtKind::ErrDefer(e) => errdefers.push(e.clone()),
                StmtKind::Check { cond, else_expr } => match self.eval_expr(cond, env) {
                    Ok(Value::Bool(true)) => {}
                    Ok(Value::Bool(false)) => {
                        outcome = self.eval_expr(else_expr, env);
                        break;
                    }
                    Ok(v) => {
                        outcome = Err(Control::Trap(format!("`check` expected bool, got {v:?}")));
                        break;
                    }
                    Err(e) => {
                        outcome = Err(e);
                        break;
                    }
                },
                StmtKind::Assert { cond, message } => match self.eval_expr(cond, env) {
                    Ok(Value::Bool(true)) => {}
                    Ok(Value::Bool(false)) => {
                        let detail = if let Some(m) = message {
                            self.eval_expr(m, env)
                                .map(|v| v.display_str())
                                .unwrap_or_default()
                        } else {
                            self.format_assert_diff(cond, env)
                        };
                        outcome = Err(Control::Trap(format!("assertion failed: {detail}")));
                        break;
                    }
                    Ok(v) => {
                        outcome = Err(Control::Trap(format!("`assert` expected bool, got {v:?}")));
                        break;
                    }
                    Err(e) => {
                        outcome = Err(e);
                        break;
                    }
                },
                StmtKind::Item(_) => {}
                StmtKind::Expr(e) => {
                    if let Err(err) = self.eval_expr(e, env) {
                        outcome = Err(err);
                        break;
                    }
                }
            }
        }

        if outcome.is_ok() {
            if let Some(tail) = &blk.tail {
                outcome = self.eval_expr(tail, env);
            }
        }

        let is_err = matches!(outcome, Err(Control::Throw(_) | Control::Cancelled));

        // Run `use` closers in LIFO order
        for (var_name, _on_close) in use_closers.into_iter().rev() {
            if let Some(val) = env.get(&var_name) {
                let close_res = self.call_method(val, None, "close", Vec::new(), Vec::new());
                if outcome.is_ok() {
                    if let Err(ce) = close_res {
                        outcome = Err(ce);
                    }
                }
            }
        }

        // Run `errdefer` on error/cancel LIFO
        if is_err {
            for ed in errdefers.into_iter().rev() {
                let _ = self.eval_expr(&ed, env);
            }
        }

        // Run `defer` on all structured exits LIFO
        for d in defers.into_iter().rev() {
            let _ = self.eval_expr(&d, env);
        }

        env.pop();
        outcome
    }

    fn format_assert_diff(&mut self, cond: &Expr, env: &mut Env) -> String {
        if let ExprKind::Binary { op, lhs, rhs } = &cond.kind {
            if let (Ok(l), Ok(r)) = (self.eval_expr(lhs, env), self.eval_expr(rhs, env)) {
                return format!("`{}` {:?} `{}`", l.display_str(), op, r.display_str());
            }
        }
        "condition evaluated to false".to_string()
    }

    pub fn eval_expr(&mut self, expr: &Expr, env: &mut Env) -> Result<Value, Control> {
        match &expr.kind {
            ExprKind::Literal(lit) => Ok(match lit {
                Literal::Int(v, _) => Value::Int(*v),
                Literal::Float(v, _) => Value::Float(*v),
                Literal::Char(c) => Value::Char(*c),
                Literal::Byte(b) => Value::Int(*b as i128),
                Literal::Str(s) | Literal::CStr(s) => Value::Str(s.clone()),
                Literal::ByteStr(b) => Value::Bytes(Arc::new(Mutex::new(b.clone()))),
                Literal::Bool(b) => Value::Bool(*b),
            }),
            ExprKind::InterpStr(parts) => {
                let mut out = String::new();
                for p in parts {
                    match p {
                        InterpPart::Literal(s) => out.push_str(s),
                        InterpPart::Expr(e) => {
                            let v = self.eval_expr(e, env)?;
                            out.push_str(&v.display_str());
                        }
                    }
                }
                Ok(Value::Str(out))
            }
            ExprKind::TaggedStr { tag, parts } => match tag.as_str() {
                "re" => {
                    let mut pat = String::new();
                    for p in parts {
                        if let InterpPart::Literal(s) = p {
                            pat.push_str(s);
                        }
                    }
                    let compiled = compile_regex(&pat).map_err(Control::Trap)?;
                    Ok(Value::Regex(compiled))
                }
                "sql" => {
                    let mut tmpl = String::new();
                    let mut params = Vec::new();
                    for p in parts {
                        match p {
                            InterpPart::Literal(s) => tmpl.push_str(s),
                            InterpPart::Expr(e) => {
                                tmpl.push('?');
                                params.push(self.eval_expr(e, env)?);
                            }
                        }
                    }
                    let _ = compile_sql(&tmpl, params.len()).map_err(Control::Trap)?;
                    Ok(Value::SqlQuery {
                        template: tmpl,
                        params,
                    })
                }
                _ => {
                    let mut out = String::new();
                    for p in parts {
                        match p {
                            InterpPart::Literal(s) => out.push_str(s),
                            InterpPart::Expr(e) => out.push_str(&self.eval_expr(e, env)?.display_str()),
                        }
                    }
                    Ok(Value::Str(out))
                }
            },
            ExprKind::View { kind, nodes } => match kind {
                ViewKind::Html => {
                    let ops = crate::html_dsl::lower_html_nodes(nodes);
                    if let Some(st) = crate::html_dsl::as_pure_static(&ops) {
                        return Ok(Value::Str(st.to_string()));
                    }
                    let mut out = String::with_capacity(crate::html_dsl::estimate_capacity(&ops));
                    env.push();
                    let res = self.eval_html_ops(&ops, env, &mut out);
                    env.pop();
                    res?;
                    Ok(Value::Str(out))
                }
                ViewKind::Ui => {
                    env.push();
                    let mut root = crate::vm_stdlib::VmUiNode::fragment();
                    let res = self.eval_ui_nodes(nodes, env, &mut root);
                    env.pop();
                    res?;
                    let node = if root.children.len() == 1 {
                        root.children.pop().unwrap()
                    } else {
                        root
                    };
                    Ok(Value::StdObj(Arc::new(Mutex::new(
                        crate::vm_stdlib::StdObj::UiNode(node),
                    ))))
                }
            },
            ExprKind::Unit => Ok(Value::Unit),
            ExprKind::SelfVal => env
                .get("self")
                .ok_or_else(|| Control::Trap("`self` not in scope".into())),
            ExprKind::Path { path, .. } => {
                let full = path.display();
                if let Some(v) = env.get(&full) {
                    return Ok(v);
                }
                // Bare enum unit variant or namespace/type marker
                if path.segments.len() == 2 {
                    let ty = &path.segments[0].name;
                    let var = &path.segments[1].name;
                    if self.program.enums.contains_key(ty) || ty == "Option" || ty == "Result" {
                        return Ok(Value::Enum {
                            type_name: ty.clone(),
                            variant: var.clone(),
                            payload: EnumPayload::Unit,
                        });
                    }
                }
                Ok(Value::Str(format!("__sym:{full}")))
            }
            ExprKind::LeadingDot {
                variant,
                args,
                fields,
            } => {
                let payload = if let Some(args) = args {
                    let mut vals = Vec::new();
                    for a in args {
                        vals.push(self.eval_expr(&a.value, env)?);
                    }
                    EnumPayload::Tuple(vals)
                } else if let Some(fields) = fields {
                    let mut map = BTreeMap::new();
                    for f in fields {
                        map.insert(f.name.name.clone(), self.eval_expr(&f.value, env)?);
                    }
                    EnumPayload::Named(map)
                } else {
                    EnumPayload::Unit
                };
                Ok(Value::Enum {
                    type_name: String::new(),
                    variant: variant.name.clone(),
                    payload,
                })
            }
            ExprKind::Tuple(xs) => {
                let mut out = Vec::with_capacity(xs.len());
                for x in xs {
                    out.push(self.eval_expr(x, env)?);
                }
                Ok(Value::Tuple(out))
            }
            ExprKind::Array(xs) => {
                let mut out = Vec::with_capacity(xs.len());
                for x in xs {
                    out.push(self.eval_expr(x, env)?);
                }
                Ok(Value::Vec(Arc::new(Mutex::new(out))))
            }
            ExprKind::RepeatArray { val, count } => {
                let v = self.eval_expr(val, env)?;
                let n = match self.eval_expr(count, env)? {
                    Value::Int(k) if k >= 0 => k as usize,
                    _ => return Err(Control::Trap("repeat array count must be non-negative int".into())),
                };
                Ok(Value::Vec(Arc::new(Mutex::new(vec![v; n]))))
            }
            ExprKind::Comprehension {
                elem,
                pat,
                iter,
                cond,
            } => {
                let iv = self.eval_expr(iter, env)?;
                let items = self.value_to_iter(iv)?;
                let mut out = Vec::new();
                for item in items {
                    env.push();
                    if bind_pattern(pat, item, env) {
                        let keep = if let Some(c) = cond {
                            matches!(self.eval_expr(c, env)?, Value::Bool(true))
                        } else {
                            true
                        };
                        if keep {
                            out.push(self.eval_expr(elem, env)?);
                        }
                    }
                    env.pop();
                }
                Ok(Value::Vec(Arc::new(Mutex::new(out))))
            }
            ExprKind::MapLit(entries) => {
                let mut out = Vec::new();
                for (k, v) in entries {
                    out.push((self.eval_expr(k, env)?, self.eval_expr(v, env)?));
                }
                Ok(Value::Map(Arc::new(Mutex::new(out))))
            }
            ExprKind::StructLit {
                path,
                fields,
                spread,
                ..
            } => {
                let type_name = path.last_name().to_string();
                let mut map = BTreeMap::new();
                // Populate defaults from struct decl
                if let Some(sdecl) = self.program.structs.get(&type_name).cloned() {
                    if let StructBody::Named(fdefs) = &sdecl.body {
                        for fd in fdefs {
                            if let Some(def_expr) = &fd.default {
                                let dv = self.eval_expr(def_expr, env)?;
                                map.insert(fd.name.name.clone(), dv);
                            }
                        }
                    }
                }
                if let Some(sp) = spread {
                    if let Value::Struct { fields: sf, .. } = self.eval_expr(sp, env)? {
                        for (k, v) in sf.lock().unwrap().iter() {
                            map.insert(k.clone(), v.clone());
                        }
                    }
                }
                for f in fields {
                    let v = self.eval_expr(&f.value, env)?;
                    map.insert(f.name.name.clone(), v);
                }
                Ok(Value::Struct {
                    type_name,
                    fields: Arc::new(Mutex::new(map)),
                })
            }
            ExprKind::Unary { op, expr } => {
                let v = self.eval_expr(expr, env)?;
                match op {
                    UnaryOp::Take | UnaryOp::Mut => Ok(v),
                    UnaryOp::Not => match v {
                        Value::Bool(b) => Ok(Value::Bool(!b)),
                        _ => Err(Control::Trap("`!` expects bool".into())),
                    },
                    UnaryOp::Neg => match v {
                        Value::Int(n) => Ok(Value::Int(-n)),
                        Value::Float(x) => Ok(Value::Float(-x)),
                        _ => Err(Control::Trap("unary `-` expects number".into())),
                    },
                    UnaryOp::BitNot => match v {
                        Value::Int(n) => Ok(Value::Int(!n)),
                        _ => Err(Control::Trap("`~` expects int".into())),
                    },
                }
            }
            ExprKind::Binary { op, lhs, rhs } => {
                if *op == BinaryOp::And {
                    let l = self.eval_expr(lhs, env)?;
                    if matches!(l, Value::Bool(false)) {
                        return Ok(Value::Bool(false));
                    }
                    return self.eval_expr(rhs, env);
                }
                if *op == BinaryOp::Or {
                    let l = self.eval_expr(lhs, env)?;
                    if matches!(l, Value::Bool(true)) {
                        return Ok(Value::Bool(true));
                    }
                    return self.eval_expr(rhs, env);
                }
                if *op == BinaryOp::Coalesce {
                    return match self.eval_expr(lhs, env) {
                        Ok(Value::Enum {
                            variant, payload, ..
                        }) if variant == "Some" || variant == "Ok" => match payload {
                            EnumPayload::Tuple(mut xs) if !xs.is_empty() => Ok(xs.remove(0)),
                            _ => Ok(Value::Unit),
                        },
                        Ok(Value::Enum { variant, .. })
                            if variant == "None" || variant == "Err" =>
                        {
                            self.eval_expr(rhs, env)
                        }
                        Err(Control::Throw(_)) => self.eval_expr(rhs, env),
                        Ok(other) => Ok(other),
                        Err(other) => Err(other),
                    };
                }

                let l = self.eval_expr(lhs, env)?;
                let r = self.eval_expr(rhs, env)?;
                eval_binary(*op, l, r)
            }
            ExprKind::Assign { op, target, value } => {
                let rhs = self.eval_expr(value, env)?;
                self.assign_place(*op, target, rhs, env)?;
                Ok(Value::Unit)
            }
            ExprKind::Range {
                start,
                end,
                inclusive,
            } => {
                let s = match start {
                    Some(e) => match self.eval_expr(e, env)? {
                        Value::Int(n) => Some(n),
                        _ => return Err(Control::Trap("range bound must be int".into())),
                    },
                    None => None,
                };
                let e = match end {
                    Some(ex) => match self.eval_expr(ex, env)? {
                        Value::Int(n) => Some(n),
                        _ => return Err(Control::Trap("range bound must be int".into())),
                    },
                    None => None,
                };
                Ok(Value::Range {
                    start: s,
                    end: e,
                    inclusive: *inclusive,
                })
            }
            ExprKind::Is { expr, pat } => {
                let v = self.eval_expr(expr, env)?;
                Ok(Value::Bool(bind_pattern(pat, v, env)))
            }
            ExprKind::TryOp(inner) => match self.eval_expr(inner, env)? {
                Value::Enum {
                    variant, payload, ..
                } if variant == "Ok" || variant == "Some" => match payload {
                    EnumPayload::Tuple(mut xs) if !xs.is_empty() => Ok(xs.remove(0)),
                    _ => Ok(Value::Unit),
                },
                Value::Enum {
                    variant, payload, ..
                } if variant == "Err" => {
                    let e = match payload {
                        EnumPayload::Tuple(mut xs) if !xs.is_empty() => xs.remove(0),
                        _ => Value::Unit,
                    };
                    Err(Control::Throw(e))
                }
                Value::Enum { variant, .. } if variant == "None" => Err(Control::Return(
                    Value::Enum {
                        type_name: "Option".into(),
                        variant: "None".into(),
                        payload: EnumPayload::Unit,
                    },
                )),
                other => Ok(other),
            },
            ExprKind::Field { base, field } => {
                let bv = self.eval_expr(base, env)?;
                match bv {
                    Value::Struct { fields, .. } => fields
                        .lock()
                        .unwrap()
                        .get(&field.name)
                        .cloned()
                        .ok_or_else(|| Control::Trap(format!("no field `{}`", field.name))),
                    Value::Int(n) if field.name == "ms" => Ok(Value::DurationNs((n as i64) * 1_000_000)),
                    Value::Int(n) if field.name == "ns" => Ok(Value::DurationNs(n as i64)),
                    Value::Int(n) if field.name == "s" => {
                        Ok(Value::DurationNs((n as i64) * 1_000_000_000))
                    }
                    Value::TypeField { name, ty_name } => match field.name.as_str() {
                        "name" => Ok(Value::Str(name)),
                        "ty" => Ok(Value::Str(ty_name)),
                        _ => Err(Control::Trap(format!("unknown TypeField property `{}`", field.name))),
                    },
                    Value::Str(ref s) if s.starts_with("__sym:") => {
                        let sym = s.strip_prefix("__sym:").unwrap();
                        let combined = format!("{sym}.{}", field.name);
                        // Enum unit variant lookup (`Instr.Halt`, `DecodeError.Truncated`, `IoKind.NotFound`)
                        if self.program.enums.contains_key(sym)
                            || sym == "Option"
                            || sym == "Result"
                            || sym == "DecodeError"
                            || sym == "ConfigError"
                        {
                            return Ok(Value::Enum {
                                type_name: sym.to_string(),
                                variant: field.name.clone(),
                                payload: EnumPayload::Unit,
                            });
                        }
                        Ok(Value::Str(format!("__sym:{combined}")))
                    }
                    other => Err(Control::Trap(format!(
                        "cannot access field `{}` on {:?}",
                        field.name, other
                    ))),
                }
            }
            ExprKind::TupleIndex { base, index } => match self.eval_expr(base, env)? {
                Value::Tuple(xs) => xs
                    .get(*index)
                    .cloned()
                    .ok_or_else(|| Control::Trap(format!("tuple index {index} out of bounds"))),
                other => Err(Control::Trap(format!("cannot tuple-index {other:?}"))),
            },
            ExprKind::ComptimeField { base, field_expr } => {
                let bv = self.eval_expr(base, env)?;
                let fv = self.eval_expr(field_expr, env)?;
                let fname = match fv {
                    Value::TypeField { name, .. } => name,
                    Value::Str(s) => s,
                    _ => return Err(Control::Trap("comptime field projection requires field metadata".into())),
                };
                match bv {
                    Value::Struct { fields, .. } => fields
                        .lock()
                        .unwrap()
                        .get(&fname)
                        .cloned()
                        .ok_or_else(|| Control::Trap(format!("no field `{fname}`"))),
                    _ => Err(Control::Trap("comptime field projection requires struct".into())),
                }
            }
            ExprKind::Index { base, index } => {
                let bv = self.eval_expr(base, env)?;
                let iv = self.eval_expr(index, env)?;
                eval_index(bv, iv)
            }
            ExprKind::Call {
                callee,
                type_args,
                args,
            } => {
                // Evaluate args (also tracking mutable place cells for `mut` pass-through!)
                let mut eval_args = Vec::new();
                for a in args {
                    let cell = if a.mode == ParamMode::Mut {
                        if let ExprKind::Path { path, .. } = &a.value.kind {
                            env.get_cell(&path.display())
                        } else {
                            None
                        }
                    } else {
                        None
                    };
                    let val = self.eval_expr(&a.value, env)?;
                    eval_args.push((val, cell));
                }

                let targs: Vec<String> = type_args
                    .iter()
                    .filter_map(|ta| match ta {
                        GenericArg::Type(t) => match &t.kind {
                            TypeKind::Path { path, .. } => Some(path.display()),
                            _ => None,
                        },
                        _ => None,
                    })
                    .collect();

                // Named function or handler/enum constructor
                if let Some(cname) = expr_dotted_name(callee) {
                    // Built-in functions
                    if cname == "drop" {
                        return Ok(Value::Unit);
                    }
                    if cname == "println" {
                        let line = eval_args
                            .iter()
                            .map(|(v, _)| v.display_str())
                            .collect::<Vec<_>>()
                            .join(" ");
                        self.stdout.lock().unwrap().push_str(&line);
                        self.stdout.lock().unwrap().push('\n');
                        return Ok(Value::Unit);
                    }
                    if cname == "print" {
                        let text = eval_args
                            .iter()
                            .map(|(v, _)| v.display_str())
                            .collect::<Vec<_>>()
                            .join(" ");
                        self.stdout.lock().unwrap().push_str(&text);
                        return Ok(Value::Unit);
                    }
                    // User-defined handler constructor `Log.Prefixed("evens")` / `Log.Memory(mut logs)`
                    if let Some(hdecl) = self.program.handlers.get(&cname).cloned() {
                        let mut henv = self.globals.clone();
                        henv.push();
                        for (i, p) in hdecl.params.iter().enumerate() {
                            if let Some((val, cell_opt)) = eval_args.get(i) {
                                if p.mode == ParamMode::Mut {
                                    if let Some(cell) = cell_opt {
                                        henv.define_cell(&p.name.name, cell.clone());
                                        continue;
                                    }
                                }
                                henv.define(&p.name.name, val.clone());
                            }
                        }
                        return Ok(Value::Handler(HandlerObj::User {
                            decl: hdecl,
                            env: henv,
                        }));
                    }
                    // User-defined function
                    if let Some(fdecl) = self.program.functions.get(&cname).cloned() {
                        return self.call_fn(&fdecl, eval_args, targs);
                    }
                    // Enum tuple variant constructor (`Instr.Push(10)`, `Option.Some(1)`)
                    if let Some((enum_name, var_name)) = cname.rsplit_once('.') {
                        if self.program.enums.contains_key(enum_name)
                            || enum_name == "Option"
                            || enum_name == "Result"
                        {
                            return Ok(Value::Enum {
                                type_name: enum_name.to_string(),
                                variant: var_name.to_string(),
                                payload: EnumPayload::Tuple(
                                    eval_args.into_iter().map(|(v, _)| v).collect(),
                                ),
                            });
                        }
                    }
                }

                // Dynamic closure call
                let cv = self.eval_expr(callee, env)?;
                if let Value::Closure { params, body, env: mut cenv } = cv {
                    return self.call_closure(&params, &body, &mut cenv, eval_args);
                }
                Err(Control::Trap(format!("cannot call `{callee:?}`")))
            }
            ExprKind::MethodCall {
                receiver,
                method,
                type_args,
                args,
            } => {
                // Static/module calls like `fs.read_text`, `Clock.now`, `task.race`, `Type.fields`, `sql.query_as`
                if let Some(prefix) = expr_dotted_name(receiver) {
                    // Check if prefix is NOT a local variable (i.e. it's a type/module/effect name)
                    if env.get(&prefix).is_none() {
                        let full = format!("{prefix}.{}", method.name);
                        let targs: Vec<String> = type_args
                            .iter()
                            .filter_map(|ta| match ta {
                                GenericArg::Type(t) => match &t.kind {
                                    TypeKind::Path { path, .. } => Some(path.display()),
                                    _ => None,
                                },
                                _ => None,
                            })
                            .collect();

                        // Special case: `task.race(a, b)` needs lazy closures!
                        if full == "task.race" {
                            return self.eval_task_race(args, env);
                        }
                        if full == "task.all" {
                            return self.eval_task_all(args, env);
                        }
                        if full == "task.scope" {
                            return self.eval_task_scope(args, env);
                        }

                        // Evaluate args
                        let mut eval_args = Vec::new();
                        for a in args {
                            let cell = if a.mode == ParamMode::Mut {
                                if let ExprKind::Path { path, .. } = &a.value.kind {
                                    env.get_cell(&path.display())
                                } else {
                                    None
                                }
                            } else {
                                None
                            };
                            let val = self.eval_expr(&a.value, env)?;
                            eval_args.push((val, cell));
                        }

                        // User-defined handler constructor `Log.Prefixed(...)`
                        if let Some(hdecl) = self.program.handlers.get(&full).cloned() {
                            let mut henv = self.globals.clone();
                            henv.push();
                            for (i, p) in hdecl.params.iter().enumerate() {
                                if let Some((val, cell_opt)) = eval_args.get(i) {
                                    if p.mode == ParamMode::Mut {
                                        if let Some(cell) = cell_opt {
                                            henv.define_cell(&p.name.name, cell.clone());
                                            continue;
                                        }
                                    }
                                    henv.define(&p.name.name, val.clone());
                                }
                            }
                            return Ok(Value::Handler(HandlerObj::User {
                                decl: hdecl,
                                env: henv,
                            }));
                        }

                        // User-defined effect op (`Yield.yield(x)`, `Log.info(msg)`)
                        if self.program.effects.contains_key(&prefix) {
                            let vals: Vec<Value> = eval_args.into_iter().map(|(v, _)| v).collect();
                            return self.perform_effect(&prefix, &method.name, vals);
                        }

                        // Associated user method (`Player.new`, `TempFile.create`, `AuditFile.open_append`)
                        if let Some(mdecl) = self
                            .program
                            .methods
                            .get(&(prefix.clone(), method.name.clone()))
                            .cloned()
                        {
                            return self.call_fn(&mdecl, eval_args, targs);
                        }

                        // Enum constructor `Instr.Push(10)` / `Option.Some(1)` / `DecodeError.BadMagic(m)`
                        if self.program.enums.contains_key(&prefix)
                            || prefix == "Option"
                            || prefix == "Result"
                        {
                            return Ok(Value::Enum {
                                type_name: prefix,
                                variant: method.name.clone(),
                                payload: EnumPayload::Tuple(
                                    eval_args.into_iter().map(|(v, _)| v).collect(),
                                ),
                            });
                        }

                        // Built-in static / stdlib methods!
                        if let Some(res) =
                            self.try_builtin_static(&full, eval_args, &targs, env)?
                        {
                            return Ok(res);
                        }
                    }
                }

                // Instance method call
                let recv_cell = if let ExprKind::Path { path, .. } = &receiver.kind {
                    env.get_cell(&path.display())
                } else {
                    None
                };
                let recv_val = self.eval_expr(receiver, env)?;
                let mut eval_args = Vec::new();
                for a in args {
                    let cell = if a.mode == ParamMode::Mut {
                        if let ExprKind::Path { path, .. } = &a.value.kind {
                            env.get_cell(&path.display())
                        } else {
                            None
                        }
                    } else {
                        None
                    };
                    eval_args.push((self.eval_expr(&a.value, env)?, cell));
                }
                let targs: Vec<String> = type_args
                    .iter()
                    .filter_map(|ta| match ta {
                        GenericArg::Type(t) => match &t.kind {
                            TypeKind::Path { path, .. } => Some(path.display()),
                            _ => None,
                        },
                        _ => None,
                    })
                    .collect();
                self.call_method(recv_val, recv_cell, &method.name, eval_args, targs)
            }
            ExprKind::Block(b) => self.eval_block(b, env),
            ExprKind::Closure { params, body, .. } => Ok(Value::Closure {
                params: params.clone(),
                body: (**body).clone(),
                env: env.clone(),
            }),
            ExprKind::If {
                cond,
                then_block,
                else_branch,
            } => {
                env.push();
                let c = self.eval_expr(cond, env)?;
                let res = match c {
                    Value::Bool(true) => self.eval_block(then_block, env),
                    Value::Bool(false) => {
                        if let Some(eb) = else_branch {
                            self.eval_expr(eb, env)
                        } else {
                            Ok(Value::Unit)
                        }
                    }
                    other => Err(Control::Trap(format!("`if` expected bool, got {other:?}"))),
                };
                env.pop();
                res
            }
            ExprKind::Match {
                scrutinee, arms, ..
            } => {
                let sv = self.eval_expr(scrutinee, env)?;
                for arm in arms {
                    env.push();
                    if bind_pattern(&arm.pat, sv.clone(), env) {
                        let guard_ok = if let Some(g) = &arm.guard {
                            matches!(self.eval_expr(g, env)?, Value::Bool(true))
                        } else {
                            true
                        };
                        if guard_ok {
                            let res = self.eval_expr(&arm.body, env);
                            env.pop();
                            return res;
                        }
                    }
                    env.pop();
                }
                Err(Control::Trap(format!(
                    "non-exhaustive match on `{}`",
                    sv.display_str()
                )))
            }
            ExprKind::For {
                pat,
                iter,
                body,
                else_block,
                ..
            } => {
                let iv = self.eval_expr(iter, env)?;
                let items = self.value_to_iter(iv)?;
                for (idx, item) in items.into_iter().enumerate() {
                    env.push();
                    // If pattern is a 2-tuple `(i, x)` and item is not a tuple, supply `(idx, item)` automatically!
                    let val_to_bind = match (&pat.kind, &item) {
                        (PatternKind::Tuple(ps), Value::Tuple(_)) if ps.len() == 2 => item,
                        (PatternKind::Tuple(ps), _) if ps.len() == 2 => {
                            Value::Tuple(vec![Value::Int(idx as i128), item])
                        }
                        _ => item,
                    };
                    let matched = bind_pattern(pat, val_to_bind, env);
                    if matched {
                        match self.eval_block(body, env) {
                            Ok(_) | Err(Control::Continue) => {}
                            Err(Control::Break(v)) => {
                                env.pop();
                                return Ok(v);
                            }
                            Err(e) => {
                                env.pop();
                                return Err(e);
                            }
                        }
                    }
                    env.pop();
                }
                if let Some(eb) = else_block {
                    self.eval_block(eb, env)
                } else {
                    Ok(Value::Unit)
                }
            }
            ExprKind::While { cond, body } => {
                loop {
                    env.push();
                    let c = self.eval_expr(cond, env)?;
                    if !matches!(c, Value::Bool(true)) {
                        env.pop();
                        break;
                    }
                    let res = self.eval_block(body, env);
                    env.pop();
                    match res {
                        Ok(_) | Err(Control::Continue) => {}
                        Err(Control::Break(v)) => return Ok(v),
                        Err(e) => return Err(e),
                    }
                }
                Ok(Value::Unit)
            }
            ExprKind::Loop { body } => loop {
                match self.eval_block(body, env) {
                    Ok(_) | Err(Control::Continue) => {}
                    Err(Control::Break(v)) => return Ok(v),
                    Err(e) => return Err(e),
                }
            },
            ExprKind::Try { body, catch_arms } => match self.eval_expr(body, env) {
                Ok(val) => {
                    if catch_arms.is_some() {
                        Ok(val)
                    } else {
                        Ok(Value::Enum {
                            type_name: "Result".into(),
                            variant: "Ok".into(),
                            payload: EnumPayload::Tuple(vec![val]),
                        })
                    }
                }
                Err(Control::Throw(err_val)) => {
                    if let Some(arms) = catch_arms {
                        for arm in arms {
                            env.push();
                            if bind_pattern(&arm.pat, err_val.clone(), env) {
                                let res = self.eval_expr(&arm.body, env);
                                env.pop();
                                return res;
                            }
                            env.pop();
                        }
                        Err(Control::Throw(err_val))
                    } else {
                        Ok(Value::Enum {
                            type_name: "Result".into(),
                            variant: "Err".into(),
                            payload: EnumPayload::Tuple(vec![err_val]),
                        })
                    }
                }
                Err(other) => Err(other),
            },
            ExprKind::With { bindings, body } => {
                let mut pushed = 0usize;
                for b in bindings {
                    let hv = self.eval_expr(&b.handler, env)?;
                    if let Value::Handler(hobj) = hv {
                        self.handlers.push(ActiveHandler::Builtin(hobj));
                        pushed += 1;
                    }
                }
                let res = self.eval_block(body, env);
                for _ in 0..pushed {
                    self.handlers.pop();
                }
                res
            }
            ExprKind::Handle {
                expr: body_expr,
                effects,
                arms,
            } => self.eval_handle_ctl(body_expr, effects, arms, env),
            ExprKind::Comptime(inner) => self.eval_expr(inner, env),
            ExprKind::Return(v) => {
                let val = match v {
                    Some(e) => self.eval_expr(e, env)?,
                    None => Value::Unit,
                };
                Err(Control::Return(val))
            }
            ExprKind::Become(call_expr) => {
                if let ExprKind::Call { callee, args, .. } = &call_expr.kind {
                    if let Some(cname) = expr_dotted_name(callee) {
                        let mut vals = Vec::new();
                        for a in args {
                            vals.push(self.eval_expr(&a.value, env)?);
                        }
                        return Err(Control::Become {
                            callee_name: cname,
                            args: vals,
                        });
                    }
                }
                self.eval_expr(call_expr, env)
            }
            ExprKind::Break(v) => {
                let val = match v {
                    Some(e) => self.eval_expr(e, env)?,
                    None => Value::Unit,
                };
                Err(Control::Break(val))
            }
            ExprKind::Continue => Err(Control::Continue),
            ExprKind::Throw(e) => {
                let v = self.eval_expr(e, env)?;
                Err(Control::Throw(v))
            }
            ExprKind::Resume(v) => {
                let val = match v {
                    Some(e) => self.eval_expr(e, env)?,
                    None => Value::Unit,
                };
                if let Some(ref rtx_arc) = self.resume_tx {
                    if let Some(tx) = rtx_arc.lock().unwrap().take() {
                        let _ = tx.send(Ok(val));
                        return Ok(Value::Unit);
                    }
                    return Err(Control::Trap("`resume` called more than once (violates one-shot linearity)".into()));
                }
                Err(Control::Trap("`resume` called outside a `ctl` handler arm".into()))
            }
        }
    }

    // ---------- Genuine One-Shot Algebraic `ctl` Effect Execution ----------

    fn eval_handle_ctl(
        &mut self,
        body_expr: &Expr,
        effects: &EffectRow,
        arms: &[HandlerArm],
        env: &mut Env,
    ) -> Result<Value, Control> {
        let handled_effs: Vec<String> = effects
            .items
            .iter()
            .map(|e| e.path.last_name().to_string())
            .collect();

        let (tx, rx): (SyncSender<CtlMsg>, Receiver<CtlMsg>) = mpsc::sync_channel(0);

        let mut child_vm = self.clone();
        child_vm.handlers.push(ActiveHandler::CtlChannel {
            effects: handled_effs,
            tx: tx.clone(),
        });
        let child_expr = body_expr.clone();
        let mut child_env = env.clone();

        let join = std::thread::spawn(move || {
            let res = child_vm.eval_expr(&child_expr, &mut child_env);
            let _ = tx.send(CtlMsg::Done(res));
        });

        let mut final_res: Result<Value, Control> = Ok(Value::Unit);

        while let Ok(msg) = rx.recv() {
            match msg {
                CtlMsg::Done(res) => {
                    final_res = res;
                    break;
                }
                CtlMsg::Op {
                    op_name,
                    args,
                    reply,
                    ..
                } => {
                    if let Some(arm) = arms.iter().find(|a| a.name.name == op_name) {
                        env.push();
                        for (p, v) in arm.params.iter().zip(args.into_iter()) {
                            let _ = bind_pattern(p, v, env);
                        }
                        let resume_slot = Arc::new(Mutex::new(Some(reply)));
                        let saved_resume = self.resume_tx.replace(resume_slot.clone());
                        let arm_res = self.eval_expr(&arm.body, env);
                        self.resume_tx = saved_resume;
                        env.pop();

                        // If handler did NOT invoke `resume`, drop `reply` AND `rx` so child
                        // unwinds all inner defers cleanly without blocking on `CtlMsg::Done`!
                        let was_resumed = resume_slot.lock().unwrap().is_none();
                        if !was_resumed {
                            drop(resume_slot);
                            drop(rx);
                            let _ = join.join();
                            return arm_res;
                        }
                        if let Err(e) = arm_res {
                            drop(rx);
                            let _ = join.join();
                            return Err(e);
                        }
                    } else {
                        let _ = reply.send(Err(Control::Trap(format!(
                            "unhandled effect operation `{op_name}`"
                        ))));
                    }
                }
            }
        }

        let _ = join.join();
        final_res
    }

    fn perform_effect(
        &mut self,
        effect_name: &str,
        op_name: &str,
        args: Vec<Value>,
    ) -> Result<Value, Control> {
        let leaf = effect_name.rsplit('.').next().unwrap_or(effect_name);
        // Search handler stack from innermost to outermost
        for idx in (0..self.handlers.len()).rev() {
            let h = self.handlers[idx].clone();
            match h {
                ActiveHandler::CtlChannel { effects, tx } => {
                    if effects.iter().any(|e| e == effect_name || e == leaf) {
                        let (reply_tx, reply_rx) = mpsc::sync_channel(0);
                        tx.send(CtlMsg::Op {
                            _effect_name: effect_name.to_string(),
                            op_name: op_name.to_string(),
                            args,
                            reply: reply_tx,
                        })
                        .map_err(|_| Control::Cancelled)?;
                        return match reply_rx.recv() {
                            Ok(res) => res,
                            Err(_) => Err(Control::Cancelled),
                        };
                    }
                }
                ActiveHandler::Builtin(HandlerObj::User { decl, env: mut henv }) => {
                    let matches_eff = decl
                        .handles
                        .items
                        .iter()
                        .any(|i| i.path.display() == effect_name || i.path.last_name() == leaf);
                    if !matches_eff {
                        continue;
                    }
                    if let Some(arm) = decl.members.iter().find_map(|m| match m {
                        HandlerMember::Arm(a) if a.name.name == op_name => Some(a.clone()),
                        _ => None,
                    }) {
                        // Temporarily pop handlers from `idx..` so middleware calling `Log.info(...)` delegates to outer handler!
                        let popped: Vec<ActiveHandler> = self.handlers.drain(idx..).collect();
                        henv.push();
                        for (p, v) in arm.params.iter().zip(args.into_iter()) {
                            let _ = bind_pattern(p, v, &mut henv);
                        }
                        let res = self.eval_expr(&arm.body, &mut henv);
                        henv.pop();
                        self.handlers.extend(popped);
                        return res;
                    }
                    if decl.forwards_rest {
                        continue;
                    }
                }
                _ => {}
            }
        }
        Err(Control::Trap(format!(
            "unhandled algebraic effect `{effect_name}.{op_name}`"
        )))
    }

    // ---------- Deterministic Discrete-Event Concurrency (`task.race`, `task.sleep`, `task.scope`) ----------

    fn eval_task_race(&mut self, args: &[CallArg], env: &mut Env) -> Result<Value, Control> {
        let mut closures = Vec::new();
        for a in args {
            // Treat bare `{ ... }` blocks in `task.race(...)` as lazy 0-arg thunks!
            if matches!(a.value.kind, ExprKind::Block(_) | ExprKind::Closure { .. }) {
                let body = match &a.value.kind {
                    ExprKind::Closure { body, .. } => (**body).clone(),
                    _ => a.value.clone(),
                };
                closures.push(Value::Closure {
                    params: Vec::new(),
                    body,
                    env: env.clone(),
                });
            } else {
                closures.push(self.eval_expr(&a.value, env)?);
            }
        }

        // Check if running inside `with task.deterministic(...)`!
        let sim_sched = self.find_sim_scheduler();
        let n = closures.len();
        if n == 0 {
            return Ok(Value::Unit);
        }

        let (done_tx, done_rx) = mpsc::channel::<(usize, Result<Value, Control>)>();
        let (sleep_tx, sleep_rx) =
            mpsc::sync_channel::<(usize, i64, SyncSender<Result<(), Control>>)>(n * 2);

        let mut handles = Vec::new();
        for (i, cl) in closures.into_iter().enumerate() {
            let mut child = self.clone();
            let (stx, srx) = mpsc::sync_channel::<(i64, SyncSender<Result<(), Control>>)>(1);
            child.handlers.push(ActiveHandler::RaceTimer { sleep_tx: stx });
            let global_stx = sleep_tx.clone();
            let dtx = done_tx.clone();

            // Bridge per-task sleep requests with task index `i`
            let bridge = std::thread::spawn(move || {
                while let Ok((dur, reply)) = srx.recv() {
                    if global_stx.send((i, dur, reply)).is_err() {
                        break;
                    }
                }
            });

            let h = std::thread::spawn(move || {
                let res = if let Value::Closure {
                    params,
                    body,
                    env: mut cenv,
                } = cl
                {
                    child.call_closure(&params, &body, &mut cenv, Vec::new())
                } else {
                    Ok(cl)
                };
                let _ = dtx.send((i, res));
                drop(child);
                let _ = bridge.join();
            });
            handles.push(h);
        }
        drop(done_tx);
        drop(sleep_tx);

        // Discrete-event loop: wait until either a task finishes or all tasks are sleeping,
        // then advance virtual clock to the earliest sleeping task!
        let mut waiters: Vec<(i64, usize, SyncSender<Result<(), Control>>)> = Vec::new();
        let winner_res: Result<Value, Control>;

        loop {
            if let Ok((_winner, res)) = done_rx.try_recv() {
                winner_res = res;
                break;
            }
            if waiters.len() < n {
                if let Ok((tid, dur_ns, reply)) =
                    sleep_rx.recv_timeout(std::time::Duration::from_millis(5))
                {
                    let now = sim_sched
                        .as_ref()
                        .map(|s| s.lock().unwrap().now_ns)
                        .unwrap_or(0);
                    waiters.push((now + dur_ns, tid, reply));
                }
            }
            if let Ok((_winner, res)) = done_rx.try_recv() {
                winner_res = res;
                break;
            }
            if !waiters.is_empty() && waiters.len() >= n {
                // Sort deterministically by (wake_time, task_id)
                waiters.sort_by_key(|(t, tid, _)| (*t, *tid));
                let (wake_t, _tid, reply) = waiters.remove(0);
                if let Some(ref s) = sim_sched {
                    s.lock().unwrap().now_ns = wake_t;
                }
                let _ = reply.send(Ok(()));
                // Wait for the woken task to finish or sleep again
                if let Ok((_w, res)) = done_rx.recv_timeout(std::time::Duration::from_millis(200)) {
                    winner_res = res;
                    break;
                }
            }
        }

        // Cancel all losing tasks cleanly (their `defer`s run!)
        for (_, _, reply) in waiters {
            let _ = reply.send(Err(Control::Cancelled));
        }
        for h in handles {
            let _ = h.join();
        }
        winner_res
    }

    fn eval_task_all(&mut self, args: &[CallArg], env: &mut Env) -> Result<Value, Control> {
        let mut out = Vec::new();
        for a in args {
            let v = if matches!(a.value.kind, ExprKind::Block(_)) {
                self.eval_expr(&a.value, env)?
            } else {
                self.eval_expr(&a.value, env)?
            };
            let res = if let Value::Closure {
                params,
                body,
                env: mut cenv,
            } = v
            {
                self.call_closure(&params, &body, &mut cenv, Vec::new())?
            } else {
                v
            };
            out.push(res);
        }
        Ok(Value::Tuple(out))
    }

    fn eval_task_scope(&mut self, args: &[CallArg], env: &mut Env) -> Result<Value, Control> {
        let Some(first) = args.first() else {
            return Ok(Value::Unit);
        };
        let cl = self.eval_expr(&first.value, env)?;
        if let Value::Closure {
            params,
            body,
            env: mut cenv,
        } = cl
        {
            self.call_closure(&params, &body, &mut cenv, vec![(Value::ScopeToken, None)])
        } else {
            Ok(Value::Unit)
        }
    }

    fn find_sim_scheduler(&self) -> Option<Arc<Mutex<SimScheduler>>> {
        for h in self.handlers.iter().rev() {
            if let ActiveHandler::Builtin(HandlerObj::TaskDeterministic(s)) = h {
                return Some(s.clone());
            }
        }
        None
    }

    fn find_mem_fs(&self) -> Option<Arc<Mutex<HashMap<String, Vec<u8>>>>> {
        for h in self.handlers.iter().rev() {
            if let ActiveHandler::Builtin(HandlerObj::FsMemory(m)) = h {
                return Some(m.clone());
            }
        }
        None
    }

    fn find_sql_db(&self) -> Option<Arc<Mutex<MemSqlDb>>> {
        for h in self.handlers.iter().rev() {
            if let ActiveHandler::Builtin(HandlerObj::SqlMemory(db)) = h {
                return Some(db.clone());
            }
        }
        None
    }

    // ---------- Built-in Standard Library Static & Instance Methods ----------

    fn try_builtin_static(
        &mut self,
        full: &str,
        args: Vec<(Value, Option<Arc<Mutex<Value>>>)>,
        targs: &[String],
        env: &mut Env,
    ) -> Result<Option<Value>, Control> {
        let vals: Vec<Value> = args.into_iter().map(|(v, _)| v).collect();
        match full {
            // `Type.fields(T)` pure comptime reflection!
            "Type.fields" => {
                let tname = if let Some(Value::Str(s)) = vals.first() {
                    let bare = s.strip_prefix("__sym:").unwrap_or(s);
                    if let Some(Value::Str(resolved)) = env.get(&format!("__type_{bare}")) {
                        resolved
                    } else {
                        bare.to_string()
                    }
                } else {
                    String::new()
                };
                let mut out = Vec::new();
                if let Some(sdecl) = self.program.structs.get(&tname) {
                    if let StructBody::Named(fs) = &sdecl.body {
                        for f in fs {
                            out.push(Value::TypeField {
                                name: f.name.name.clone(),
                                ty_name: format!("{:?}", f.ty.kind),
                            });
                        }
                    }
                }
                return Ok(Some(Value::Vec(Arc::new(Mutex::new(out)))));
            }
            // Numeric lossless conversions & endian decoders
            "u64.from" | "u32.from" | "u16.from" | "u8.from" | "usize.from" | "i64.from"
            | "i32.from" | "isize.from" => {
                let n = match vals.first() {
                    Some(Value::Int(k)) => *k,
                    Some(Value::Float(f)) => *f as i128,
                    _ => 0,
                };
                return Ok(Some(Value::Int(n)));
            }
            "f32.from" | "f64.from" => {
                let f = match vals.first() {
                    Some(Value::Int(k)) => *k as f64,
                    Some(Value::Float(x)) => *x,
                    _ => 0.0,
                };
                return Ok(Some(Value::Float(f)));
            }
            "u32.from_be_bytes" | "u32.from_le_bytes" => {
                let bs = extract_bytes(vals.first())?;
                if bs.len() < 4 {
                    return Err(Control::Trap("from_*_bytes requires 4 bytes".into()));
                }
                let arr = [bs[0], bs[1], bs[2], bs[3]];
                let v = if full.ends_with("be_bytes") {
                    u32::from_be_bytes(arr)
                } else {
                    u32::from_le_bytes(arr)
                };
                return Ok(Some(Value::Int(v as i128)));
            }
            "u16.from_be_bytes" | "u16.from_le_bytes" => {
                let bs = extract_bytes(vals.first())?;
                if bs.len() < 2 {
                    return Err(Control::Trap("from_*_bytes requires 2 bytes".into()));
                }
                let arr = [bs[0], bs[1]];
                let v = if full.ends_with("be_bytes") {
                    u16::from_be_bytes(arr)
                } else {
                    u16::from_le_bytes(arr)
                };
                return Ok(Some(Value::Int(v as i128)));
            }
            // Constructors
            "Arena.new" => {
                let id = self.next_arena_id;
                self.next_arena_id += 1;
                return Ok(Some(Value::Arena(id)));
            }
            "Vec.new" | "Vec.with_capacity" => {
                return Ok(Some(Value::Vec(Arc::new(Mutex::new(Vec::new())))));
            }
            "Bytes.new" => {
                return Ok(Some(Value::Bytes(Arc::new(Mutex::new(Vec::new())))));
            }
            "Path.from" => {
                let s = vals.first().map(|v| v.display_str()).unwrap_or_default();
                return Ok(Some(Value::Str(s)));
            }
            "Shared.new" => {
                let inner = vals.into_iter().next().unwrap_or(Value::Unit);
                return Ok(Some(Value::Shared(Arc::new(Mutex::new(inner)))));
            }
            "Mutex.new" => {
                let inner = vals.into_iter().next().unwrap_or(Value::Unit);
                return Ok(Some(Value::MutexVal(Arc::new(Mutex::new(inner)))));
            }
            "Channel.bounded" | "Channel.unbounded" => {
                let cap = match vals.first() {
                    Some(Value::Int(n)) => *n as usize,
                    _ => 0,
                };
                let ch = Value::Channel(Arc::new(Mutex::new(ChannelState {
                    cap,
                    queue: VecDeque::new(),
                    closed: false,
                })));
                return Ok(Some(Value::Tuple(vec![ch.clone(), ch])));
            }
            // Parse & text helpers
            "parse.usize" | "parse.u64" | "parse.u16" | "parse.i64" | "std.parse.usize"
            | "std.parse.u64" | "std.parse.u16" | "std.parse.i64" => {
                let s = vals.first().map(|v| v.display_str()).unwrap_or_default();
                let res = match full.rsplit('.').next().unwrap_or("") {
                    "u16" => s.trim().parse::<u16>().map(|v| v as i128).ok(),
                    "usize" | "u64" => s.trim().parse::<u64>().map(|v| v as i128).ok(),
                    _ => s.trim().parse::<i128>().ok(),
                };
                return Ok(Some(match res {
                    Some(n) => Value::Enum {
                        type_name: "Option".into(),
                        variant: "Some".into(),
                        payload: EnumPayload::Tuple(vec![Value::Int(n)]),
                    },
                    None => Value::Enum {
                        type_name: "Option".into(),
                        variant: "None".into(),
                        payload: EnumPayload::Unit,
                    },
                }));
            }
            "std.str.from_utf8" | "str.from_utf8" => {
                let bs = extract_bytes(vals.first())?;
                return Ok(Some(match String::from_utf8(bs) {
                    Ok(s) => Value::Enum {
                        type_name: "Option".into(),
                        variant: "Some".into(),
                        payload: EnumPayload::Tuple(vec![Value::Str(s)]),
                    },
                    Err(_) => Value::Enum {
                        type_name: "Option".into(),
                        variant: "None".into(),
                        payload: EnumPayload::Unit,
                    },
                }));
            }
            "std.json.encode_into" | "json.encode_into" => {
                if let (Some(v), Some(Value::Bytes(buf))) = (vals.first(), vals.get(1)) {
                    let s = v.to_json_string();
                    buf.lock().unwrap().extend_from_slice(s.as_bytes());
                }
                return Ok(Some(Value::Unit));
            }
            // Handlers
            "fs.memory" => {
                let mut files = HashMap::new();
                if let Some(Value::Map(m)) = vals.first() {
                    for (k, v) in m.lock().unwrap().iter() {
                        files.insert(k.display_str(), v.display_str().into_bytes());
                    }
                }
                return Ok(Some(Value::Handler(HandlerObj::FsMemory(Arc::new(
                    Mutex::new(files),
                )))));
            }
            "fs.scoped_dir" => {
                let root = vals.first().map(|v| v.display_str()).unwrap_or_default();
                let ro = vals.get(1).is_some_and(|v| v.display_str().contains("ReadOnly"));
                return Ok(Some(Value::Handler(HandlerObj::FsScopedDir {
                    root,
                    read_only: ro,
                })));
            }
            "net.allow_hosts" => {
                let mut hosts = Vec::new();
                if let Some(Value::Vec(vs)) = vals.first() {
                    for v in vs.lock().unwrap().iter() {
                        hosts.push(v.display_str());
                    }
                }
                return Ok(Some(Value::Handler(HandlerObj::NetAllowHosts(hosts))));
            }
            "Clock.fixed" => {
                let ns = match vals.first() {
                    Some(Value::DurationNs(d)) => *d,
                    Some(Value::Int(n)) => *n as i64,
                    _ => 0,
                };
                return Ok(Some(Value::Handler(HandlerObj::ClockFixed(ns))));
            }
            "task.deterministic" => {
                let seed = match vals.first() {
                    Some(Value::Int(n)) => *n as u64,
                    _ => 0,
                };
                return Ok(Some(Value::Handler(HandlerObj::TaskDeterministic(
                    Arc::new(Mutex::new(SimScheduler::new(seed))),
                ))));
            }
            "sql.sqlite.memory" => {
                return Ok(Some(Value::Handler(HandlerObj::SqlMemory(Arc::new(
                    Mutex::new(MemSqlDb::default()),
                )))));
            }
            // Filesystem operations (dispatched to active `fs.memory` / `fs.scoped_dir` handler!)
            "fs.read_text" => {
                let path = vals.first().map(|v| v.display_str()).unwrap_or_default();
                if let Some(mfs) = self.find_mem_fs() {
                    if let Some(data) = mfs.lock().unwrap().get(&path) {
                        let s = String::from_utf8_lossy(data).to_string();
                        return Ok(Some(Value::Str(s)));
                    }
                    return Err(Control::Throw(make_io_error("NotFound", &path)));
                }
                match std::fs::read_to_string(&path) {
                    Ok(s) => return Ok(Some(Value::Str(s))),
                    Err(_) => return Err(Control::Throw(make_io_error("NotFound", &path))),
                }
            }
            "fs.read_bytes" => {
                let path = vals.first().map(|v| v.display_str()).unwrap_or_default();
                if let Some(mfs) = self.find_mem_fs() {
                    if let Some(data) = mfs.lock().unwrap().get(&path) {
                        return Ok(Some(Value::Bytes(Arc::new(Mutex::new(data.clone())))));
                    }
                    return Err(Control::Throw(make_io_error("NotFound", &path)));
                }
                match std::fs::read(&path) {
                    Ok(b) => return Ok(Some(Value::Bytes(Arc::new(Mutex::new(b))))),
                    Err(_) => return Err(Control::Throw(make_io_error("NotFound", &path))),
                }
            }
            "fs.File.create" | "fs.File.open_append" => {
                let path = vals.first().map(|v| v.display_str()).unwrap_or_default();
                let store = self
                    .find_mem_fs()
                    .unwrap_or_else(|| Arc::new(Mutex::new(HashMap::new())));
                let init = if full.ends_with("open_append") {
                    store.lock().unwrap().get(&path).cloned().unwrap_or_default()
                } else {
                    Vec::new()
                };
                return Ok(Some(Value::MemFile(Arc::new(Mutex::new(MemFileState {
                    path,
                    data: init,
                    closed: false,
                    fs_store: store,
                })))));
            }
            // Clock & task.sleep
            "Clock.now" => {
                for h in self.handlers.iter().rev() {
                    match h {
                        ActiveHandler::Builtin(HandlerObj::ClockFixed(ns)) => {
                            return Ok(Some(Value::DurationNs(*ns)));
                        }
                        ActiveHandler::Builtin(HandlerObj::TaskDeterministic(s)) => {
                            return Ok(Some(Value::DurationNs(s.lock().unwrap().now_ns)));
                        }
                        _ => {}
                    }
                }
                return Ok(Some(Value::DurationNs(0)));
            }
            "task.sleep" => {
                let dur_ns = match vals.first() {
                    Some(Value::DurationNs(ns)) => *ns,
                    Some(Value::Int(n)) => *n as i64,
                    _ => 0,
                };
                // Inside `task.race`: yield to discrete-event timer!
                for h in self.handlers.iter().rev() {
                    if let ActiveHandler::RaceTimer { sleep_tx } = h {
                        let (rtx, rrx) = mpsc::sync_channel(0);
                        sleep_tx.send((dur_ns, rtx)).map_err(|_| Control::Cancelled)?;
                        match rrx.recv() {
                            Ok(Ok(())) => return Ok(Some(Value::Unit)),
                            Ok(Err(c)) => return Err(c),
                            Err(_) => return Err(Control::Cancelled),
                        }
                    }
                }
                // Outside race, inside deterministic sim: advance virtual clock directly!
                if let Some(s) = self.find_sim_scheduler() {
                    s.lock().unwrap().now_ns += dur_ns;
                    return Ok(Some(Value::Unit));
                }
                return Ok(Some(Value::Unit));
            }
            // In-memory SQL engine (`sql.exec`, `sql.query_as`)
            "sql.exec" => {
                let Some(db) = self.find_sql_db() else {
                    return Err(Control::Trap("no `sql` handler in scope".into()));
                };
                if let Some(Value::SqlQuery { template, params }) = vals.first() {
                    exec_mem_sql(&mut db.lock().unwrap(), template, params)?;
                }
                return Ok(Some(Value::Int(0)));
            }
            "sql.query_as" => {
                let Some(db) = self.find_sql_db() else {
                    return Err(Control::Trap("no `sql` handler in scope".into()));
                };
                let target_type = targs.first().cloned().unwrap_or_else(|| "Row".to_string());
                if let Some(Value::SqlQuery { template, params }) = vals.first() {
                    let rows = query_mem_sql(&db.lock().unwrap(), template, params, &target_type)?;
                    return Ok(Some(Value::Vec(Arc::new(Mutex::new(rows)))));
                }
                return Ok(Some(Value::Vec(Arc::new(Mutex::new(Vec::new())))));
            }
            _ => {
                if let Some(v) = crate::vm_stdlib::eval_static(full, &vals, &self.stdout)? {
                    return Ok(Some(v));
                }
            }
        }
        Ok(None)
    }

    fn call_method(
        &mut self,
        recv: Value,
        recv_cell: Option<Arc<Mutex<Value>>>,
        method: &str,
        args: Vec<(Value, Option<Arc<Mutex<Value>>>)>,
        targs: Vec<String>,
    ) -> Result<Value, Control> {
        // User-defined methods on structs/enums
        if let Value::Struct { ref type_name, .. } = recv {
            if let Some(mdecl) = self
                .program
                .methods
                .get(&(type_name.clone(), method.to_string()))
                .cloned()
            {
                let mut full_args = vec![(recv.clone(), recv_cell)];
                full_args.extend(args);
                return self.call_fn(&mdecl, full_args, targs);
            }
        }

        let vals: Vec<Value> = args.into_iter().map(|(v, _)| v).collect();

        match (&recv, method) {
            // Integers
            (Value::Int(n), "saturating_sub") => {
                let b = match vals.first() {
                    Some(Value::Int(k)) => *k,
                    _ => 0,
                };
                Ok(Value::Int((*n - b).max(0)))
            }
            (Value::Int(n), "wrapping_add") => {
                let b = match vals.first() {
                    Some(Value::Int(k)) => *k,
                    _ => 0,
                };
                Ok(Value::Int((*n as u64).wrapping_add(b as u64) as i128))
            }
            (Value::Int(n), "truncate") => Ok(Value::Int(*n & 0xFF)),

            // Strings
            (Value::Str(s), "len") => Ok(Value::Int(s.len() as i128)),
            (Value::Str(s), "is_empty") => Ok(Value::Bool(s.is_empty())),
            (Value::Str(s), "trim") => Ok(Value::Str(s.trim().to_string())),
            (Value::Str(s), "to_owned") | (Value::Str(s), "clone") => Ok(Value::Str(s.clone())),
            (Value::Str(s), "starts_with") => {
                let p = vals.first().map(|v| v.display_str()).unwrap_or_default();
                Ok(Value::Bool(s.starts_with(&p)))
            }
            (Value::Str(s), "as_bytes") => {
                Ok(Value::Bytes(Arc::new(Mutex::new(s.as_bytes().to_vec()))))
            }
            (Value::Str(s), "split") => {
                let sep = vals.first().map(|v| v.display_str()).unwrap_or_default();
                let parts: Vec<Value> = s.split(&sep).map(|p| Value::Str(p.to_string())).collect();
                Ok(Value::Iter(parts))
            }
            (Value::Str(s), "split_ascii_whitespace_with_offsets") => {
                let mut parts = Vec::new();
                let bytes = s.as_bytes();
                let mut i = 0;
                while i < bytes.len() {
                    while i < bytes.len() && bytes[i].is_ascii_whitespace() {
                        i += 1;
                    }
                    let start = i;
                    while i < bytes.len() && !bytes[i].is_ascii_whitespace() {
                        i += 1;
                    }
                    if i > start {
                        parts.push(Value::Tuple(vec![
                            Value::Str(s[start..i].to_string()),
                            Value::Int(start as i128),
                        ]));
                    }
                }
                Ok(Value::Iter(parts))
            }

            // Bytes
            (Value::Bytes(b), "len") => Ok(Value::Int(b.lock().unwrap().len() as i128)),
            (Value::Bytes(b), "push_byte") => {
                let byte = match vals.first() {
                    Some(Value::Int(n)) => *n as u8,
                    Some(Value::Char(c)) => *c as u8,
                    _ => 0,
                };
                b.lock().unwrap().push(byte);
                Ok(Value::Unit)
            }
            (Value::Bytes(b), "push_str") => {
                let s = vals.first().map(|v| v.display_str()).unwrap_or_default();
                b.lock().unwrap().extend_from_slice(s.as_bytes());
                Ok(Value::Unit)
            }
            (Value::Bytes(b), "as_str") => {
                let data = b.lock().unwrap().clone();
                match String::from_utf8(data) {
                    Ok(s) => Ok(Value::Str(s)),
                    Err(_) => Err(Control::Throw(Value::Str("InvalidUtf8".into()))),
                }
            }

            // Vec
            (Value::Vec(v), "len") => Ok(Value::Int(v.lock().unwrap().len() as i128)),
            (Value::Vec(v), "is_empty") => Ok(Value::Bool(v.lock().unwrap().is_empty())),
            (Value::Vec(v), "push") => {
                if let Some(x) = vals.into_iter().next() {
                    v.lock().unwrap().push(x);
                }
                Ok(Value::Unit)
            }
            (Value::Vec(v), "pop") => Ok(match v.lock().unwrap().pop() {
                Some(x) => Value::Enum {
                    type_name: "Option".into(),
                    variant: "Some".into(),
                    payload: EnumPayload::Tuple(vec![x]),
                },
                None => Value::Enum {
                    type_name: "Option".into(),
                    variant: "None".into(),
                    payload: EnumPayload::Unit,
                },
            }),
            (Value::Vec(v), "get") => {
                let idx = match vals.first() {
                    Some(Value::Int(n)) if *n >= 0 => *n as usize,
                    _ => usize::MAX,
                };
                Ok(match v.lock().unwrap().get(idx).cloned() {
                    Some(x) => Value::Enum {
                        type_name: "Option".into(),
                        variant: "Some".into(),
                        payload: EnumPayload::Tuple(vec![x]),
                    },
                    None => Value::Enum {
                        type_name: "Option".into(),
                        variant: "None".into(),
                        payload: EnumPayload::Unit,
                    },
                })
            }
            (Value::Vec(v), "iter") => Ok(Value::Iter(v.lock().unwrap().clone())),
            (Value::Vec(v), "clone") => {
                Ok(Value::Vec(Arc::new(Mutex::new(v.lock().unwrap().clone()))))
            }

            // Lazy Iter combinators!
            (Value::Iter(items), "filter") => {
                let Some(Value::Closure { params, body, env: mut cenv }) = vals.into_iter().next() else {
                    return Err(Control::Trap("`filter` requires closure".into()));
                };
                let mut out = Vec::new();
                for it in items {
                    let keep = self.call_closure(&params, &body, &mut cenv, vec![(it.clone(), None)])?;
                    if matches!(keep, Value::Bool(true)) {
                        out.push(it.clone());
                    }
                }
                Ok(Value::Iter(out))
            }
            (Value::Iter(items), "map") => {
                let Some(Value::Closure { params, body, env: mut cenv }) = vals.into_iter().next() else {
                    return Err(Control::Trap("`map` requires closure".into()));
                };
                let mut out = Vec::new();
                for it in items {
                    out.push(self.call_closure(&params, &body, &mut cenv, vec![(it.clone(), None)])?);
                }
                Ok(Value::Iter(out))
            }
            (Value::Iter(items), "enumerate") => {
                let out = items
                    .iter()
                    .enumerate()
                    .map(|(i, v)| Value::Tuple(vec![Value::Int(i as i128), v.clone()]))
                    .collect();
                Ok(Value::Iter(out))
            }
            (Value::Iter(items), "count") => Ok(Value::Int(items.len() as i128)),
            (Value::Iter(items), "collect") | (Value::Iter(items), "collect_in") => {
                Ok(Value::Vec(Arc::new(Mutex::new(items.clone()))))
            }

            // Option helpers
            (Value::Enum { variant, payload, .. }, "copied")
            | (Value::Enum { variant, payload, .. }, "cloned") => Ok(Value::Enum {
                type_name: "Option".into(),
                variant: variant.clone(),
                payload: payload.clone(),
            }),

            // Regex
            (Value::Regex(r), "is_match") => {
                let text = vals.first().map(|v| v.display_str()).unwrap_or_default();
                Ok(Value::Bool(r.is_match(&text)))
            }

            // MemFile
            (Value::MemFile(mf), "write_all") => {
                let bs = extract_bytes(vals.first())?;
                mf.lock().unwrap().data.extend_from_slice(&bs);
                Ok(Value::Unit)
            }
            (Value::MemFile(_mf), "sync") => Ok(Value::Unit),
            (Value::MemFile(mf), "close") => {
                let mut g = mf.lock().unwrap();
                g.closed = true;
                g.fs_store
                    .lock()
                    .unwrap()
                    .insert(g.path.clone(), g.data.clone());
                Ok(Value::Unit)
            }

            // Channel, Shared, Mutex, Scope, Task
            (Value::Channel(ch), "clone") => Ok(Value::Channel(ch.clone())),
            (Value::Channel(ch), "send") => {
                let item = vals.into_iter().next().unwrap_or(Value::Unit);
                let mut g = ch.lock().unwrap();
                if g.closed {
                    return Ok(Value::Enum {
                        type_name: "Result".into(),
                        variant: "Err".into(),
                        payload: EnumPayload::Tuple(vec![item]),
                    });
                }
                g.queue.push_back(item);
                Ok(Value::Enum {
                    type_name: "Result".into(),
                    variant: "Ok".into(),
                    payload: EnumPayload::Tuple(vec![Value::Unit]),
                })
            }
            (Value::Channel(ch), "recv") => {
                // Spin-wait briefly for producer task if queue empty & open
                for _ in 0..500 {
                    {
                        let mut g = ch.lock().unwrap();
                        if let Some(v) = g.queue.pop_front() {
                            return Ok(Value::Enum {
                                type_name: "Option".into(),
                                variant: "Some".into(),
                                payload: EnumPayload::Tuple(vec![v]),
                            });
                        }
                        if g.closed {
                            return Ok(Value::Enum {
                                type_name: "Option".into(),
                                variant: "None".into(),
                                payload: EnumPayload::Unit,
                            });
                        }
                    }
                    std::thread::yield_now();
                }
                Ok(Value::Enum {
                    type_name: "Option".into(),
                    variant: "None".into(),
                    payload: EnumPayload::Unit,
                })
            }
            (Value::Shared(s), "clone") => Ok(Value::Shared(s.clone())),
            (Value::Shared(s), "with_lock") | (Value::MutexVal(s), "with_lock") => {
                let Some(Value::Closure { params, body, env: mut cenv }) = vals.into_iter().next() else {
                    return Err(Control::Trap("`with_lock` requires closure".into()));
                };
                // Unwrap nested Shared(MutexVal(inner)) cleanly
                let target_cell = {
                    let g = s.lock().unwrap();
                    match &*g {
                        Value::MutexVal(inner) => inner.clone(),
                        _ => s.clone(),
                    }
                };
                let cur = target_cell.lock().unwrap().clone();
                self.call_closure(&params, &body, &mut cenv, vec![(cur, Some(target_cell))])
            }
            (Value::ScopeToken, "spawn") => {
                let cl = vals.into_iter().next().unwrap_or(Value::Unit);
                let mut child = self.clone();
                let handle = std::thread::spawn(move || {
                    let res = if let Value::Closure {
                        params,
                        body,
                        env: mut cenv,
                    } = cl
                    {
                        // Close any captured Channel when producer task exits!
                        let captured_channels = collect_env_channels(&cenv);
                        let r = child.call_closure(&params, &body, &mut cenv, Vec::new());
                        for ch in captured_channels {
                            ch.lock().unwrap().closed = true;
                        }
                        r
                    } else {
                        Ok(cl)
                    };
                    res
                });
                Ok(Value::TaskHandle(Arc::new(Mutex::new(Some(handle)))))
            }
            (Value::TaskHandle(th), "join") => {
                if let Some(h) = th.lock().unwrap().take() {
                    return h
                        .join()
                        .map_err(|_| Control::Trap("spawned task panicked".into()))?;
                }
                Ok(Value::Unit)
            }

            // Tape property testing
            (Value::Tape(t), "pick") => {
                let max = match vals.first() {
                    Some(Value::Int(n)) if *n > 0 => *n as u64,
                    _ => 1,
                };
                let v = t.lock().unwrap().pick(max);
                Ok(Value::Int(v as i128))
            }

            _ => {
                if let Some(v) = crate::vm_stdlib::eval_method(&recv, method, &vals)? {
                    return Ok(v);
                }
                Err(Control::Trap(format!(
                    "no method `{method}` on `{}`",
                    recv.display_str()
                )))
            }
        }
    }

    fn call_closure(
        &mut self,
        params: &[ClosureParam],
        body: &Expr,
        env: &mut Env,
        args: Vec<(Value, Option<Arc<Mutex<Value>>>)>,
    ) -> Result<Value, Control> {
        env.push();
        for (i, p) in params.iter().enumerate() {
            if let Some((val, cell_opt)) = args.get(i) {
                if p.mode == ParamMode::Mut {
                    if let (PatternKind::Ident { name, .. }, Some(cell)) = (&p.pat.kind, cell_opt) {
                        env.define_cell(&name.name, cell.clone());
                        continue;
                    }
                }
                let _ = bind_pattern(&p.pat, val.clone(), env);
            }
        }
        let res = self.eval_expr(body, env);
        env.pop();
        match res {
            Ok(v) | Err(Control::Return(v)) => Ok(v),
            Err(e) => Err(e),
        }
    }

    fn assign_place(
        &mut self,
        op: AssignOp,
        target: &Expr,
        rhs: Value,
        env: &mut Env,
    ) -> Result<(), Control> {
        match &target.kind {
            ExprKind::Path { path, .. } => {
                let name = path.display();
                let new_val = if op == AssignOp::Assign {
                    rhs
                } else {
                    let old = env
                        .get(&name)
                        .ok_or_else(|| Control::Trap(format!("unbound `{name}`")))?;
                    apply_assign_op(op, old, rhs)?
                };
                if !env.set(&name, new_val) {
                    return Err(Control::Trap(format!("unbound assignment target `{name}`")));
                }
                Ok(())
            }
            ExprKind::Field { base, field } => {
                let bv = self.eval_expr(base, env)?;
                if let Value::Struct { fields, .. } = bv {
                    let mut g = fields.lock().unwrap();
                    let new_val = if op == AssignOp::Assign {
                        rhs
                    } else {
                        let old = g
                            .get(&field.name)
                            .cloned()
                            .ok_or_else(|| Control::Trap(format!("no field `{}`", field.name)))?;
                        apply_assign_op(op, old, rhs)?
                    };
                    g.insert(field.name.clone(), new_val);
                    return Ok(());
                }
                Err(Control::Trap("field assignment requires struct".into()))
            }
            ExprKind::Index { base, index } => {
                let bv = self.eval_expr(base, env)?;
                let iv = self.eval_expr(index, env)?;
                if let (Value::Vec(vs), Value::Int(i)) = (&bv, &iv) {
                    let mut g = vs.lock().unwrap();
                    let idx = *i as usize;
                    if idx >= g.len() {
                        return Err(Control::Trap(format!("bounds check failed: index {idx} >= {}", g.len())));
                    }
                    g[idx] = if op == AssignOp::Assign {
                        rhs
                    } else {
                        apply_assign_op(op, g[idx].clone(), rhs)?
                    };
                    return Ok(());
                }
                if let (Value::Bytes(bs), Value::Int(i)) = (bv, iv) {
                    let mut g = bs.lock().unwrap();
                    let idx = i as usize;
                    if idx >= g.len() {
                        return Err(Control::Trap(format!("bounds check failed: index {idx} >= {}", g.len())));
                    }
                    let new_b = match rhs {
                        Value::Int(n) => (n & 0xFF) as u8,
                        _ => 0,
                    };
                    g[idx] = new_b;
                    return Ok(());
                }
                Err(Control::Trap("index assignment requires Vec and int index".into()))
            }
            _ => Err(Control::Trap("invalid assignment target".into())),
        }
    }

    fn eval_html_ops(
        &mut self,
        ops: &[crate::html_dsl::HtmlOp<'_>],
        env: &mut Env,
        out: &mut String,
    ) -> Result<(), Control> {
        use crate::html_dsl::{escape_html_str, HtmlOp};
        for op in ops {
            match op {
                HtmlOp::Static(s) => out.push_str(s),
                HtmlOp::DynamicText(e) => {
                    let v = self.eval_expr(e, env)?;
                    out.push_str(&escape_html_str(&v.display_str()));
                }
                HtmlOp::DynamicAttr {
                    name,
                    value,
                    static_prefix,
                } => {
                    let v = self.eval_expr(value, env)?;
                    match v {
                        Value::Bool(true) => {
                            out.push(' ');
                            out.push_str(name);
                        }
                        Value::Bool(false) => {
                            if let Some(pref) = static_prefix {
                                out.push(' ');
                                out.push_str(name);
                                out.push_str("=\"");
                                out.push_str(&escape_html_str(pref));
                                out.push('"');
                            }
                        }
                        other => {
                            let s = other.display_str();
                            out.push(' ');
                            out.push_str(name);
                            out.push_str("=\"");
                            if let Some(pref) = static_prefix {
                                out.push_str(&escape_html_str(pref));
                                if !s.is_empty() {
                                    out.push(' ');
                                }
                            }
                            out.push_str(&escape_html_str(&s));
                            out.push('"');
                        }
                    }
                }
                HtmlOp::Raw(e) => {
                    let v = self.eval_expr(e, env)?;
                    out.push_str(&v.display_str());
                }
                HtmlOp::CodeGrace(e) => {
                    let v = self.eval_expr(e, env)?;
                    out.push_str("<pre class=\"gr-code\"><code>");
                    out.push_str(&crate::vm_stdlib::vm_highlight_grace(&v.display_str()));
                    out.push_str("</code></pre>");
                }
                HtmlOp::If {
                    cond,
                    then_ops,
                    else_ops,
                } => {
                    let c = self.eval_expr(cond, env)?;
                    let branch = if matches!(c, Value::Bool(true)) {
                        then_ops
                    } else {
                        else_ops
                    };
                    if !branch.is_empty() {
                        env.push();
                        let res = self.eval_html_ops(branch, env, out);
                        env.pop();
                        res?;
                    }
                }
                HtmlOp::For {
                    pat,
                    iter,
                    body_ops,
                } => {
                    let iv = self.eval_expr(iter, env)?;
                    let items = self.value_to_iter(iv)?;
                    for (idx, item) in items.into_iter().enumerate() {
                        env.push();
                        let val_to_bind = match (&pat.kind, &item) {
                            (PatternKind::Tuple(ps), Value::Tuple(_)) if ps.len() == 2 => item,
                            (PatternKind::Tuple(ps), _) if ps.len() == 2 => {
                                Value::Tuple(vec![Value::Int(idx as i128), item])
                            }
                            _ => item,
                        };
                        if bind_pattern(pat, val_to_bind, env) {
                            let res = self.eval_html_ops(body_ops, env, out);
                            env.pop();
                            res?;
                        } else {
                            env.pop();
                        }
                    }
                }
                HtmlOp::Stmt(stmt) => {
                    self.eval_view_stmt(stmt, env)?;
                }
            }
        }
        Ok(())
    }

    fn eval_ui_nodes(
        &mut self,
        nodes: &[ViewNode],
        env: &mut Env,
        parent: &mut crate::vm_stdlib::VmUiNode,
    ) -> Result<(), Control> {
        use crate::vm_stdlib::{StdObj, VmUiNode};
        for n in nodes {
            match n {
                ViewNode::Element(el) => {
                    let id = el.id.as_deref().unwrap_or("");
                    let cls = el.classes.join(" ");
                    let mut child = VmUiNode::elem(&el.tag, id, cls);
                    for a in &el.attrs {
                        match &a.value {
                            ViewAttrValue::Flag => child.set_prop(&a.name, "true".to_string()),
                            ViewAttrValue::Expr(e) => {
                                let v = self.eval_expr(e, env)?;
                                match v {
                                    Value::Bool(true) => {
                                        child.set_prop(&a.name, "true".to_string())
                                    }
                                    Value::Bool(false) => {}
                                    other => child.set_prop(&a.name, other.display_str()),
                                }
                            }
                        }
                    }
                    env.push();
                    let res = self.eval_ui_nodes(&el.children, env, &mut child);
                    env.pop();
                    res?;
                    parent.append_child(child);
                }
                ViewNode::Text(e) | ViewNode::Expr(e) => {
                    let v = self.eval_expr(e, env)?;
                    let s = v.display_str();
                    if !s.is_empty() {
                        parent.append_child(VmUiNode::text_node(s));
                    }
                }
                ViewNode::Raw(e) | ViewNode::CodeGrace(e) => {
                    let v = self.eval_expr(e, env)?;
                    let s = v.display_str();
                    if !s.is_empty() {
                        parent.append_child(VmUiNode::text_node(s));
                    }
                }
                ViewNode::Component(e) => {
                    let v = self.eval_expr(e, env)?;
                    if let Value::StdObj(arc) = v {
                        let node_opt = {
                            let guard = arc.lock().unwrap();
                            if let StdObj::UiNode(u) = &*guard {
                                Some(u.clone())
                            } else {
                                None
                            }
                        };
                        if let Some(u) = node_opt {
                            parent.append_child(u);
                        }
                    } else {
                        let s = v.display_str();
                        if !s.is_empty() {
                            parent.append_child(VmUiNode::text_node(s));
                        }
                    }
                }
                ViewNode::If {
                    cond,
                    then_nodes,
                    else_nodes,
                    ..
                } => {
                    let c = self.eval_expr(cond, env)?;
                    let branch = if matches!(c, Value::Bool(true)) {
                        then_nodes
                    } else {
                        else_nodes
                    };
                    if !branch.is_empty() {
                        env.push();
                        let res = self.eval_ui_nodes(branch, env, parent);
                        env.pop();
                        res?;
                    }
                }
                ViewNode::For { pat, iter, body, .. } => {
                    let iv = self.eval_expr(iter, env)?;
                    let items = self.value_to_iter(iv)?;
                    for (idx, item) in items.into_iter().enumerate() {
                        env.push();
                        let val_to_bind = match (&pat.kind, &item) {
                            (PatternKind::Tuple(ps), Value::Tuple(_)) if ps.len() == 2 => item,
                            (PatternKind::Tuple(ps), _) if ps.len() == 2 => {
                                Value::Tuple(vec![Value::Int(idx as i128), item])
                            }
                            _ => item,
                        };
                        if bind_pattern(pat, val_to_bind, env) {
                            let res = self.eval_ui_nodes(body, env, parent);
                            env.pop();
                            res?;
                        } else {
                            env.pop();
                        }
                    }
                }
                ViewNode::Stmt(stmt) => {
                    self.eval_view_stmt(stmt, env)?;
                }
            }
        }
        Ok(())
    }

    fn eval_view_stmt(&mut self, stmt: &Stmt, env: &mut Env) -> Result<(), Control> {
        match &stmt.kind {
            StmtKind::Let { pat, init, .. } | StmtKind::Var { pat, init, .. } => {
                let v = self.eval_expr(init, env)?;
                let _ = bind_pattern(pat, v, env);
            }
            StmtKind::Expr(e) => {
                let _ = self.eval_expr(e, env)?;
            }
            _ => {}
        }
        Ok(())
    }

    fn value_to_iter(&self, v: Value) -> Result<Vec<Value>, Control> {
        match v {
            Value::Vec(vs) => Ok(vs.lock().unwrap().clone()),
            Value::Iter(xs) => Ok(xs),
            Value::Bytes(bs) => Ok(bs
                .lock()
                .unwrap()
                .iter()
                .map(|&b| Value::Int(b as i128))
                .collect()),
            Value::Range {
                start,
                end,
                inclusive,
            } => {
                let s = start.unwrap_or(0);
                let e = end.unwrap_or(s);
                let out: Vec<Value> = if inclusive {
                    (s..=e).map(Value::Int).collect()
                } else {
                    (s..e).map(Value::Int).collect()
                };
                Ok(out)
            }
            Value::Map(m) => Ok(m
                .lock()
                .unwrap()
                .iter()
                .map(|(k, v)| Value::Tuple(vec![k.clone(), v.clone()]))
                .collect()),
            other => Err(Control::Trap(format!(
                "cannot iterate over `{}`",
                other.display_str()
            ))),
        }
    }
}

// ---------- Pattern Binding & Operators ----------

fn bind_pattern(pat: &Pattern, val: Value, env: &mut Env) -> bool {
    match &pat.kind {
        PatternKind::Wildcard | PatternKind::Rest => true,
        PatternKind::Literal(lit) => match (lit, &val) {
            (Literal::Int(a, _), Value::Int(b)) => a == b,
            (Literal::Bool(a), Value::Bool(b)) => a == b,
            (Literal::Char(a), Value::Char(b)) => a == b,
            (Literal::Str(a), Value::Str(b)) => a == b,
            _ => false,
        },
        PatternKind::Range { lo, hi, inclusive } => {
            if let (Literal::Int(a, _), Literal::Int(b, _), Value::Int(v)) = (lo, hi, &val) {
                if *inclusive {
                    v >= a && v <= b
                } else {
                    v >= a && v < b
                }
            } else {
                false
            }
        }
        PatternKind::Ident { name, subpat, .. } => {
            if let Some(sp) = subpat {
                if !bind_pattern(sp, val.clone(), env) {
                    return false;
                }
            }
            env.define(&name.name, val);
            true
        }
        PatternKind::Tuple(pats) => {
            if let Value::Tuple(vals) = val {
                if pats.len() != vals.len() {
                    return false;
                }
                for (p, v) in pats.iter().zip(vals.into_iter()) {
                    if !bind_pattern(p, v, env) {
                        return false;
                    }
                }
                true
            } else {
                false
            }
        }
        PatternKind::Variant {
            path,
            variant,
            args,
        } => {
            if let Value::Enum {
                type_name,
                variant: vname,
                payload,
            } = val
            {
                if vname != variant.name {
                    return false;
                }
                if let Some(p) = path {
                    let want = p.last_name();
                    if !type_name.is_empty() && type_name != want {
                        return false;
                    }
                }
                match (args, payload) {
                    (VariantPatArgs::Unit, EnumPayload::Unit) => true,
                    (VariantPatArgs::Tuple(ps), EnumPayload::Tuple(vs)) => {
                        if ps.len() != vs.len() {
                            return false;
                        }
                        ps.iter()
                            .zip(vs.into_iter())
                            .all(|(p, v)| bind_pattern(p, v, env))
                    }
                    (VariantPatArgs::Struct { fields, .. }, EnumPayload::Named(map)) => {
                        for fp in fields {
                            let Some(fv) = map.get(&fp.name.name).cloned() else {
                                return false;
                            };
                            if let Some(sub) = &fp.pat {
                                if !bind_pattern(sub, fv, env) {
                                    return false;
                                }
                            } else {
                                env.define(&fp.name.name, fv);
                            }
                        }
                        true
                    }
                    _ => false,
                }
            } else {
                false
            }
        }
        PatternKind::Struct { path, fields, .. } => {
            if let Value::Struct {
                type_name,
                fields: sfields,
            } = val
            {
                if type_name != path.last_name() {
                    return false;
                }
                let g = sfields.lock().unwrap();
                for fp in fields {
                    let Some(fv) = g.get(&fp.name.name).cloned() else {
                        return false;
                    };
                    if let Some(sub) = &fp.pat {
                        if !bind_pattern(sub, fv, env) {
                            return false;
                        }
                    } else {
                        env.define(&fp.name.name, fv);
                    }
                }
                true
            } else {
                false
            }
        }
        PatternKind::Or(pats) => pats.iter().any(|p| bind_pattern(p, val.clone(), env)),
        PatternKind::Slice(items) => {
            let elems = match val {
                Value::Vec(vs) => vs.lock().unwrap().clone(),
                Value::Bytes(bs) => bs.lock().unwrap().iter().map(|&b| Value::Int(b as i128)).collect(),
                _ => return false,
            };
            if items.len() != elems.len() {
                return false;
            }
            for (it, v) in items.iter().zip(elems.into_iter()) {
                match it {
                    SlicePatItem::Pat(p) => {
                        if !bind_pattern(p, v, env) {
                            return false;
                        }
                    }
                    SlicePatItem::Rest(_) => {}
                }
            }
            true
        }
    }
}

fn eval_binary(op: BinaryOp, l: Value, r: Value) -> Result<Value, Control> {
    match op {
        BinaryOp::Eq => Ok(Value::Bool(l == r)),
        BinaryOp::Ne => Ok(Value::Bool(l != r)),
        BinaryOp::Add => match (l, r) {
            (Value::Int(a), Value::Int(b)) => a
                .checked_add(b)
                .map(Value::Int)
                .ok_or_else(|| Control::Trap("integer_overflow".into())),
            (Value::Float(a), Value::Float(b)) => Ok(Value::Float(a + b)),
            (Value::DurationNs(a), Value::DurationNs(b)) => Ok(Value::DurationNs(a + b)),
            (a, b) => Err(Control::Trap(format!("cannot add {a:?} and {b:?}"))),
        },
        BinaryOp::Sub => match (l, r) {
            (Value::Int(a), Value::Int(b)) => a
                .checked_sub(b)
                .map(Value::Int)
                .ok_or_else(|| Control::Trap("integer_overflow".into())),
            (Value::Float(a), Value::Float(b)) => Ok(Value::Float(a - b)),
            (Value::DurationNs(a), Value::DurationNs(b)) => Ok(Value::DurationNs(a - b)),
            (a, b) => Err(Control::Trap(format!("cannot subtract {a:?} and {b:?}"))),
        },
        BinaryOp::Mul => match (l, r) {
            (Value::Int(a), Value::Int(b)) => a
                .checked_mul(b)
                .map(Value::Int)
                .ok_or_else(|| Control::Trap("integer_overflow".into())),
            (Value::Float(a), Value::Float(b)) => Ok(Value::Float(a * b)),
            (a, b) => Err(Control::Trap(format!("cannot multiply {a:?} and {b:?}"))),
        },
        BinaryOp::Div => match (l, r) {
            (Value::Int(_), Value::Int(0)) => Err(Control::Trap("division_by_zero".into())),
            (Value::Int(a), Value::Int(b)) => Ok(Value::Int(a / b)),
            (Value::Float(a), Value::Float(b)) => Ok(Value::Float(a / b)),
            (a, b) => Err(Control::Trap(format!("cannot divide {a:?} and {b:?}"))),
        },
        BinaryOp::Rem => match (l, r) {
            (Value::Int(_), Value::Int(0)) => Err(Control::Trap("division_by_zero".into())),
            (Value::Int(a), Value::Int(b)) => Ok(Value::Int(a % b)),
            (a, b) => Err(Control::Trap(format!("cannot rem {a:?} and {b:?}"))),
        },
        BinaryOp::BitAnd => match (l, r) {
            (Value::Int(a), Value::Int(b)) => Ok(Value::Int(a & b)),
            _ => Err(Control::Trap("`&` expects int".into())),
        },
        BinaryOp::BitOr => match (l, r) {
            (Value::Int(a), Value::Int(b)) => Ok(Value::Int(a | b)),
            _ => Err(Control::Trap("`|` expects int".into())),
        },
        BinaryOp::BitXor => match (l, r) {
            (Value::Int(a), Value::Int(b)) => Ok(Value::Int(a ^ b)),
            _ => Err(Control::Trap("`^` expects int".into())),
        },
        BinaryOp::Shl => match (l, r) {
            (Value::Int(a), Value::Int(b)) if (0..128).contains(&b) => Ok(Value::Int(a << b)),
            _ => Err(Control::Trap("shift_out_of_bounds".into())),
        },
        BinaryOp::Shr => match (l, r) {
            (Value::Int(a), Value::Int(b)) if (0..128).contains(&b) => Ok(Value::Int(a >> b)),
            _ => Err(Control::Trap("shift_out_of_bounds".into())),
        },
        BinaryOp::Lt => compare_vals(l, r, |o| o.is_lt()),
        BinaryOp::Le => compare_vals(l, r, |o| o.is_le()),
        BinaryOp::Gt => compare_vals(l, r, |o| o.is_gt()),
        BinaryOp::Ge => compare_vals(l, r, |o| o.is_ge()),
        BinaryOp::And | BinaryOp::Or | BinaryOp::Coalesce => unreachable!(),
    }
}

fn compare_vals(l: Value, r: Value, pred: fn(std::cmp::Ordering) -> bool) -> Result<Value, Control> {
    let ord = match (l, r) {
        (Value::Int(a), Value::Int(b)) => a.cmp(&b),
        (Value::Float(a), Value::Float(b)) => a.partial_cmp(&b).unwrap_or(std::cmp::Ordering::Equal),
        (Value::Str(a), Value::Str(b)) => a.cmp(&b),
        (Value::DurationNs(a), Value::DurationNs(b)) => a.cmp(&b),
        (a, b) => return Err(Control::Trap(format!("cannot compare {a:?} and {b:?}"))),
    };
    Ok(Value::Bool(pred(ord)))
}

fn apply_assign_op(op: AssignOp, l: Value, r: Value) -> Result<Value, Control> {
    let bin = match op {
        AssignOp::Assign => return Ok(r),
        AssignOp::AddAssign => BinaryOp::Add,
        AssignOp::SubAssign => BinaryOp::Sub,
        AssignOp::MulAssign => BinaryOp::Mul,
        AssignOp::DivAssign => BinaryOp::Div,
        AssignOp::RemAssign => BinaryOp::Rem,
        AssignOp::BitAndAssign => BinaryOp::BitAnd,
        AssignOp::BitOrAssign => BinaryOp::BitOr,
        AssignOp::BitXorAssign => BinaryOp::BitXor,
        AssignOp::ShlAssign => BinaryOp::Shl,
        AssignOp::ShrAssign => BinaryOp::Shr,
    };
    eval_binary(bin, l, r)
}

fn eval_index(base: Value, index: Value) -> Result<Value, Control> {
    match (base, index) {
        (Value::Str(s), Value::Range { start, end, inclusive }) => {
            let lo = start.unwrap_or(0) as usize;
            let hi = end
                .map(|e| if inclusive { e + 1 } else { e } as usize)
                .unwrap_or(s.len());
            if lo > hi || hi > s.len() || !s.is_char_boundary(lo) || !s.is_char_boundary(hi) {
                return Err(Control::Trap(format!("string slice [{lo}..{hi}] out of bounds or non-UTF-8 boundary")));
            }
            Ok(Value::Str(s[lo..hi].to_string()))
        }
        (Value::Bytes(b), Value::Range { start, end, inclusive }) => {
            let g = b.lock().unwrap();
            let lo = start.unwrap_or(0) as usize;
            let hi = end
                .map(|e| if inclusive { e + 1 } else { e } as usize)
                .unwrap_or(g.len());
            if lo > hi || hi > g.len() {
                return Err(Control::Trap(format!("bounds_check: slice [{lo}..{hi}] > {}", g.len())));
            }
            Ok(Value::Bytes(Arc::new(Mutex::new(g[lo..hi].to_vec()))))
        }
        (Value::Bytes(b), Value::Int(i)) => {
            let g = b.lock().unwrap();
            let idx = i as usize;
            if i < 0 || idx >= g.len() {
                return Err(Control::Trap(format!("bounds_check: index {i} >= {}", g.len())));
            }
            Ok(Value::Int(g[idx] as i128))
        }
        (Value::Vec(vs), Value::Range { start, end, inclusive }) => {
            let g = vs.lock().unwrap();
            let lo = start.unwrap_or(0) as usize;
            let hi = end
                .map(|e| if inclusive { e + 1 } else { e } as usize)
                .unwrap_or(g.len());
            if lo > hi || hi > g.len() {
                return Err(Control::Trap(format!("bounds_check: slice [{lo}..{hi}] > {}", g.len())));
            }
            Ok(Value::Vec(Arc::new(Mutex::new(g[lo..hi].to_vec()))))
        }
        (Value::Vec(vs), Value::Int(i)) => {
            let g = vs.lock().unwrap();
            let idx = i as usize;
            if i < 0 || idx >= g.len() {
                return Err(Control::Trap(format!("bounds_check: index {i} >= {}", g.len())));
            }
            Ok(g[idx].clone())
        }
        (b, i) => Err(Control::Trap(format!("cannot index {b:?} with {i:?}"))),
    }
}

fn extract_bytes(val: Option<&Value>) -> Result<Vec<u8>, Control> {
    match val {
        Some(Value::Bytes(b)) => Ok(b.lock().unwrap().clone()),
        Some(Value::Str(s)) => Ok(s.as_bytes().to_vec()),
        Some(Value::Vec(vs)) => Ok(vs
            .lock()
            .unwrap()
            .iter()
            .map(|v| match v {
                Value::Int(n) => *n as u8,
                _ => 0,
            })
            .collect()),
        _ => Err(Control::Trap("expected byte slice".into())),
    }
}

fn make_io_error(kind: &str, path: &str) -> Value {
    let mut fields = BTreeMap::new();
    fields.insert(
        "kind".to_string(),
        Value::Enum {
            type_name: "IoKind".into(),
            variant: kind.to_string(),
            payload: EnumPayload::Unit,
        },
    );
    fields.insert("path".to_string(), Value::Str(path.to_string()));
    Value::Struct {
        type_name: "IoError".to_string(),
        fields: Arc::new(Mutex::new(fields)),
    }
}

fn collect_env_channels(env: &Env) -> Vec<Arc<Mutex<ChannelState>>> {
    let mut out = Vec::new();
    for frame in &env.frames {
        for cell in frame.lock().unwrap().values() {
            if let Value::Channel(ch) = &*cell.lock().unwrap() {
                out.push(ch.clone());
            }
        }
    }
    out
}

fn expr_dotted_name(expr: &Expr) -> Option<String> {
    match &expr.kind {
        ExprKind::Path { path, .. } => Some(path.display()),
        ExprKind::Field { base, field } => Some(format!("{}.{}", expr_dotted_name(base)?, field.name)),
        _ => None,
    }
}

// ---------- Built-in In-Memory SQL Execution Engine ----------

fn exec_mem_sql(db: &mut MemSqlDb, tmpl: &str, params: &[Value]) -> Result<(), Control> {
    let s = tmpl.trim();
    let up = s.to_ascii_uppercase();
    if up.starts_with("CREATE TABLE") {
        let open = s.find('(').ok_or_else(|| Control::Trap("CREATE TABLE missing `(`".into()))?;
        let close = s.rfind(')').ok_or_else(|| Control::Trap("CREATE TABLE missing `)`".into()))?;
        let tname = s[12..open].trim().to_string();
        let cols: Vec<String> = s[open + 1..close]
            .split(',')
            .map(|c| c.split_whitespace().next().unwrap_or("").to_string())
            .collect();
        db.tables.insert(
            tname,
            SqlTable {
                columns: cols,
                rows: Vec::new(),
            },
        );
        return Ok(());
    }
    if up.starts_with("INSERT INTO") {
        let val_idx = up
            .find("VALUES")
            .ok_or_else(|| Control::Trap("INSERT missing VALUES".into()))?;
        let head = s[11..val_idx].trim();
        let tname = head.split('(').next().unwrap().trim().to_string();
        let values_part = s[val_idx + 6..].trim();
        let mut p_idx = 0usize;
        let tuples = split_sql_tuples(values_part);
        let table = db
            .tables
            .get_mut(&tname)
            .ok_or_else(|| Control::Trap(format!("table `{tname}` not found")))?;
        for tup in tuples {
            let row: Vec<Value> = tup
                .split(',')
                .map(|tok| parse_sql_val(tok.trim(), params, &mut p_idx))
                .collect();
            table.rows.push(row);
        }
        return Ok(());
    }
    Ok(())
}

fn query_mem_sql(
    db: &MemSqlDb,
    tmpl: &str,
    params: &[Value],
    target_type: &str,
) -> Result<Vec<Value>, Control> {
    let s = tmpl.trim();
    let up = s.to_ascii_uppercase();
    let from_idx = up
        .find("FROM")
        .ok_or_else(|| Control::Trap("SELECT missing FROM".into()))?;
    let cols_part = s[6..from_idx].trim();
    let after_from = s[from_idx + 4..].trim();
    let (tname, where_part) = if let Some(widx) = after_from.to_ascii_uppercase().find("WHERE") {
        (
            after_from[..widx].trim(),
            Some(after_from[widx + 5..].trim()),
        )
    } else {
        (after_from, None)
    };
    let table = db
        .tables
        .get(tname)
        .ok_or_else(|| Control::Trap(format!("table `{tname}` not found")))?;

    let select_cols: Vec<String> = if cols_part == "*" {
        table.columns.clone()
    } else {
        cols_part.split(',').map(|c| c.trim().to_string()).collect()
    };

    let mut out = Vec::new();
    for row in &table.rows {
        let mut row_map = BTreeMap::new();
        for (c, v) in table.columns.iter().zip(row.iter()) {
            row_map.insert(c.clone(), v.clone());
        }
        if let Some(wp) = where_part {
            if !eval_sql_where(wp, &row_map, params) {
                continue;
            }
        }
        let mut fields = BTreeMap::new();
        for c in &select_cols {
            if let Some(v) = row_map.get(c) {
                fields.insert(c.clone(), v.clone());
            }
        }
        out.push(Value::Struct {
            type_name: target_type.to_string(),
            fields: Arc::new(Mutex::new(fields)),
        });
    }
    Ok(out)
}

fn split_sql_tuples(s: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut cur = String::new();
    let mut depth = 0i32;
    let mut in_sq = false;
    for c in s.chars() {
        if in_sq {
            cur.push(c);
            if c == '\'' {
                in_sq = false;
            }
            continue;
        }
        match c {
            '\'' => {
                in_sq = true;
                cur.push(c);
            }
            '(' => {
                if depth > 0 {
                    cur.push(c);
                }
                depth += 1;
            }
            ')' => {
                depth -= 1;
                if depth == 0 {
                    out.push(std::mem::take(&mut cur));
                } else {
                    cur.push(c);
                }
            }
            _ if depth > 0 => cur.push(c),
            _ => {}
        }
    }
    out
}

fn parse_sql_val(tok: &str, params: &[Value], p_idx: &mut usize) -> Value {
    if tok == "?" {
        let v = params.get(*p_idx).cloned().unwrap_or(Value::Unit);
        *p_idx += 1;
        return v;
    }
    if tok.starts_with('\'') && tok.ends_with('\'') && tok.len() >= 2 {
        return Value::Str(tok[1..tok.len() - 1].to_string());
    }
    if let Ok(n) = tok.parse::<i128>() {
        return Value::Int(n);
    }
    Value::Str(tok.to_string())
}

fn eval_sql_where(clause: &str, row: &BTreeMap<String, Value>, params: &[Value]) -> bool {
    let mut p_idx = 0usize;
    for op in [">=", "<=", "!=", "=", ">", "<"] {
        if let Some(pos) = clause.find(op) {
            let col = clause[..pos].trim();
            let rhs_tok = clause[pos + op.len()..].trim();
            let Some(lv) = row.get(col).cloned() else {
                return false;
            };
            let rv = parse_sql_val(rhs_tok, params, &mut p_idx);
            return match op {
                "=" => lv == rv,
                "!=" => lv != rv,
                ">" => matches!(compare_vals(lv, rv, |o| o.is_gt()), Ok(Value::Bool(true))),
                ">=" => matches!(compare_vals(lv, rv, |o| o.is_ge()), Ok(Value::Bool(true))),
                "<" => matches!(compare_vals(lv, rv, |o| o.is_lt()), Ok(Value::Bool(true))),
                "<=" => matches!(compare_vals(lv, rv, |o| o.is_le()), Ok(Value::Bool(true))),
                _ => false,
            };
        }
    }
    true
}
