Package {
    name: "grace"
    version: "0.5.3"
    entry: "compiler/main.grace"
    caps: [.Stdio, .FsRead, .FsWrite, .NetListen]
    test_caps: [.FsRead, .FsWrite, .NetListen, .Clock, .Async, .Db]
    deps: {
        "std": Dep { source: .Std, caps: [] }
    }
}
