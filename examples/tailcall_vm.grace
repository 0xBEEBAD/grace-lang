// examples/tailcall_vm.grace — Guaranteed constant-stack tail calls (`become`)
// compiling to LLVM `musttail call fastcc` for millions of iterations in O(1) stack!

pub fn sum_tail(n: i64, acc: i64) -> i64 {
    if n <= 0 {
        return acc
    }
    become sum_tail(n - 1, acc + n)
}

pub fn main() -> i64 {
    // 5,000,000 recursive tail calls — would blow any OS stack without `become`!
    let total = sum_tail(5_000_000, 0)
    assert total == 12_500_002_500_000
    println(total)
    0
}

test "tail-recursive sum runs cleanly in O(1) stack" {
    assert sum_tail(10_000, 0) == 50_005_000
}
