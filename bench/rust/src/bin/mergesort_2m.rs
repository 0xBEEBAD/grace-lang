fn merge_pass(src: &[i64], dst: &mut [i64], width: usize) {
    let n = src.len();
    let mut left = 0;
    while left < n {
        let mid = (left + width).min(n);
        let right = (left + width * 2).min(n);
        let mut i = left;
        let mut j = mid;
        let mut k = left;
        while i < mid && j < right {
            let vi = src[i];
            let vj = src[j];
            if vi <= vj {
                dst[k] = vi;
                i += 1;
            } else {
                dst[k] = vj;
                j += 1;
            }
            k += 1;
        }
        while i < mid {
            dst[k] = src[i];
            i += 1;
            k += 1;
        }
        while j < right {
            dst[k] = src[j];
            j += 1;
            k += 1;
        }
        left += width * 2;
    }
}

fn main() {
    let n: usize = 2_000_000;
    let mut a = Vec::with_capacity(n);
    let mut state: i64 = 42;
    for _ in 0..n {
        state = (state.wrapping_mul(1103515245).wrapping_add(12345)) & 2147483647;
        a.push(state);
    }
    let mut b = vec![0i64; n];
    let mut width = 1;
    let mut src_is_a = true;
    while width < n {
        if src_is_a {
            merge_pass(&a, &mut b, width);
        } else {
            merge_pass(&b, &mut a, width);
        }
        src_is_a = !src_is_a;
        width *= 2;
    }
    let res = if src_is_a { &a } else { &b };
    let mut checksum: i64 = 0;
    for i in 0..n {
        if i > 0 && res[i - 1] > res[i] {
            std::process::exit(2);
        }
        checksum = (checksum.wrapping_mul(31).wrapping_add(res[i])) & 2147483647;
    }
    println!("{}", checksum);
}
