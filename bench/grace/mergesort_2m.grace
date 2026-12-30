// bench/grace/mergesort_2m.grace — Bottom-Up Iterative Merge Sort on 2,000,000 i64 elements
// Tests sequential streaming, branch prediction, ping-pong scratch buffer reuse & exact checksum.

fn merge_pass(src: Vec[i64], mut dst: Vec[i64], n: i64, width: i64) {
    var left: i64 = 0
    while left < n {
        var mid = left + width
        if mid > n { mid = n }
        var right = left + width * 2
        if right > n { right = n }
        var i = left
        var j = mid
        var k = left
        while i < mid && j < right {
            let vi = src[i]
            let vj = src[j]
            if vi <= vj {
                dst[k] = vi
                i += 1
            } else {
                dst[k] = vj
                j += 1
            }
            k += 1
        }
        while i < mid {
            dst[k] = src[i]
            i += 1
            k += 1
        }
        while j < right {
            dst[k] = src[j]
            j += 1
            k += 1
        }
        left += width * 2
    }
}

pub fn main() -> i64 {
    let n: i64 = 2_000_000
    var a = Vec.with_capacity(n)
    var state: i64 = 42
    for _ in 0..n {
        state = (state * 1103515245 + 12345) & 2147483647
        a.push(state)
    }
    var b = Vec.zeroed(n)

    var width: i64 = 1
    var src_is_a: bool = true
    while width < n {
        if src_is_a {
            merge_pass(a, mut b, n, width)
        } else {
            merge_pass(b, mut a, n, width)
        }
        src_is_a = !src_is_a
        width = width * 2
    }

    var checksum: i64 = 0
    if src_is_a {
        for i in 0..n {
            if i > 0 && a[i - 1] > a[i] { return 2 }
            checksum = (checksum * 31 + a[i]) & 2147483647
        }
    } else {
        for i in 0..n {
            if i > 0 && b[i - 1] > b[i] { return 2 }
            checksum = (checksum * 31 + b[i]) & 2147483647
        }
    }
    println(checksum)
    0
}
