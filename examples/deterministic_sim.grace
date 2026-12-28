// examples/deterministic_sim.grace — Deterministic concurrency that compiles & runs
// IDENTICALLY in both the VM AND native LLVM x86_64 machine code!

pub fn race_replicas() -> i64 with task.Async + Clock {
    task.race(
        { task.sleep(40.ms); 1 },
        { task.sleep(10.ms); 2 },
    )
}

pub fn main() -> i64 {
    with task.deterministic(seed: 0) {
        let winner = race_replicas()
        assert winner == 2
        assert Clock.now() == 10.ms
        println(winner)
        println(Clock.now())
        0
    }
}

test "deterministic race returns replica=2 at virtual time 10ms" {
    with task.deterministic(seed: 0) {
        assert race_replicas() == 2
        assert Clock.now() == 10.ms
    }
}
