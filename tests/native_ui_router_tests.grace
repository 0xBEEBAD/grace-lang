use std.str
use std.ui.{App, Route, Router, Signal, StrSignal}

test "route guards redirect before loading and replace screens preserve forward history" {
    let calls = Signal.new(0)
    let path = StrSignal.new("")
    let root = Route.layout("/")
        .child(Route.index())
        .child(Route.screen("/private")
            .before_load(|ctx| { ctx.redirect("/signin?next=private") })
            .loader(|ctx| {
                let _ = calls.add(1)
                ctx.set_data("private")
            }))
        .child(Route.screen("/signin"))
        .child(Route.page("/finish").presentation("replace"))
        .child(Route.screen("/next"))
    let router = Router.from_routes(root)
    router.on_change(|p| { path.set(p) })
    router.push("/private")
    assert str.eq(path.get(), "/signin")
    assert str.eq(router.query("next"), "private")
    assert calls.get() == 0
    router.push("/next")
    router.back()
    router.push("/finish")
    assert router.can_forward()
    router.forward()
    assert str.eq(router.path(), "/next")
    router.back()
    router.back()
    assert str.eq(router.path(), "/")
    assert !router.can_back()
}

test "failed candidates leave no captures in sibling views or nested 404 boundaries" {
    let root = Route.layout("/org/:id")
        .view(|_| { ui { VStack#org { Outlet } } })
        .child(Route.screen("/:id/edit"))
        .child(Route.screen("/files/*rest").view(|ctx| {
            let id = ctx.param("id")
            let rest = ctx.param("rest")
            let first = ctx.search("key")
            let missing = ctx.search_i64("bad", -1)
            ui { Text#file { "$id|$rest|$first|$missing" } }
        }))
        .child(Route.layout("/docs")
            .not_found(|ctx| {
                let id = ctx.param("id")
                ui { Text#missing { "no docs for $id" } }
            })
            .child(Route.index()))
    let router = Router.new("/org/a+b%2Fc/files/d%20e/f?key=x+y&key=ignored&bad=1x")
    router.set_root(root)
    assert str.eq(router.render_view().find_id("file").text(), "a+b/c|d e/f|x y|-1")
    router.push("/org/42/docs/missing")
    assert str.eq(router.render_view().find_id("missing").text(), "no docs for 42")
}

test "late loader completions cannot overwrite a newer request for the same URL" {
    let calls = Signal.new(0)
    let resolve = Signal.new(0)
    let root = Route.layout("/")
        .pending(|_| { ui { Text { "waiting" } } })
        .child(Route.index())
        .child(Route.screen("/item/:id")
            .stale_ms(60000)
            .loader(|ctx| {
                let attempt = calls.add(1)
                resolve.on_change(|n| {
                    if n == attempt {
                        let id = ctx.param("id")
                        let q = ctx.search("q")
                        ctx.set_data("$id/$q/$attempt")
                    }
                })
            })
            .view(|ctx| {
                let value = ctx.data()
                ui { Text { "$value" } }
            }))
    let router = Router.from_routes(root)
    router.push("/item/a?q=one#first")
    assert str.eq(router.render_view().text(), "waiting")
    router.invalidate()
    resolve.set(2)
    resolve.set(1)
    assert str.eq(router.render_view().text(), "a/one/2")
    router.push("/item/a?q=one#second")
    assert calls.get() == 2
    router.push("/item/a?q=two")
    assert calls.get() == 3
    assert str.eq(router.render_view().text(), "waiting")
    router.back()
    resolve.set(3)
    assert str.eq(router.render_view().text(), "a/one/2")
    router.forward()
    assert str.eq(router.render_view().text(), "a/two/3")
}

test "cold modal links reconstruct their parent and discover only explicit overlay paths" {
    let root = Route.layout("/")
        .child(Route.layout("/notes")
            .child(Route.index().view(|_| { ui { Text#home { "notes" } } }))
            .child(Route.screen("/edit/:id")
                .presentation("modal")
                .prerender_path("/notes/edit/demo")
                .view(|ctx| {
                    let id = ctx.param("id")
                    ui { Text#edit { "editing $id" } }
                }))
            .child(Route.screen("/:id").prerender_param("42").prerender_param("42")))
    let router = Router.new("/notes/edit/5")
    router.set_root(root)
    let tree = router.render_view()
    assert router.is_modal()
    assert str.eq(tree.find_id("home").text(), "notes")
    assert str.eq(tree.find_id("edit").text(), "editing 5")
    router.dismiss()
    assert str.eq(router.path(), "/notes")
    assert !router.can_back()
    assert router.route_count() == 3
    assert str.eq(router.route_at(0), "/notes")
    assert str.eq(router.route_at(1), "/notes/edit/demo")
    assert str.eq(router.route_at(2), "/notes/42")
}

test "SSR hydration uses stable declaration order and refreshes metadata with loader data" {
    let app = App.new("Route hydration")
    let win = app.window("Notes", 400, 300)
    let calls = Signal.new(0)
    let key = "__r:r.1|/notes/42?lang=en"
    app.set_ssr_data(key, "restored")
    let root = Route.layout("/")
        .child(Route.index())
        .child(Route.screen("/notes/:id")
            .loader(|ctx| {
                let _ = calls.add(1)
                ctx.set_data(str.concat("note ", ctx.param("id")))
            })
            .title_fn(|ctx| { str.concat("Title ", ctx.data()) })
            .view(|ctx| {
                let payload = ctx.data()
                ui { Text { "$payload" } }
            }))
    let router = Router.new("/notes/42?lang=en#body")
    router.set_root(root)
    win.mount_router(router)
    assert calls.get() == 0
    assert str.eq(router.render_view().text(), "restored")
    router.invalidate()
    assert calls.get() == 1
    let doc = win.render_ssr_document("", "")
    assert str.contains(doc, "<title>Title note 42</title>")
    assert str.contains(doc, "__r:r.1|/notes/42?lang=en")
    assert !str.contains(doc, "restored")
}

test "a failed guard renders the nearest error view without running the loader" {
    let calls = Signal.new(0)
    let root = Route.layout("/")
        .error_view(|ctx| {
            let msg = ctx.error()
            ui { Text { "$msg" } }
        })
        .child(Route.index())
        .child(Route.screen("/restricted")
            .before_load(|ctx| { ctx.set_error("denied") })
            .loader(|ctx| {
                let _ = calls.add(1)
                ctx.set_data("private")
            }))
    let router = Router.from_routes(root)
    router.push("/restricted")
    assert calls.get() == 0
    assert str.eq(router.render_view().text(), "denied")
}

test "back and forward reopen a sheet over its original background" {
    let root = Route.layout("/")
        .child(Route.index())
        .child(Route.screen("/post/:id").view(|ctx| {
            let id = ctx.param("id")
            ui { Text#post { "$id" } }
        }))
        .child(Route.screen("/share").presentation("sheet").view(|_| { ui { Text { "share" } } }))
    let router = Router.from_routes(root)
    router.push("/post/42")
    router.push("/share")
    router.push("/post/43")
    router.back()
    assert router.is_modal()
    assert str.eq(router.render_view().find_id("post").text(), "42")
    router.dismiss()
    assert str.eq(router.path(), "/post/42")
    router.forward()
    assert router.is_modal()
    assert str.eq(router.render_view().find_id("post").text(), "42")
}
