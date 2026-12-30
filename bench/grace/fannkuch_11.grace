// bench/grace/fannkuch_11.grace — Benchmarks Game Fannkuch-Redux (N = 11)
// Tests iterative permutation generation, small-array prefix reversals, and tight loops.

fn fannkuch(n: i64) -> i64 {
    var perm = Vec[i64].zeroed(n)
    var perm1 = Vec[i64].zeroed(n)
    var count = Vec[i64].zeroed(n)
    for i in 0..n {
        perm1[i] = i
    }

    var max_flips: i64 = 0
    var checksum: i64 = 0
    var perm_count: i64 = 0
    var r: i64 = n

    while true {
        while r != 1 {
            count[r - 1] = r
            r -= 1
        }
        for i in 0..n {
            perm[i] = perm1[i]
        }
        var flips: i64 = 0
        var k: i64 = perm[0]
        while k != 0 {
            var lo: i64 = 0
            var hi: i64 = k
            while lo < hi {
                let tmp = perm[lo]
                perm[lo] = perm[hi]
                perm[hi] = tmp
                lo += 1
                hi -= 1
            }
            flips += 1
            k = perm[0]
        }
        if flips > max_flips {
            max_flips = flips
        }
        if (perm_count & 1) == 0 {
            checksum += flips
        } else {
            checksum -= flips
        }
        perm_count += 1

        while true {
            if r == n {
                return checksum * 1000 + max_flips
            }
            let p0 = perm1[0]
            var i: i64 = 0
            while i < r {
                perm1[i] = perm1[i + 1]
                i += 1
            }
            perm1[r] = p0
            count[r] -= 1
            if count[r] > 0 {
                break
            }
            r += 1
        }
    }
    0
}

pub fn main() -> i64 {
    println(fannkuch(11))
    0
}
