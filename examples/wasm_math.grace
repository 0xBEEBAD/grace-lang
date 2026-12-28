// examples/wasm_math.grace — Pure Grace compiled directly to standalone WebAssembly (.wasm)

pub fn fib(n: i64) -> i64 {
    var a: i64 = 0
    var b: i64 = 1
    var i: i64 = 0
    while i < n {
        let next = a + b
        a = b
        b = next
        i += 1
    }
    a
}

pub fn gcd(a: i64, b: i64) -> i64 {
    var x = a
    var y = b
    while y != 0 {
        let r = x % y
        x = y
        y = r
    }
    x
}

pub fn factorial(n: i64) -> i64 {
    if n <= 1 {
        1
    } else {
        n * factorial(n - 1)
    }
}

test "math functions verify identically in VM and Wasm32" {
    assert fib(10) == 55
    assert fib(30) == 832040
    assert gcd(48, 18) == 6
    assert factorial(10) == 3628800
}
