Package {
    name: "grace"
    version: "0.3.5"
    entry: "compiler/main.grace"
    caps: [.Stdio, .FsRead, .FsWrite]
    test_caps: [.FsRead, .FsWrite, .Clock, .Async, .Db]
    deps: {
        "std": Dep { source: .Std, caps: [] }
    }
}
