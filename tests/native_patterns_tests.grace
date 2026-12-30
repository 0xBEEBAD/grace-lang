// Pattern matching and error handling shared by the bootstrap and native backends.
use std.str

const ACCEPTED: i64 = 202
const VERB: str = "HEAD"
static mut probes: i64 = 0

fn probe() -> i64 {
    probes += 1
    probes
}

enum Item {
    Empty,
    Value(i64),
}

enum Token {
    End,
    Pair(i64, i64),
    Single(i64),
}

fn score(t: Token) -> i64 {
    match t {
        .Pair(a, b) if a < b => b - a,
        .Pair(a, b) => a + b,
        Token.Single(x) => x,
        .End => -1,
    }
}

fn unpack(item: Item) -> i64 {
    match item {
        .Value(x) => x,
        .Empty => 0,
    }
}

fn category(n: i64) -> i64 {
    match n {
        -3..0 => 1,
        0 | 1 | ACCEPTED => 2,
        200..=299 => 3,
        x if x >= 300 => x,
        _ => -1,
    }
}

fn checked_value(n: i64) -> i64 throws i64 {
    if n < 0 { throw -n }
    n * 2
}

fn checked_outer(n: i64) -> i64 throws i64 {
    let v = checked_value(n)?
    v + 2
}

test "pattern guards fall through and scoped bindings preserve outer locals" {
    let x = 37
    with Arena.new() {
        assert score(Token.End) == -1
        assert score(Token.Single(12)) == 12
        assert score(Token.Pair(12, 30)) == 18
        assert score(Token.Pair(30, 12)) == 42
        assert unpack(Item.Empty) == 0
        assert unpack(Item.Value(42)) == 42
        let selected = match Item.Value(5) { .Value(x) => x, _ => 0 }
        assert selected + x == 42
    }
}

test "literal, constant, range and alternative patterns preserve source order" {
    assert category(-4) == -1
    assert category(-3) == 1
    assert category(0) == 2
    assert category(202) == 2
    assert category(299) == 3
    assert category(300) == 300
    assert 202 is 200..=202
    assert !(202 is 200..202)
    let verb = str.concat("HE", "AD")
    assert verb is "GET" | VERB
    let allowed = match verb { "POST" => false, VERB => true, _ => false }
    assert allowed
}

test "conditions evaluate each scrutinee once even across alternatives and guards" {
    probes = 0
    var hits = 0
    while probe() is 1 | 2..=3 { hits += 1 }
    assert hits == 3 && probes == 4
    if probe() is 0 | 5 { hits += 1 }
    assert hits == 4 && probes == 5
    let selected = match probe() {
        n if n == 7 => 0,
        n if n == 6 => n,
        _ => -1,
    }
    assert selected == 6 && probes == 6
}

test "if pattern bindings reach later guards and the true branch only" {
    probes = 0
    let n = 7
    with Arena.new() {
        let hit = if Item.Value(30 + probe()) is .Value(n) && n > 30 { n } else { -1 }
        assert hit == 31 && probes == 1
        let miss = if Item.Value(20) is .Value(n) && n > 30 { -1 } else { n }
        assert miss == 7 && n == 7
        if Item.Empty is .Value(n) && probe() == n { assert false }
        assert probes == 1 && n == 7
    }
}

test "chained pattern bindings stay inside a short-circuit expression" {
    let n = 7
    with Arena.new() {
        let ok = Token.Pair(12, 30) is .Pair(a, b) && Item.Value(a + b) is .Value(n) && n == 42
        assert ok && n == 7
        if Item.Value(42) is .Value(n) || false { assert n == 7 }
    }
}

test "while refreshes pattern bindings once per condition and restores outer locals" {
    probes = 0
    let n = 42
    var total = 0
    with Arena.new() {
        while Item.Value(probe()) is .Value(n) && n <= 3 {
            total += n
        }
        assert total == 6 && probes == 4 && n == 42
    }
}

test "tuple destructuring skips wildcards and preserves field kinds" {
    let (label, _, n, yes) = ("answer", 7, 41, true)
    let (a, (_, b)) = (1, (2, 3))
    assert str.eq(label, "answer")
    assert yes && n + a == 42 && b == 3
}

test "catch joins normal and error paths without leaking the error binding" {
    let code = 100
    let a = checked_outer(-40) catch code => code + 2
    let b = checked_outer(20) catch _ => -1
    assert a == 42 && b == 42 && code == 100
    let c = handle checked_outer(20) catch _ => -1
    assert c == 42
}

test "each deterministic handler starts with a fresh virtual clock" {
    with task.deterministic(seed: 17) {
        assert Clock.now() == 0
        task.sleep(41)
        assert Clock.now() == 41
    }
    with task.deterministic(seed: 29) {
        assert Clock.now() == 0
    }
}

fn bool_result(n: i64) -> bool throws i64 {
    if n < 0 { throw -n }
    n > 0
}

fn bool_status(n: i64) -> i64 {
    let ok = bool_result(n) catch code => { return code }
    if ok { return 1 }
    0
}

test "a boolean result preserves the full thrown error" {
    assert bool_status(-42) == 42
    assert bool_status(1) == 1
    assert bool_status(0) == 0
}

fn decimal_result(n: i64) -> f32 throws i64 {
    if n < 0 { throw 4294967338 }
    1.5
}

fn decimal_status(n: i64) -> i64 {
    let value = decimal_result(n) catch code => { return code }
    if value == 1.5 { return 1 }
    0
}

test "a narrow floating result preserves the full thrown error" {
    assert decimal_status(-1) == 4294967338
    assert decimal_status(1) == 1
}
