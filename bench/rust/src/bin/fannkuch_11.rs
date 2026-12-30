fn fannkuch(n: usize) -> i64 {
    let mut perm = [0usize; 11];
    let mut perm1 = [0usize; 11];
    let mut count = [0usize; 11];
    for i in 0..n {
        perm1[i] = i;
    }

    let mut max_flips: i64 = 0;
    let mut checksum: i64 = 0;
    let mut perm_count: i64 = 0;
    let mut r = n;

    loop {
        while r != 1 {
            count[r - 1] = r;
            r -= 1;
        }
        perm[..n].copy_from_slice(&perm1[..n]);
        let mut flips: i64 = 0;
        let mut k = perm[0];
        while k != 0 {
            let mut lo = 0;
            let mut hi = k;
            while lo < hi {
                perm.swap(lo, hi);
                lo += 1;
                hi -= 1;
            }
            flips += 1;
            k = perm[0];
        }
        if flips > max_flips {
            max_flips = flips;
        }
        if (perm_count & 1) == 0 {
            checksum += flips;
        } else {
            checksum -= flips;
        }
        perm_count += 1;

        loop {
            if r == n {
                return checksum * 1000 + max_flips;
            }
            let p0 = perm1[0];
            for i in 0..r {
                perm1[i] = perm1[i + 1];
            }
            perm1[r] = p0;
            count[r] -= 1;
            if count[r] > 0 {
                break;
            }
            r += 1;
        }
    }
}

fn main() {
    println!("{}", fannkuch(11));
}
