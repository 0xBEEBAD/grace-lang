// Browser imports for the fullstack_app smoke test. The module owns the
// event callbacks and renders each frame into the grace_js_commit arguments.
const requests = []
let html = ''
let path = ''
const memory = () => Buffer.from(e.memory.buffer)

function read(ptr) {
    const buf = memory()
    const start = Number(ptr)
    const end = buf.indexOf(0, start)
    assert(end >= start)
    return buf.toString('utf8', start, end)
}

function allocate(text) {
    const bytes = Buffer.from(text + '\0')
    const ptr = e.grace_web_alloc(BigInt(bytes.length))
    bytes.copy(memory(), Number(ptr))
    return ptr
}

const e = new WebAssembly.Instance(mod, {grace: {
    grace_js_random(ptr, length) {
        require('node:crypto').randomFillSync(memory().subarray(Number(ptr), Number(ptr + length)))
        return length
    },
    grace_js_dark() { return 1n },
    grace_js_viewport(axis) { return [960, 640, 1][axis] },
    grace_js_monotonic_ns() { return BigInt(Date.now()) * 1000000n },
    grace_js_read(key, ptr, capacity) {
        const value = read(key) === 'url' ? '/' : ''
        if (capacity) memory().write(value, Number(ptr))
        return BigInt(value.length)
    },
    grace_js_write(fd, ptr, length) {
        process.stderr.write(memory().subarray(Number(ptr), Number(ptr + length)))
        return length
    },
    grace_js_exit(status) { assert.fail('Grace exited with ' + status) },
    grace_js_commit(css, body) {
        assert(read(css).length > 0)
        html = read(body)
    },
    grace_js_meta(title) { assert(read(title).length > 0) },
    grace_js_focus() {},
    grace_js_open_url(url) { assert.fail("Unexpected external navigation to " + read(url)) },
    grace_js_history(url) { path = read(url) },
    grace_js_fetch(app, id, method, url, body) {
        assert.equal(read(method), 'POST')
        requests.push({app, id, url: read(url), args: JSON.parse(read(body))})
    }
}}).exports

function nodeIndex(id) {
    const match = html.match(new RegExp('id="' + id + '"[^>]*data-gr="([0-9]+)"'))
    assert(match, 'missing event target ' + id)
    return BigInt(match[1])
}

function click(id) {
    assert.equal(e.grace_web_click(nodeIndex(id)), 1n)
    assert.equal(e.grace_web_frame(16n), 1n)
}

function respond(method, args, data) {
    assert.equal(requests.length, 1)
    const request = requests.shift()
    assert.equal(request.url, '/_rpc/' + method)
    assert.deepEqual(request.args, args)
    const response = allocate(JSON.stringify({ok: true, data}))
    e.grace_web_fetch_done(request.app, request.id, 200n, response)
    e.grace_web_frame(16n)
}

assert(!bytes.includes('GRACE_SERVER_ONLY_SECRET_TOKEN_98765'))
assert(!bytes.includes('Shipped Grace Declarative Router'))
assert.equal(e.start(), 0n)
assert.match(html, /Loading notes/)
respond('list_notes', [], 'first note|second note')
assert.match(html, /second note/)
click('calc-btn')
respond('multiply_on_server', [7, 6], 42)
assert.match(html, /Server Calc: 42/)
const ptr = allocate('third note')
e.grace_web_input(nodeIndex('note-input'), ptr)
e.grace_web_free(ptr)
e.grace_web_frame(16n)
click('add-btn')
respond('add_note', ['third note'], 'first note|second note|third note')
assert.match(html, /third note/)
click('nav-about')
assert.equal(path, '/about')
click('nav-home')
assert.equal(path, '/')
click('nav-compose')
assert.equal(path, '/compose')
assert.match(html, /Quick Compose Sheet/)
