fn qsort(a: &mut [i64], mut lo: isize, mut hi: isize) {
    while lo < hi {
        let mid = lo + ((hi - lo) >> 1);
        let pivot = a[mid as usize];
        let mut i = lo;
        let mut j = hi;
        while i <= j {
            while a[i as usize] < pivot {
                i += 1;
            }
            while a[j as usize] > pivot {
                j -= 1;
            }
            if i <= j {
                a.swap(i as usize, j as usize);
                i += 1;
                j -= 1;
            }
        }
        if j - lo < hi - i {
            if lo < j {
                qsort(a, lo, j);
            }
            lo = i;
        } else {
            if i < hi {
                qsort(a, i, hi);
            }
            hi = j;
        }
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
    qsort(&mut a, 0, (n - 1) as isize);
    let mut checksum: i64 = 0;
    for i in 0..n {
        if i > 0 && a[i - 1] > a[i] {
            std::process::exit(2);
        }
        checksum = (checksum.wrapping_mul(31).wrapping_add(a[i])) & 2147483647;
    }
    println!("{}", checksum);
}
