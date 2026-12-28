Package {
    name: "grace_workspace"
    version: "0.1.0"
    entry: "examples/deterministic_sim.grace"
    caps: [.Stdio]
    test_caps: [.FsRead, .FsWrite, .Clock, .Async, .Db]
    deps: {
        "std": Dep { source: .Std, caps: [] }
    }
}
