// tests/generics_tests.grace — User-Defined Generics with Monomorphization,
// Trait Bounds, Default Trait Methods, and `dyn Trait` Dynamic Dispatch.

use std.str
use std.fs
use std.sys

// ---------------------------------------------------------------------------
// 1. Generic Functions (explicit args, call-site inference, tuples, closures)
// ---------------------------------------------------------------------------
fn id[T](take x: T) -> T {
    x
}

fn swap[A, B](take a: A, take b: B) -> (B, A) {
    (b, a)
}

fn dup_pair[T](x: T) -> (T, T) = (x, x)

fn apply_twice[T](x: T, f: fn(T) -> T) -> T {
    f(f(x))
}

fn countdown_keep[T](n: i64, take val: T) -> T {
    if n <= 0 { return val }
    countdown_keep(n - 1, take val)
}

fn type_bytes[T]() -> i64 {
    sizeof(T)
}

copy struct Point {
    x: i64,
    y: i64,
}

impl Point {
    fn sum(self) -> i64 {
        self.x + self.y
    }
}

// ---------------------------------------------------------------------------
// 2. Generic Structs, `impl[T]`, Generic Methods, & Builtin `Vec[T]` Interop
// ---------------------------------------------------------------------------
struct Box[T] {
    val: T,
}

impl[T] Box[T] {
    fn new(take v: T) -> Self {
        Self { val: v }
    }

    fn get(self) -> T of(self) {
        self.val
    }

    fn set(mut self, take v: T) {
        self.val = v
    }

    fn map_val[U](self, f: fn(T) -> U) -> Box[U] {
        Box[U] { val: f(self.val) }
    }
}

impl Box[i64] {
    fn inc_i64(self) -> i64 {
        self.val + 1
    }
}

struct Pair[A, B] {
    first: A,
    second: B,
}

type IntPair[T] = Pair[i64, T]

impl Point {
    fn tagged[T](self, take tag: T) -> Pair[i64, T] {
        Pair { first: self.sum(), second: tag }
    }
}

impl[A, B] Pair[A, B] {
    fn flip(self) -> Pair[B, A] of(self) {
        Pair[B, A] { first: self.second, second: self.first }
    }
}

struct Stack[T] {
    items: Vec[T],
}

impl[T] Stack[T] {
    fn new() -> Stack[T] {
        Stack[T] { items: Vec[T].new() }
    }

    fn push(mut self, x: T) {
        self.items.push(x)
    }

    fn pop(mut self) -> T {
        self.items.pop()
    }

    fn len(self) -> i64 {
        self.items.len()
    }
}

// Transitive generic functions & deep unification
fn wrap[T](take x: T) -> Box[T] {
    Box[T] { val: x }
}

fn double_wrap[T](take x: T) -> Box[Box[T]] {
    wrap(wrap(take x))
}

fn unbox[T](b: Box[T]) -> T of(b) {
    b.val
}

fn first_of[A, B](p: Pair[A, B]) -> A {
    p.first
}

fn add_ten(x: i64) -> i64 {
    x + 10
}

// ---------------------------------------------------------------------------
// 3. Generic Enums & Pattern Matching + `impl[T]` on Generic Enums
// ---------------------------------------------------------------------------
enum Maybe[T] {
    Some(T),
    None,
}

impl[T] Maybe[T] {
    fn unwrap_or(self, def: T) -> T of(self, def) {
        match self {
            .Some(v) => v,
            .None => def,
        }
    }

    fn is_some(self) -> bool {
        match self {
            .Some(_) => true,
            .None => false,
        }
    }
}

enum Either[L, R] {
    Left(L),
    Right(R),
}

fn make_none_i64() -> Maybe[i64] {
    Maybe.None
}

// ---------------------------------------------------------------------------
// 4. Traits, Default Trait Methods, Trait Bounds, Conditional Generic Impls
// ---------------------------------------------------------------------------
trait Display {
    fn fmt(self) -> str

    fn bracketed(self) -> str {
        str.concat("[", str.concat(self.fmt(), "]"))
    }
}

trait Score {
    fn score(self) -> i64
}

struct Dog {
    name: str,
}

struct Cat {
    name: str,
}

struct Robot {
    id: i64,
}

impl Display for Dog {
    fn fmt(self) -> str {
        str.concat("Dog:", self.name)
    }
}

impl Score for Dog {
    fn score(self) -> i64 { 100 }
}

impl Display for Cat {
    fn fmt(self) -> str {
        str.concat("Cat:", self.name)
    }

    // Override default trait method
    fn bracketed(self) -> str {
        str.concat("<", str.concat(self.fmt(), ">"))
    }
}

impl Display for i64 {
    fn fmt(self) -> str {
        str.from_i64(self)
    }
}

impl[T: Display] Display for Box[T] {
    fn fmt(self) -> str {
        str.concat("Box(", str.concat(self.val.fmt(), ")"))
    }
}

fn show[T: Display](x: T) -> str {
    x.fmt()
}

fn show_bracketed[T: Display](x: T) -> str {
    x.bracketed()
}

fn show_where[T](x: T) -> str where T: Display {
    x.fmt()
}

fn describe_scored[T: Display + Score](x: T) -> str {
    str.concat(x.fmt(), str.concat("=", str.from_i64(x.score())))
}

// ---------------------------------------------------------------------------
// 5. `dyn Trait` Dynamic Dispatch (Multiple Types, Defaults, `mut self`, `f64`)
// ---------------------------------------------------------------------------
trait Speak {
    fn speak(self) -> str

    fn shout(self) -> str {
        str.concat(self.speak(), "!")
    }

    fn speak_times(self, n: i64) -> str {
        var sb = StringBuilder.new()
        var i: i64 = 0
        while i < n {
            if i > 0 { sb.push_str("-") }
            sb.push_str(self.speak())
            i += 1
        }
        sb.finish()
    }
}

impl Speak for Dog {
    fn speak(self) -> str {
        str.concat(self.name, ":woof")
    }
}

impl Speak for Cat {
    fn speak(self) -> str {
        str.concat(self.name, ":meow")
    }

    fn shout(self) -> str {
        str.concat(self.name, ":MEOW!!!")
    }
}

impl Speak for Robot {
    fn speak(self) -> str {
        str.concat("bot#", str.from_i64(self.id))
    }
}

impl Speak for i64 {
    fn speak(self) -> str {
        str.concat("num:", str.from_i64(self))
    }
}

impl Speak for f64 {
    fn speak(self) -> str {
        if self > 2.0 { "big_f64" } else { "small_f64" }
    }
}

impl Speak for str {
    fn speak(self) -> str {
        str.concat("str:", self)
    }
}

impl[T: Speak] Speak for Box[T] {
    fn speak(self) -> str {
        str.concat("boxed:", self.val.speak())
    }
}

fn greet(s: dyn Speak) -> str {
    s.speak()
}

fn greet_loud(s: dyn Speak) -> str {
    s.shout()
}

fn pick_speaker(which: i64) -> dyn Speak {
    if which == 0 {
        return Dog { name: "Rex" }
    }
    if which == 1 {
        return Cat { name: "Mimi" }
    }
    Robot { id: 7 }
}

struct SpeakerHolder {
    speaker: dyn Speak,
}

trait Shape {
    fn area(self) -> f64
}

struct Rect {
    w: f64,
    h: f64,
}

struct Circle {
    r: f64,
}

impl Shape for Rect {
    fn area(self) -> f64 {
        self.w * self.h
    }
}

impl Shape for Circle {
    fn area(self) -> f64 {
        3.0 * self.r * self.r
    }
}

fn total_area(a: dyn Shape, b: dyn Shape) -> f64 {
    a.area() + b.area()
}

trait Counter {
    fn inc(mut self, delta: i64) -> i64
    fn value(self) -> i64
}

struct SimpleCounter {
    n: i64,
}

struct DoubleCounter {
    n: i64,
}

impl Counter for SimpleCounter {
    fn inc(mut self, delta: i64) -> i64 {
        self.n += delta
        self.n
    }
    fn value(self) -> i64 { self.n }
}

impl Counter for DoubleCounter {
    fn inc(mut self, delta: i64) -> i64 {
        self.n += delta * 2
        self.n
    }
    fn value(self) -> i64 { self.n }
}

fn bump_counter(mut c: dyn Counter, d: i64) -> i64 {
    c.inc(d)
}

// ===========================================================================
// Tests
// ===========================================================================
test "generic functions: explicit args, call-site inference, tuples, recursion, sizeof" {
    // Explicit type args
    assert id[i64](42) == 42
    assert id[f64](3.5) == 3.5
    assert str.eq(id[str]("explicit"), "explicit")

    // Call-site type inference across i64, f64, bool, str, struct
    assert id(99) == 99
    assert id(2.25) == 2.25
    assert id(true) == true
    assert str.eq(id("inferred"), "inferred")
    let p = Point { x: 10, y: 32 }
    let p2 = id(p)
    assert p2.sum() == 42

    // Multi-param generic tuple swap (explicit & inferred, including struct in tuple!)
    let (s, n) = swap(7, "seven")
    assert str.eq(s, "seven")
    assert n == 7

    let (f, b) = swap[bool, f64](true, 1.5)
    assert f == 1.5
    assert b == true

    let (k, pt) = swap(Point { x: 3, y: 4 }, 100)
    assert k == 100
    assert pt.sum() == 7

    // Expression-body generic function
    let (d1, d2) = dup_pair(13)
    assert d1 == 13 && d2 == 13

    // Higher-order generic function with closure & named fn
    assert apply_twice(5, |x| x * 2) == 20
    assert apply_twice(5, add_ten) == 25
    assert apply_twice(1.5, |x| x + 0.5) == 2.5

    // Recursive generic function
    assert countdown_keep(5, 777) == 777
    assert str.eq(countdown_keep(3, "ok"), "ok")

    // sizeof(T)
    assert type_bytes[i64]() == 8
    assert type_bytes[u8]() == 1
    assert type_bytes[Point]() == 16
}

test "generic structs, impl[T], generic methods, nested generics, and Vec[T] interop" {
    // Explicit & inferred struct literals
    var bi = Box[i64] { val: 42 }
    assert bi.get() == 42
    bi.set(100)
    assert bi.get() == 100

    let bs = Box { val: "hello" }
    assert str.eq(bs.get(), "hello")

    let bf = Box.new(2.5)
    assert bf.get() == 2.5

    let bn = Box[i64].new(21)
    assert bn.get() == 21

    // Generic method `map_val[U]` with both inferred & explicit type args + named fn
    let doubled = bn.map_val(|x| x * 2)
    assert doubled.get() == 42

    let as_str = doubled.map_val[str](|x| str.from_i64(x))
    assert str.eq(as_str.get(), "42")

    let added = bn.map_val(add_ten)
    assert added.get() == 31
    assert bn.inc_i64() == 22

    // Chained generic method calls & generic method on non-generic struct
    let chained = Box.new(5).map_val(|x| x * 3).map_val(|x| str.from_i64(x)).get()
    assert str.eq(chained, "15")
    let tp = Point { x: 4, y: 6 }.tagged("pts")
    assert tp.first == 10 && str.eq(tp.second, "pts")

    // Generic type alias
    let ip: IntPair[str] = Pair { first: 8, second: "eight" }
    assert ip.first == 8 && str.eq(ip.second, "eight")

    // Pair[A, B] & flip
    let pr = Pair[i64, str] { first: 1, second: "one" }
    assert pr.first == 1 && str.eq(pr.second, "one")
    let fl = pr.flip()
    assert str.eq(fl.first, "one") && fl.second == 1

    let pr_inf = Pair { first: 3.5, second: true }
    assert pr_inf.first == 3.5 && pr_inf.second == true

    // Nested & transitive monomorphization: Box[Pair[i64, str]], double_wrap, unbox
    let nested = Box[Pair[i64, str]] { val: Pair[i64, str] { first: 9, second: "nine" } }
    assert nested.get().first == 9
    assert str.eq(nested.get().second, "nine")
    assert first_of(unbox(nested)) == 9

    let dw = double_wrap(123)
    assert dw.get().get() == 123
    assert unbox(unbox(dw)) == 123

    // User generic struct wrapping builtin Vec[T] (must NOT hijack Vec[T]!)
    var stk = Stack[i64].new()
    stk.push(10)
    stk.push(20)
    stk.push(30)
    assert stk.len() == 3
    assert stk.pop() == 30
    assert stk.pop() == 20
    assert stk.len() == 1

    var fstk = Stack[f64].new()
    fstk.push(1.25)
    fstk.push(2.75)
    assert fstk.pop() == 2.75
    assert fstk.pop() == 1.25

    // Builtin Vec[Box[i64]] flat struct vector works seamlessly with monomorphized structs!
    var boxes = Vec[Box[i64]].new()
    boxes.push(Box[i64] { val: 7 })
    boxes.push(Box[i64] { val: 8 })
    assert boxes[0].get() + boxes[1].get() == 15
}

test "generic enums, match across multiple concrete types, nested enums, and impl[T]" {
    // Multiple distinct monomorphizations in the same scope (no variant collision!)
    let mi = Maybe[i64].Some(10)
    let mn = Maybe[i64].None
    let mf = Maybe[f64].Some(3.5)
    let ms = Maybe[str].Some("grace")
    let mp = Maybe[Point].Some(Point { x: 11, y: 31 })

    let vi = match mi {
        .Some(v) => v + 5,
        .None => -1,
    }
    assert vi == 15

    let vn = match mn {
        Maybe[i64].Some(v) => v,
        Maybe[i64].None => 999,
    }
    assert vn == 999

    let vf = match mf {
        .Some(v) => v * 2.0,
        .None => 0.0,
    }
    assert vf == 7.0

    let vs = match ms {
        .Some(v) => str.concat(v, "!"),
        .None => "none",
    }
    assert str.eq(vs, "grace!")

    let vp = match mp {
        .Some(pt) => pt.sum(),
        .None => 0,
    }
    assert vp == 42

    // Inferred enum constructors & expected-type `Maybe.None`
    let m_inf = Maybe.Some(55)
    assert m_inf.is_some()
    assert m_inf.unwrap_or(0) == 55

    let m_empty = make_none_i64()
    assert !m_empty.is_some()
    assert m_empty.unwrap_or(77) == 77

    let m_short: Maybe[str] = .None
    assert str.eq(m_short.unwrap_or("fallback"), "fallback")

    // Multi-parameter generic enum `Either[L, R]`
    let e1 = Either[i64, str].Left(42)
    let e2 = Either[i64, str].Right("err")
    let r1 = match e1 {
        .Left(x) => x,
        .Right(_) => -1,
    }
    let r2 = match e2 {
        .Left(_) => "num",
        .Right(s) => s,
    }
    assert r1 == 42
    assert str.eq(r2, "err")

    // Nested generic enum `Maybe[Maybe[i64]]` & `is` pattern binding
    let mm = Maybe[Maybe[i64]].Some(Maybe[i64].Some(88))
    let inner_v = match mm {
        .Some(inner) => match inner {
            .Some(x) => x,
            .None => -1,
        },
        .None => -2,
    }
    assert inner_v == 88

    var is_got: i64 = 0
    if mi is .Some(v) { is_got = v }
    assert is_got == 10
}

test "trait bounds, default trait methods, overrides, primitive impls, and conditional generic impls" {
    let d = Dog { name: "Rex" }
    let c = Cat { name: "Whiskers" }

    // Direct & generic trait-bounded calls
    assert str.eq(show(d), "Dog:Rex")
    assert str.eq(show(c), "Cat:Whiskers")
    assert str.eq(show(42), "42")
    assert str.eq(show_where(d), "Dog:Rex")

    // Default trait method inherited by Dog & i64, overridden by Cat
    assert str.eq(d.bracketed(), "[Dog:Rex]")
    assert str.eq(c.bracketed(), "<Cat:Whiskers>")
    assert str.eq(show_bracketed(d), "[Dog:Rex]")
    assert str.eq(show_bracketed(c), "<Cat:Whiskers>")
    assert str.eq(show_bracketed(7), "[7]")

    // Multiple trait bounds `T: Display + Score`
    assert str.eq(describe_scored(d), "Dog:Rex=100")

    // Conditional generic impl `impl[T: Display] Display for Box[T]`
    let bd = Box[Dog] { val: Dog { name: "Bolt" } }
    assert str.eq(show(bd), "Box(Dog:Bolt)")
    assert str.eq(show_bracketed(bd), "[Box(Dog:Bolt)]")
}

test "dyn Trait dynamic dispatch: explicit cast, implicit coercion, defaults, Vec[dyn], mut self, f64" {
    let d = Dog { name: "Rex" }
    let c = Cat { name: "Mimi" }
    let r = Robot { id: 42 }

    // Explicit `as dyn Speak`
    let sd = d as dyn Speak
    let sc = c as dyn Speak
    assert str.eq(greet(sd), "Rex:woof")
    assert str.eq(greet(sc), "Mimi:meow")

    // Implicit coercion in function arguments
    assert str.eq(greet(d), "Rex:woof")
    assert str.eq(greet(c), "Mimi:meow")
    assert str.eq(greet(r), "bot#42")

    // Default & overridden trait methods via `dyn Speak`
    assert str.eq(greet_loud(d), "Rex:woof!")
    assert str.eq(greet_loud(c), "Mimi:MEOW!!!")
    assert str.eq(greet_loud(r), "bot#42!")
    assert str.eq(sd.speak_times(3), "Rex:woof-Rex:woof-Rex:woof")

    // Generic impl implementing trait & primitives (`i64`, `f64`, `str`) coerced to `dyn Speak`!
    let bd = Box[Dog] { val: Dog { name: "Max" } }
    assert str.eq(greet(bd), "boxed:Max:woof")
    assert str.eq(greet(99), "num:99")
    assert str.eq(greet_loud(3.5), "big_f64!")
    assert str.eq(greet_loud(1.5), "small_f64!")
    assert str.eq(greet("hi"), "str:hi")

    // `if` expression coerced to `dyn Speak`
    let choose_dog = true
    let picked: dyn Speak = if choose_dog { d } else { c }
    assert str.eq(picked.speak(), "Rex:woof")

    // Returning `dyn Speak` from function & reassigning `var: dyn Speak`
    var cur: dyn Speak = pick_speaker(0)
    assert str.eq(cur.speak(), "Rex:woof")
    cur = pick_speaker(1)
    assert str.eq(cur.speak(), "Mimi:meow")
    cur = pick_speaker(2)
    assert str.eq(cur.speak(), "bot#7")

    // Struct holding `dyn Speak` and generic `Box[dyn Speak]`
    let h = SpeakerHolder { speaker: c }
    assert str.eq(h.speaker.speak(), "Mimi:meow")
    let bdyn = Box[dyn Speak] { val: r }
    assert str.eq(bdyn.get().speak(), "bot#42")

    // Heterogeneous `Vec[dyn Speak]`!
    var zoo: Vec[dyn Speak] = Vec[dyn Speak].new()
    zoo.push(d)
    zoo.push(c)
    zoo.push(r)
    assert str.eq(zoo[0].speak(), "Rex:woof")
    assert str.eq(zoo[1].shout(), "Mimi:MEOW!!!")
    assert str.eq(zoo[2].speak(), "bot#42")

    // `dyn Shape` returning `f64`
    let rect = Rect { w: 4.0, h: 5.0 }
    let circ = Circle { r: 2.0 }
    assert total_area(rect, circ) == 32.0

    // `mut self` through `dyn Counter` mutates the underlying concrete struct!
    var scnt = SimpleCounter { n: 10 }
    var dcnt = DoubleCounter { n: 10 }
    assert bump_counter(mut scnt, 5) == 15
    assert scnt.value() == 15
    assert bump_counter(mut dcnt, 5) == 20
    assert dcnt.value() == 20
}

fn check_must_fail(grace_bin: str, tag: str, src: str, expected_code: str) -> bool with fs.Read + fs.Write {
    let fpath = fs.path_join(sys.temp_dir(), str.concat("grace_gen_neg_", str.concat(tag, ".grace")))
    let _ = fs.write_text(fpath, src)
    var argv = StrVec.with_capacity(3)
    argv.push(grace_bin)
    argv.push("check")
    argv.push(fpath)
    let rc = sys.exec_capture(argv)
    let err = sys.last_stderr()
    let _ = fs.remove(fpath)
    rc != 0 && str.contains(err, expected_code)
}

test "negative diagnostics: trait bounds, dyn coercion, and recursion depth guard" {
    let gbin = sys.env("GRACE_TEST_BIN")
    if str.len(gbin) == 0 { return }

    // Unsatisfied trait bound on generic fn
    assert check_must_fail(
        gbin, "tb_fn",
        "trait Display { fn fmt(self) -> str }\nstruct Rock { w: i64 }\nfn show[T: Display](x: T) -> str { x.fmt() }\nfn main() -> i64 { let r = Rock { w: 1 }; let _ = show(r); 0 }",
        "trait_bound"
    )

    // Unsatisfied conditional generic impl bound (`Box[Rock]` does not satisfy `Display`)
    assert check_must_fail(
        gbin, "tb_cond",
        "trait Display { fn fmt(self) -> str }\nstruct Box[T] { val: T }\nimpl[T: Display] Display for Box[T] { fn fmt(self) -> str { self.val.fmt() } }\nstruct Rock { w: i64 }\nfn show[T: Display](x: T) -> str { x.fmt() }\nfn main() -> i64 { let b = Box[Rock] { val: Rock { w: 1 } }; let _ = show(b); 0 }",
        "trait_bound"
    )

    // Unsatisfied trait bound on `as dyn Trait`
    assert check_must_fail(
        gbin, "tb_dyn_cast",
        "trait Speak { fn speak(self) -> str }\nstruct Rock { w: i64 }\nfn main() -> i64 { let r = Rock { w: 1 }; let _ = r as dyn Speak; 0 }",
        "trait_bound"
    )

    // Unsatisfied trait bound on implicit `dyn Trait` coercion
    assert check_must_fail(
        gbin, "tb_dyn_impl",
        "trait Speak { fn speak(self) -> str }\nstruct Rock { w: i64 }\nfn greet(s: dyn Speak) -> str { s.speak() }\nfn main() -> i64 { let r = Rock { w: 1 }; let _ = greet(r); 0 }",
        "trait_bound"
    )

    // Unbounded polymorphic recursion guard
    assert check_must_fail(
        gbin, "rec_limit",
        "struct Box[T] { val: T }\nfn inf[T](x: T) -> i64 { inf(Box[T] { val: x }) }\nfn main() -> i64 { inf(1) }",
        "mono_recursion_limit"
    )
}
