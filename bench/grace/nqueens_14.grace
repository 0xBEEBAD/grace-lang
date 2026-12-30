// bench/grace/nqueens_14.grace — N-Queens (N = 14) recursive bitmask backtracking
// Counts all 365,596 solutions using bitwise column and diagonal masks.

fn solve(cols: i64, diag1: i64, diag2: i64, all_ones: i64) -> i64 {
    if cols == all_ones {
        return 1
    }
    var count: i64 = 0
    var avail: i64 = all_ones ^ (cols | diag1 | diag2)
    while avail != 0 {
        let bit = avail & (-avail)
        avail = avail ^ bit
        count += solve(cols | bit, ((diag1 | bit) << 1) & all_ones, (diag2 | bit) >> 1, all_ones)
    }
    count
}

pub fn main() -> i64 {
    let all_ones: i64 = (1 << 14) - 1
    println(solve(0, 0, 0, all_ones))
    0
}
