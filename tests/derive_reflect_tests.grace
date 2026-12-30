// tests/derive_reflect_tests.grace — End-to-End Tests for `@derive(...)` Codegen
// (`Eq`, `Clone`, `Debug`, `Default`, `Json`) and `comptime for` Struct-Field Reflection.

use std.str
use std.fs
use std.sys

// ---------------------------------------------------------------------------
// Derived Structs (Primitives, Strings, Nested, Forward-Ref, Containers, Empty)
// ---------------------------------------------------------------------------

@derive(Eq, Clone, Debug, Default, Json)
struct Point {
    x: i64,
    y: i64,
}

@derive(Json, Default, Debug, Clone, Eq)
struct User {
    pub name: str,
    age: i64,
    score: f64,
    active: bool,
}

@derive(Eq, Clone, Debug, Default, Json)
struct NarrowRec {
    tag: u8,
    count: i32,
    ratio: f32,
    label: str,
}

@derive(Eq, Clone, Debug, Default, Json)
struct ContainerRec {
    tags: StrVec,
    raw: Bytes,
}

@derive(Eq, Clone, Debug, Default, Json)
struct Outer {
    title: str,
    origin: Point,
    meta: ForwardMeta,
    enabled: bool,
}

// Forward-referenced struct defined AFTER Outer
@derive(Eq, Clone, Debug, Default, Json)
struct ForwardMeta {
    version: i64,
    note: str,
}

@derive(Eq, Clone)
@derive(Debug, Default, Json)
struct MultiAttr {
    id: i64,
    vals: Vec[i64],
}

@derive(Eq, Clone, Debug, Default, Json)
struct Empty {}

@derive(Debug)
struct CustomToStr {
    v: i64,
}

impl CustomToStr {
    pub fn to_str(self) -> str {
        str.concat("custom:", str.from_i64(self.v))
    }
}

// ---------------------------------------------------------------------------
// Derived Enums (Unit, Tuple Payloads, Struct Payloads, Named Variants)
// ---------------------------------------------------------------------------

@derive(Eq, Clone, Debug, Default, Json)
enum Color {
    Red,
    Green,
    Blue,
}

@derive(Eq, Clone, Debug, Default, Json)
enum Shape {
    Point,
    Circle(f64),
    Rect(f64, f64),
}

@derive(Eq, Clone, Debug, Default, Json)
enum Msg {
    Ping,
    Text(str),
    At(Point),
    Pair(i64, bool),
}

@derive(Eq, Clone, Debug, Default, Json)
enum Event {
    Idle,
    Move { x: i64, y: i64 },
}

@derive(Eq, Clone, Debug, Default, Json)
struct Widget {
    color: Color,
    shape: Shape,
    name: str,
}

fn describe_shape(s: Shape) -> str {
    s.debug()
}

fn same_color(a: Color, b: Color) -> bool {
    a.eq(b)
}

// ---------------------------------------------------------------------------
// Structs & Helpers for `comptime for` Struct-Field Reflection
// ---------------------------------------------------------------------------

struct Vec3 {
    pub x: i64,
    pub y: i64,
    z: i64,
}

impl Vec3 {
    pub fn sum_reflect(self) -> i64 {
        var total: i64 = 0
        comptime for field in Vec3.fields {
            total += self.(field)
        }
        total
    }
}

fn format_user_reflect(u: User) -> str {
    var sb = StringBuilder.with_capacity(64)
    comptime for i, field in Type.fields(User) {
        comptime if i > 0 {
            sb.push_str(", ")
        }
        sb.push_str(comptime "${field.name}:")
        comptime if field.type_name == "str" {
            sb.push_str(u.(field))
        } else if field.type_name == "i64" {
            sb.push_i64(u.(field))
        } else if field.type_name == "f64" {
            sb.push_f64(u.(field))
        } else if field.type_name == "bool" {
            if u.(field) { sb.push_str("true") } else { sb.push_str("false") }
        }
    }
    sb.finish()
}

// ---------------------------------------------------------------------------
// Tests: `@derive(...)` on Structs
// ---------------------------------------------------------------------------

test "derive(Eq, Clone, Debug, Default, Json) on flat structs" {
    let p1 = Point { x: 1, y: 2 }
    let p2 = Point { x: 1, y: 2 }
    let p3 = Point { x: 1, y: 9 }

    assert p1.eq(p2)
    assert !p1.eq(p3)

    let p_clone = p1.clone()
    assert p_clone.eq(p1)
    assert p_clone.x == 1 && p_clone.y == 2

    assert p1.debug() == "Point { x: 1, y: 2 }"
    assert p1.to_str() == "Point { x: 1, y: 2 }"

    let p_def = Point.default()
    assert p_def.x == 0 && p_def.y == 0
    assert p_def.eq(Point { x: 0, y: 0 })

    let p_json = p1.to_json()
    assert p_json == "{\"x\":1,\"y\":2}"
    let p_rt = Point.from_json(p_json)
    assert p_rt.eq(p1)

    // Struct with int, float, bool, str (including JSON-escaped chars!)
    let u = User {
        name: "alice \"wonder\"\nline2\\end",
        age: 30,
        score: 9.5,
        active: true,
    }
    let u_clone = u.clone()
    assert u_clone.eq(u)
    assert !u.eq(User { name: "bob", age: 30, score: 9.5, active: true })
    assert !u.eq(User { name: u.name, age: 31, score: 9.5, active: true })
    assert !u.eq(User { name: u.name, age: 30, score: 8.5, active: true })
    assert !u.eq(User { name: u.name, age: 30, score: 9.5, active: false })

    let u_simple = User { name: "alice", age: 30, score: 9.5, active: true }
    assert u_simple.debug() == "User { name: \"alice\", age: 30, score: 9.5, active: true }"
    assert u_simple.to_json() == "{\"name\":\"alice\",\"age\":30,\"score\":9.5,\"active\":true}"

    let u_def = User.default()
    assert u_def.name == "" && u_def.age == 0 && u_def.score == 0.0 && !u_def.active

    // JSON round-trip with escapes
    let u_json = u.to_json()
    let u_rt = User.from_json(u_json)
    assert u_rt.eq(u)
    assert u_rt.name == "alice \"wonder\"\nline2\\end"
    assert u_rt.age == 30 && u_rt.score == 9.5 && u_rt.active

    // Narrow int & f32 fields (u8, i32, f32)
    let nr = NarrowRec { tag: 7, count: -42, ratio: 1.5, label: "ok" }
    assert nr.debug() == "NarrowRec { tag: 7, count: -42, ratio: 1.5, label: \"ok\" }"
    let nr_rt = NarrowRec.from_json(nr.to_json())
    assert nr_rt.eq(nr)
    assert NarrowRec.default().eq(NarrowRec { tag: 0, count: 0, ratio: 0.0, label: "" })

    // Container fields (StrVec + Bytes)
    var cr = ContainerRec.default()
    assert cr.tags.len() == 0 && cr.raw.len() == 0
    cr.tags.push("alpha")
    cr.tags.push("beta")
    let cr_json = cr.to_json()
    assert str.contains(cr_json, "\"tags\":[\"alpha\",\"beta\"]")
    let cr_rt = ContainerRec.from_json(cr_json)
    assert cr_rt.tags.len() == 2 && cr_rt.tags.get(0) == "alpha" && cr_rt.tags.get(1) == "beta"
    assert cr.debug() == "ContainerRec { tags: [len=2], raw: [len=0] }"

    // Empty struct
    let e = Empty.default()
    assert e.eq(Empty {})
    assert e.clone().eq(e)
    assert e.debug() == "Empty {}"
    assert e.to_json() == "{}"
    assert Empty.from_json("{}").eq(e)
}

test "derive(Debug) preserves manually defined to_str" {
    let c = CustomToStr { v: 42 }
    assert c.debug() == "CustomToStr { v: 42 }"
    assert c.to_str() == "custom:42"
}

test "derive(Eq, Clone, Debug, Default, Json) on nested & forward-referenced structs" {
    let o = Outer {
        title: "box",
        origin: Point { x: 3, y: 4 },
        meta: ForwardMeta { version: 2, note: "alpha" },
        enabled: true,
    }
    let o2 = o.clone()
    assert o.eq(o2)
    assert !o.eq(Outer {
        title: "box",
        origin: Point { x: 3, y: 99 },
        meta: ForwardMeta { version: 2, note: "alpha" },
        enabled: true,
    })
    assert !o.eq(Outer {
        title: "box",
        origin: Point { x: 3, y: 4 },
        meta: ForwardMeta { version: 2, note: "beta" },
        enabled: true,
    })

    assert o.debug() == "Outer { title: \"box\", origin: Point { x: 3, y: 4 }, meta: ForwardMeta { version: 2, note: \"alpha\" }, enabled: true }"

    let o_def = Outer.default()
    assert o_def.title == "" && o_def.origin.eq(Point { x: 0, y: 0 }) && o_def.meta.version == 0 && o_def.meta.note == "" && !o_def.enabled

    let o_json = o.to_json()
    assert o_json == "{\"title\":\"box\",\"origin\":{\"x\":3,\"y\":4},\"meta\":{\"version\":2,\"note\":\"alpha\"},\"enabled\":true}"
    let o_rt = Outer.from_json(o_json)
    assert o_rt.eq(o)
    assert o_rt.origin.x == 3 && o_rt.origin.y == 4
    assert o_rt.meta.version == 2 && o_rt.meta.note == "alpha"

    // Multiple @derive attributes + Vec[i64] field
    var m = MultiAttr.default()
    assert m.id == 0 && m.vals.len() == 0
    m.id = 7
    m.vals.push(10)
    m.vals.push(20)
    m.vals.push(30)
    let m_json = m.to_json()
    assert m_json == "{\"id\":7,\"vals\":[10,20,30]}"
    let m_rt = MultiAttr.from_json(m_json)
    assert m_rt.id == 7 && m_rt.vals.len() == 3
    assert m_rt.vals[0] == 10 && m_rt.vals[1] == 20 && m_rt.vals[2] == 30
}

// ---------------------------------------------------------------------------
// Tests: `@derive(...)` on Enums (Unit, Payload, Nested Structs, Named)
// ---------------------------------------------------------------------------

test "derive(Eq, Clone, Debug, Default, Json) on unit and payload enums" {
    let c1 = Color.Red
    let c2 = Color.Green
    let c3 = Color.Blue

    assert c1.eq(Color.Red)
    assert !c1.eq(c2)
    assert same_color(c2, Color.Green)
    assert !same_color(c2, c3)
    assert Color.eq(c1, Color.Red)

    assert c1.debug() == "Color.Red"
    assert c2.to_str() == "Color.Green"
    assert Color.Blue.debug() == "Color.Blue"

    let c_def = Color.default()
    assert c_def.eq(Color.Red)
    assert c2.clone().eq(Color.Green)

    assert c2.to_json() == "\"Green\""
    assert Color.from_json(c2.to_json()).eq(Color.Green)
    assert Color.from_json(c3.to_json()).eq(Color.Blue)

    // Payload enum: unit + 1-arg float + 2-arg float
    let s0 = Shape.Point
    let s1 = Shape.Circle(3.5)
    let s2 = Shape.Rect(2.5, 4.5)

    assert s0.debug() == "Shape.Point"
    assert s1.debug() == "Shape.Circle(3.5)"
    assert s2.debug() == "Shape.Rect(2.5, 4.5)"
    assert describe_shape(s1) == "Shape.Circle(3.5)"
    assert Shape.Circle(3.5).debug() == "Shape.Circle(3.5)"

    assert s0.eq(Shape.Point)
    assert s1.eq(Shape.Circle(3.5))
    assert !s1.eq(Shape.Circle(4.5))
    assert !s1.eq(s0)
    assert s2.eq(Shape.Rect(2.5, 4.5))
    assert !s2.eq(Shape.Rect(2.5, 9.5))

    assert s1.clone().eq(s1)
    assert s2.clone().eq(s2)
    assert Shape.default().eq(Shape.Point)

    // JSON round-trip on payload enum
    assert Shape.from_json(s0.to_json()).eq(s0)
    assert Shape.from_json(s1.to_json()).eq(s1)
    assert Shape.from_json(s2.to_json()).eq(s2)

    // Payload enum with str, nested struct, and (i64, bool)
    let m0 = Msg.Ping
    let m1 = Msg.Text("hello")
    let m2 = Msg.At(Point { x: 5, y: 6 })
    let m3 = Msg.Pair(99, true)

    assert m0.debug() == "Msg.Ping"
    assert m1.debug() == "Msg.Text(\"hello\")"
    assert m2.debug() == "Msg.At(Point { x: 5, y: 6 })"
    assert m3.debug() == "Msg.Pair(99, true)"

    assert m1.eq(Msg.Text("hello"))
    assert !m1.eq(Msg.Text("world"))
    assert m2.eq(Msg.At(Point { x: 5, y: 6 }))
    assert !m2.eq(Msg.At(Point { x: 5, y: 7 }))
    assert m3.eq(Msg.Pair(99, true))
    assert !m3.eq(Msg.Pair(99, false))
    assert m2.clone().eq(m2)

    assert Msg.from_json(m0.to_json()).eq(m0)
    assert Msg.from_json(m1.to_json()).eq(m1)
    assert Msg.from_json(m2.to_json()).eq(m2)
    assert Msg.from_json(m3.to_json()).eq(m3)

    // Named-field enum variant
    let ev = Event.Move(12, 34)
    assert ev.debug() == "Event.Move { x: 12, y: 34 }"
    assert ev.eq(Event.Move(12, 34))
    assert !ev.eq(Event.Move(12, 99))
    assert Event.from_json(ev.to_json()).eq(ev)

    // Struct containing derived enum fields
    let w = Widget { color: Color.Blue, shape: Shape.Circle(3.5), name: "badge" }
    assert w.debug() == "Widget { color: Color.Blue, shape: Shape.Circle(3.5), name: \"badge\" }"
    assert w.clone().eq(w)
    assert !w.eq(Widget { color: Color.Red, shape: Shape.Circle(3.5), name: "badge" })
    assert w.color.debug() == "Color.Blue"
    assert w.shape.eq(Shape.Circle(3.5))
    let w_rt = Widget.from_json(w.to_json())
    assert w_rt.eq(w)
}

// ---------------------------------------------------------------------------
// Tests: `comptime for` Struct-Field Reflection
// ---------------------------------------------------------------------------

test "comptime for field in T.fields with field.name, field.type_name, field.ty, and val.(field)" {
    let p = Point { x: 10, y: 25 }
    var names = StrVec.new()
    var types = StrVec.new()
    var tys = StrVec.new()
    var sum: i64 = 0

    comptime for field in Point.fields {
        names.push(field.name)
        types.push(field.type_name)
        tys.push(field.ty)
        sum += p.(field)
    }

    assert Point.fields.len() == 2
    assert names.len() == 2
    assert names.get(0) == "x" && names.get(1) == "y"
    assert types.get(0) == "i64" && types.get(1) == "i64"
    assert tys.get(0) == "i64" && tys.get(1) == "i64"
    assert sum == 35

    // Dynamic access via `val.(field.name)` + in-place mutation + `field.is_pub` + `field.index`
    var v = Vec3 { x: 1, y: 2, z: 3 }
    var pub_count: i64 = 0
    var idx_sum: i64 = 0
    comptime for field in Vec3.fields {
        v.(field.name) += 10
        idx_sum += field.index
        if field.is_pub { pub_count += 1 }
    }
    assert v.x == 11 && v.y == 12 && v.z == 13
    assert pub_count == 2
    assert idx_sum == 3
    assert v.sum_reflect() == 36
}

test "comptime for i, field in Type.fields(T) with comptime if branch pruning" {
    let u = User { name: "grace", age: 4, score: 99.5, active: true }
    let formatted = format_user_reflect(u)
    assert formatted == "name:grace, age:4, score:99.5, active:true"

    // Verify field type_name metadata across heterogeneous types
    var sig = StringBuilder.new()
    comptime for i, f in Type.fields(User) {
        comptime if i > 0 { sig.push_str("|") }
        sig.push_str(comptime "${f.name}:${f.type_name}")
    }
    assert sig.finish() == "name:str|age:i64|score:f64|active:bool"
}

// ---------------------------------------------------------------------------
// Tests: Diagnostics (`unknown_derive`, `invalid_derive`, `comptime_reflect_error`)
//        and Zero-Import `@derive(Eq, Clone, Debug, Default, Json)` Compilation
// ---------------------------------------------------------------------------

fn find_compiler_bin() -> str with fs.Read {
    let env_bin = sys.env("GRACE_TEST_BIN")
    if str.len(env_bin) > 0 && fs.is_file(env_bin) { return env_bin }
    if fs.is_file("./build/grace") { return "./build/grace" }
    ""
}

fn check_must_fail_diag(gbin: str, tag: str, src: str, expected_code: str) -> bool with fs.Read + fs.Write {
    let fpath = fs.path_join(sys.temp_dir(), str.concat("grace_drv_", str.concat(tag, ".grace")))
    let _ = fs.write_text(fpath, src)
    defer { let _ = fs.remove(fpath) }
    var argv = StrVec.with_capacity(3)
    argv.push(gbin)
    argv.push("check")
    argv.push(fpath)
    let rc = sys.exec_capture(argv)
    let err = sys.last_stderr()
    rc != 0 && str.contains(err, expected_code)
}

test "derive and comptime reflection error diagnostics + zero-import standalone Json derive" {
    let gbin = find_compiler_bin()
    if str.len(gbin) == 0 { return }

    // 1. Unknown derive trait emits `error[unknown_derive]`
    assert check_must_fail_diag(
        gbin,
        "unknown_derive",
        "@derive(Eq, BogusTrait)\nstruct Bad { x: i64 }\nfn main() -> i64 { 0 }\n",
        "unknown_derive"
    )

    // 2. `@derive(...)` on non-struct/enum emits `error[invalid_derive]`
    assert check_must_fail_diag(
        gbin,
        "invalid_derive",
        "@derive(Eq)\nfn nope() -> i64 { 0 }\nfn main() -> i64 { 0 }\n",
        "invalid_derive"
    )

    // 3. `comptime for` on non-struct emits `error[comptime_reflect_error]`
    assert check_must_fail_diag(
        gbin,
        "reflect_enum",
        "enum E { A, B }\nfn main() -> i64 { comptime for f in E.fields { let _ = f.name }; 0 }\n",
        "comptime_reflect_error"
    )

    // 4. Standalone program with NO `use std.str` and NO `use std.json` still compiles & runs `@derive(Eq, Clone, Debug, Default, Json)`!
    let ok_path = fs.path_join(sys.temp_dir(), "grace_drv_zero_imports.grace")
    let ok_src = "@derive(Eq, Clone, Debug, Default, Json)\n" +
        "struct Item { id: i64, name: str, price: f64, ok: bool }\n" +
        "fn main() -> i64 {\n" +
        "    let a = Item { id: 1, name: \"pen\", price: 2.5, ok: true }\n" +
        "    let j = a.to_json()\n" +
        "    let b = Item.from_json(j)\n" +
        "    assert a.eq(b)\n" +
        "    assert a.clone().eq(b)\n" +
        "    assert a.debug() == \"Item { id: 1, name: \\\"pen\\\", price: 2.5, ok: true }\"\n" +
        "    assert Item.default().eq(Item { id: 0, name: \"\", price: 0.0, ok: false })\n" +
        "    0\n" +
        "}\n"
    let _ = fs.write_text(ok_path, ok_src)
    defer { let _ = fs.remove(ok_path) }
    var argv = StrVec.with_capacity(3)
    argv.push(gbin)
    argv.push("run")
    argv.push(ok_path)
    let rc = sys.exec_capture(argv)
    assert rc == 0

    // 5. Multi-module `@derive(...)` + `comptime for` across imported modules
    let mdir = fs.make_temp_dir("grace-drv-mod-")
    assert str.len(mdir) > 0
    defer { let _ = fs.remove_all(mdir) }
    let mod_path = fs.path_join(mdir, "models.grace")
    let app_path = fs.path_join(mdir, "app.grace")
    let mod_src = "@derive(Eq, Clone, Debug, Default, Json)\n" +
        "pub struct Model { pub id: i64, pub label: str }\n" +
        "@derive(Eq, Debug, Json)\n" +
        "pub enum Status { Idle, Active(i64) }\n"
    let app_src = "use models\n" +
        "use models.{Model, Status}\n" +
        "fn main() -> i64 {\n" +
        "    let m = Model { id: 7, label: \"hi\" }\n" +
        "    assert m.debug() == \"Model { id: 7, label: \\\"hi\\\" }\"\n" +
        "    assert Model.from_json(m.to_json()).eq(m)\n" +
        "    let s = Status.Active(42)\n" +
        "    assert s.debug() == \"Status.Active(42)\"\n" +
        "    assert s.eq(Status.Active(42))\n" +
        "    assert Status.from_json(s.to_json()).eq(s)\n" +
        "    assert Status.Idle.debug() == \"Status.Idle\"\n" +
        "    assert models.Model.default().eq(Model { id: 0, label: \"\" })\n" +
        "    var cnt: i64 = 0\n" +
        "    comptime for f in Model.fields { cnt += 1 }\n" +
        "    assert cnt == 2\n" +
        "    var cnt2: i64 = 0\n" +
        "    comptime for f in models.Model.fields { cnt2 += 1 }\n" +
        "    assert cnt2 == 2\n" +
        "    0\n" +
        "}\n"
    assert fs.write_text(mod_path, mod_src)
    assert fs.write_text(app_path, app_src)
    var margv = StrVec.with_capacity(3)
    margv.push(gbin)
    margv.push("run")
    margv.push(app_path)
    let mrc = sys.exec_capture(margv)
    assert mrc == 0
}
