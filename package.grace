Package {
    name: "grace"
    version: "0.2.12"
    entry: "compiler/main.grace"
    caps: [.Stdio, .FsRead, .FsWrite]
    test_caps: [.FsRead, .FsWrite, .Clock, .Async, .Db]
    deps: {
        "std": Dep { source: .Std, caps: [] }
    }
}
