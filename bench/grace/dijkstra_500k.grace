// bench/grace/dijkstra_500k.grace — Single-Source Shortest Paths (500k nodes, 2M edges)
// CSR sparse directed graph + binary min-heap priority queue with lazy deletion.

pub fn main() -> i64 {
    let n: i64 = 500_000
    let m: i64 = n * 4
    let inf: i64 = 1_000_000_000_000_000
    let mod_v: i64 = 1_000_000_007

    var head = Vec[i32].zeroed(n + 1)
    var edge_to = Vec[i32].zeroed(m)
    var edge_w = Vec[i32].zeroed(m)

    var state: i64 = 42
    for u in 0..n {
        let base = u * 4
        head[u] = base
        state = (state * 1103515245 + 12345) & 2147483647
        var next_u = u + 1
        if next_u == n { next_u = 0 }
        edge_to[base] = next_u
        edge_w[base] = (state % 1000) + 1
        for k in 1..4 {
            state = (state * 1103515245 + 12345) & 2147483647
            let v = state % n
            state = (state * 1103515245 + 12345) & 2147483647
            let w = (state % 1000) + 1
            edge_to[base + k] = v
            edge_w[base + k] = w
        }
    }
    head[n] = m

    var dist = Vec[i64].zeroed(n)
    for i in 1..n {
        dist[i] = inf
    }
    dist[0] = 0

    var hd = Vec[i64].with_capacity(65536)
    var hu = Vec[i32].with_capacity(65536)
    hd.push(0)
    hu.push(0)
    var hsize: i64 = 1

    while hsize > 0 {
        let d = hd[0]
        let u = hu[0]
        hsize -= 1
        if hsize > 0 {
            let last_d = hd[hsize]
            let last_u = hu[hsize]
            var i: i64 = 0
            while true {
                let left = (i << 1) + 1
                if left >= hsize { break }
                var smallest = left
                let right = left + 1
                if right < hsize && hd[right] < hd[left] {
                    smallest = right
                }
                if last_d <= hd[smallest] { break }
                hd[i] = hd[smallest]
                hu[i] = hu[smallest]
                i = smallest
            }
            hd[i] = last_d
            hu[i] = last_u
        }

        if d > dist[u] {
            continue
        }

        let e_start = head[u]
        let e_end = head[u + 1]
        var e = e_start
        while e < e_end {
            let v = edge_to[e]
            let nd = d + edge_w[e]
            if nd < dist[v] {
                dist[v] = nd
                var pos = hsize
                hsize += 1
                if hsize > hd.len() {
                    hd.push(nd)
                    hu.push(v)
                }
                while pos > 0 {
                    let p = (pos - 1) >> 1
                    if hd[p] <= nd { break }
                    hd[pos] = hd[p]
                    hu[pos] = hu[p]
                    pos = p
                }
                hd[pos] = nd
                hu[pos] = v
            }
            e += 1
        }
    }

    var sum: i64 = 0
    for i in 0..n {
        sum = (sum + dist[i]) % mod_v
    }
    println(sum)
    0
}
