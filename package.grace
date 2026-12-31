Package {
    name: "grace"
    version: "0.4.1"
    entry: "compiler/main.grace"
    caps: [.Stdio, .FsRead, .FsWrite]
    test_caps: [.FsRead, .FsWrite, .Clock, .Async, .Db]
    deps: {
        "std": Dep { source: .Std, caps: [] }
    }
}
