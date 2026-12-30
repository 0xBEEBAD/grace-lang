fn main() {
    let n: usize = 500_000;
    let m: usize = n * 4;
    let inf: i64 = 1_000_000_000_000_000;
    let mod_v: i64 = 1_000_000_007;

    let mut head = vec![0i32; n + 1];
    let mut edge_to = vec![0i32; m];
    let mut edge_w = vec![0i32; m];

    let mut state: i64 = 42;
    for u in 0..n {
        let base = u * 4;
        head[u] = base as i32;
        state = (state * 1103515245 + 12345) & 2147483647;
        let next_u = if u + 1 == n { 0 } else { u + 1 };
        edge_to[base] = next_u as i32;
        edge_w[base] = ((state % 1000) + 1) as i32;
        for k in 1..4 {
            state = (state * 1103515245 + 12345) & 2147483647;
            let v = (state as usize) % n;
            state = (state * 1103515245 + 12345) & 2147483647;
            let w = ((state % 1000) + 1) as i32;
            edge_to[base + k] = v as i32;
            edge_w[base + k] = w;
        }
    }
    head[n] = m as i32;

    let mut dist = vec![inf; n];
    dist[0] = 0;

    let mut hd: Vec<i64> = Vec::with_capacity(65536);
    let mut hu: Vec<i32> = Vec::with_capacity(65536);
    hd.push(0);
    hu.push(0);
    let mut hsize: usize = 1;

    while hsize > 0 {
        let d = hd[0];
        let u = hu[0] as usize;
        hsize -= 1;
        if hsize > 0 {
            let last_d = hd[hsize];
            let last_u = hu[hsize];
            let mut i: usize = 0;
            loop {
                let left = (i << 1) + 1;
                if left >= hsize {
                    break;
                }
                let mut smallest = left;
                let right = left + 1;
                if right < hsize && hd[right] < hd[left] {
                    smallest = right;
                }
                if last_d <= hd[smallest] {
                    break;
                }
                hd[i] = hd[smallest];
                hu[i] = hu[smallest];
                i = smallest;
            }
            hd[i] = last_d;
            hu[i] = last_u;
        }

        if d > dist[u] {
            continue;
        }

        let e_start = head[u] as usize;
        let e_end = head[u + 1] as usize;
        for e in e_start..e_end {
            let v = edge_to[e] as usize;
            let nd = d + edge_w[e] as i64;
            if nd < dist[v] {
                dist[v] = nd;
                let mut pos = hsize;
                hsize += 1;
                if hsize > hd.len() {
                    hd.push(nd);
                    hu.push(v as i32);
                }
                while pos > 0 {
                    let p = (pos - 1) >> 1;
                    if hd[p] <= nd {
                        break;
                    }
                    hd[pos] = hd[p];
                    hu[pos] = hu[p];
                    pos = p;
                }
                hd[pos] = nd;
                hu[pos] = v as i32;
            }
        }
    }

    let mut sum: i64 = 0;
    for &d in &dist {
        sum = (sum + d) % mod_v;
    }
    println!("{}", sum);
}
