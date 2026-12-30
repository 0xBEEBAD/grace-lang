// tests/std_collections_ext_tests.grace — Exhaustive Correctness & Stress Tests for `std.collections_ext`.

use std.str
use std.collections_ext.{BTreeMap, BTreeSet, LruCache, RingBuf, BloomFilter, DynBitSet}

// Deterministic SplitMix64-based PRNG for reproducible stress tests
fn next_rng(state: i64) -> i64 {
    var z = state + -7046029254386353131
    z = (z ^ ((z >> 30) & 0x3FFFFFFFF)) * -4658895280553007687
    z = (z ^ ((z >> 27) & 0x1FFFFFFFFF)) * -7723592293110705685
    z ^ ((z >> 31) & 0x1FFFFFFFF)
}

fn shuffle_vec(mut v: Vec[i64], seed: i64) {
    let n = v.len()
    var rng = seed
    var i = n - 1
    while i > 0 {
        rng = next_rng(rng)
        var r = rng & 0x7FFFFFFFFFFFFFFF
        let j = r % (i + 1)
        let tmp = v[i]
        v[i] = v[j]
        v[j] = tmp
        i -= 1
    }
}

// ---------------------------------------------------------------------------
// 1. BTreeMap Basic, Edge Cases & 5,000-Key Shuffled Insert/Query/Wave-Delete Stress
// ---------------------------------------------------------------------------

test "BTreeMap: empty, single, update, negative keys, bounds & clear" {
    var m = BTreeMap.new()
    assert m.is_empty()
    assert m.len() == 0
    assert !m.contains(0)
    assert m.get_or(42, -999) == -999
    assert !m.remove(42)
    assert m.min_key() == 0
    assert m.max_key() == 0
    assert m.min_val() == 0
    assert m.max_val() == 0
    assert m.lower_bound_key(0) == -1
    assert m.keys().len() == 0
    assert m.values().len() == 0
    assert m.range_keys(0, 100).len() == 0
    assert m.verify_invariants()

    // Insert single element, update it, remove it
    assert m.insert(10, 100)
    assert !m.is_empty()
    assert m.len() == 1
    assert m.contains(10)
    assert m.get_or(10, -1) == 100
    assert m.min_key() == 10
    assert m.max_key() == 10
    assert m.min_val() == 100
    assert m.max_val() == 100
    assert m.lower_bound_key(5) == 10
    assert m.lower_bound_key(10) == 10
    assert m.lower_bound_key(11) == -1
    assert m.verify_invariants()

    // Updating existing key returns false and updates value
    assert !m.insert(10, 250)
    assert m.len() == 1
    assert m.get_or(10, -1) == 250
    assert m.min_val() == 250
    assert m.max_val() == 250

    // Remove only key -> back to empty
    assert m.remove(10)
    assert m.is_empty()
    assert m.len() == 0
    assert !m.contains(10)
    assert m.verify_invariants()

    // Negative and wide-range keys
    assert m.insert(-1000000000, -1)
    assert m.insert(-50, 50)
    assert m.insert(0, 1000)
    assert m.insert(777, 7770)
    assert m.insert(900000000000, 99)
    assert m.len() == 5
    assert m.min_key() == -1000000000
    assert m.min_val() == -1
    assert m.max_key() == 900000000000
    assert m.max_val() == 99
    assert m.lower_bound_key(-2000000000) == -1000000000
    assert m.lower_bound_key(-999999999) == -50
    assert m.lower_bound_key(-50) == -50
    assert m.lower_bound_key(-49) == 0
    assert m.lower_bound_key(1) == 777
    assert m.lower_bound_key(778) == 900000000000
    assert m.lower_bound_key(900000000001) == -1
    assert m.verify_invariants()

    // Inverted range returns empty
    assert m.range_keys(100, -100).len() == 0

    m.clear()
    assert m.is_empty()
    assert m.len() == 0
    assert !m.contains(0)
    assert m.verify_invariants()
}

test "BTreeMap: monotonic ascending & descending insert/delete + root collapse edge cases" {
    var m = BTreeMap.new()
    let n: i64 = 1500

    // Ascending inserts force rightmost splits across 3 levels
    var i: i64 = 0
    while i < n {
        assert m.insert(i * 3, i * 11 + 7)
        i += 1
    }
    assert m.len() == n
    assert m.verify_invariants()
    assert m.min_key() == 0
    assert m.max_key() == (n - 1) * 3

    // Overwrite all keys (including internal promoted medians!) -> returns false, len unchanged
    i = 0
    while i < n {
        assert !m.insert(i * 3, i * 13 + 5)
        i += 1
    }
    assert m.len() == n
    assert m.verify_invariants()

    // Deleting non-existent keys must preserve invariants (including 1-key root merge case)
    i = 0
    while i < 200 {
        assert !m.remove(i * 3 + 1)
        assert !m.remove(i * 3 + 2)
        i += 1
    }
    assert m.len() == n
    assert m.verify_invariants()

    // Ascending deletes force continuous borrow-from-right & merge-with-right
    i = 0
    while i < n {
        assert m.get_or(i * 3, -1) == i * 13 + 5
        assert m.remove(i * 3)
        assert !m.remove(i * 3)
        if (i % 150) == 0 {
            assert m.verify_invariants()
        }
        i += 1
    }
    assert m.is_empty()
    assert m.len() == 0
    assert m.verify_invariants()

    // Descending inserts (reusing freed node pool!) & descending deletes (borrow-from-left / merge-left)
    i = n - 1
    while i >= 0 {
        assert m.insert(i * 2 - 1000, i)
        i -= 1
    }
    assert m.len() == n
    assert m.verify_invariants()

    i = n - 1
    while i >= 0 {
        assert m.remove(i * 2 - 1000)
        if (i % 150) == 0 {
            assert m.verify_invariants()
        }
        i -= 1
    }
    assert m.is_empty()
    assert m.verify_invariants()
}

test "BTreeMap: 5,000 shuffled keys insert, query, range_keys & wave-by-wave delete stress" {
    let total: i64 = 5000
    var order = Vec[i64].with_capacity(total)
    var i: i64 = 0
    while i < total {
        order.push(i)
        i += 1
    }
    shuffle_vec(mut order, 123456789)

    var m = BTreeMap.new()
    var alive = Vec[i64].zeroed(total)

    // Insert all 5,000 shuffled keys (keys are k * 5 - 12500, values are k * 97 + 3)
    i = 0
    while i < total {
        let k = order[i]
        let key = k * 5 - 12500
        let val = k * 97 + 3
        assert m.insert(key, val)
        alive[k] = 1
        i += 1
    }
    assert m.len() == total
    assert m.verify_invariants()
    assert m.min_key() == -12500
    assert m.min_val() == 3
    assert m.max_key() == (total - 1) * 5 - 12500
    assert m.max_val() == (total - 1) * 97 + 3

    // Query every single inserted key and gaps between keys
    i = 0
    while i < total {
        let key = i * 5 - 12500
        assert m.contains(key)
        assert m.get_or(key, -1) == i * 97 + 3
        assert !m.contains(key + 2)
        assert m.get_or(key + 2, -777) == -777
        assert m.lower_bound_key(key) == key
        assert m.lower_bound_key(key - 2) == key
        i += 1
    }
    assert m.lower_bound_key((total - 1) * 5 - 12500 + 1) == -1

    // Verify full sorted keys() and values()
    let ks = m.keys()
    let vs = m.values()
    assert ks.len() == total
    assert vs.len() == total
    i = 0
    while i < total {
        assert ks[i] == i * 5 - 12500
        assert vs[i] == i * 97 + 3
        i += 1
    }

    // Exhaustive range_keys tests across boundary alignments
    let r1 = m.range_keys(-10000, -9000) // indices 500..=700 -> 201 keys
    assert r1.len() == 201
    assert r1[0] == -10000
    assert r1[200] == -9000
    i = 1
    while i < r1.len() {
        assert r1[i] == r1[i - 1] + 5
        i += 1
    }

    // Non-aligned range endpoints
    let r2 = m.range_keys(-12499, -12481) // keys -12495, -12490, -12485 -> 3 keys
    assert r2.len() == 3
    assert r2[0] == -12495
    assert r2[1] == -12490
    assert r2[2] == -12485

    // Exact single-key range
    let r3 = m.range_keys(0, 0)
    assert r3.len() == 1
    assert r3[0] == 0

    // Empty gap range
    let r4 = m.range_keys(1, 4)
    assert r4.len() == 0

    // Full-range query
    let r5 = m.range_keys(-999999, 999999)
    assert r5.len() == total

    // Create an independent shuffled deletion order
    var del_order = Vec[i64].with_capacity(total)
    i = 0
    while i < total {
        del_order.push(i)
        i += 1
    }
    shuffle_vec(mut del_order, 987654321)

    // Delete in 5 waves (1000, 1000, 1500, 1400, 100) and verify strict invariants,
    // exact count, sorted order, min/max, contains, and range_keys after EVERY wave!
    var wave_ends = Vec[i64].new()
    wave_ends.push(1000)
    wave_ends.push(2000)
    wave_ends.push(3500)
    wave_ends.push(4900)
    wave_ends.push(5000)

    var pos: i64 = 0
    var w: i64 = 0
    while w < wave_ends.len() {
        let target = wave_ends[w]
        while pos < target {
            let k = del_order[pos]
            let key = k * 5 - 12500
            assert m.remove(key)
            assert !m.remove(key)
            alive[k] = 0
            pos += 1
        }
        let expected_rem = total - target
        assert m.len() == expected_rem
        assert m.verify_invariants()

        let cur_keys = m.keys()
        let cur_vals = m.values()
        assert cur_keys.len() == expected_rem
        assert cur_vals.len() == expected_rem

        // Check strict ascending order and exact match against ground-truth `alive` bitmap
        var cursor: i64 = 0
        var first_alive: i64 = -1
        var last_alive: i64 = -1
        var range_lo: i64 = -5000
        var range_hi: i64 = 2500
        var expected_range = Vec[i64].new()

        i = 0
        while i < total {
            let key = i * 5 - 12500
            if alive[i] != 0 {
                assert m.contains(key)
                assert m.get_or(key, -1) == i * 97 + 3
                assert cur_keys[cursor] == key
                assert cur_vals[cursor] == i * 97 + 3
                if cursor > 0 {
                    assert cur_keys[cursor] > cur_keys[cursor - 1]
                }
                if first_alive < 0 {
                    first_alive = i
                }
                last_alive = i
                if key >= range_lo && key <= range_hi {
                    expected_range.push(key)
                }
                cursor += 1
            } else {
                assert !m.contains(key)
                assert m.get_or(key, -555) == -555
            }
            i += 1
        }
        assert cursor == expected_rem

        if expected_rem > 0 {
            assert m.min_key() == first_alive * 5 - 12500
            assert m.min_val() == first_alive * 97 + 3
            assert m.max_key() == last_alive * 5 - 12500
            assert m.max_val() == last_alive * 97 + 3
        } else {
            assert m.is_empty()
        }

        // Cross-check range_keys against ground truth
        let actual_range = m.range_keys(range_lo, range_hi)
        assert actual_range.len() == expected_range.len()
        i = 0
        while i < expected_range.len() {
            assert actual_range[i] == expected_range[i]
            i += 1
        }

        w += 1
    }

    // Re-insert 500 keys after emptying to confirm free_nodes reuse works cleanly
    i = 0
    while i < 500 {
        assert m.insert(i * 7, i)
        i += 1
    }
    assert m.len() == 500
    assert m.verify_invariants()
}

// ---------------------------------------------------------------------------
// 2. BTreeSet Tests
// ---------------------------------------------------------------------------

test "BTreeSet: insert, dedup, remove, min/max, range, to_vec & clear" {
    var s = BTreeSet.new()
    assert s.is_empty()
    assert s.len() == 0

    var i: i64 = 0
    while i < 300 {
        let key = ((i * 73) % 300) * 10 - 1500
        assert s.insert(key)
        assert !s.insert(key) // duplicate
        i += 1
    }
    assert s.len() == 300
    assert !s.is_empty()
    assert s.min() == -1500
    assert s.max() == 1490

    let all = s.to_vec()
    assert all.len() == 300
    i = 0
    while i < 300 {
        assert all[i] == i * 10 - 1500
        i += 1
    }

    let sub = s.range(-100, 100)
    assert sub.len() == 21
    assert sub[0] == -100
    assert sub[20] == 100

    // Remove all even multiples of 20
    i = 0
    while i < 300 {
        if (i & 1) == 0 {
            assert s.remove(i * 10 - 1500)
            assert !s.contains(i * 10 - 1500)
        }
        i += 1
    }
    assert s.len() == 150
    assert s.min() == -1490
    assert s.max() == 1490
    let sub2 = s.range(-50, 50)
    // Remaining keys are i*10 - 1500 for odd i: -50 (i=145), -30, -10, 10, 30, 50 (i=155)
    assert sub2.len() == 6
    assert sub2[0] == -50
    assert sub2[1] == -30
    assert sub2[2] == -10
    assert sub2[3] == 10
    assert sub2[4] == 30
    assert sub2[5] == 50
    s.clear()
    assert s.is_empty()
    assert s.len() == 0
}

// ---------------------------------------------------------------------------
// 3. LruCache Tests (Eviction Order, Peek vs Get, Remove/Free-List, Edge Capacities, Stress)
// ---------------------------------------------------------------------------

test "LruCache: exact eviction order, peek_or vs get_or, remove, cap=0/1 & stress" {
    // Capacity 0 edge case
    var c0 = LruCache.new(0)
    assert c0.capacity() == 0
    assert c0.len() == 0
    c0.put(1, 100)
    assert c0.len() == 0
    assert !c0.contains(1)
    assert c0.get_or(1, -1) == -1

    // Capacity 1 edge case
    var c1 = LruCache.new(1)
    assert c1.capacity() == 1
    c1.put(10, 100)
    assert c1.len() == 1
    assert c1.get_or(10, -1) == 100
    c1.put(20, 200)
    assert c1.len() == 1
    assert !c1.contains(10)
    assert c1.peek_or(20, -1) == 200
    assert c1.remove(20)
    assert c1.len() == 0
    c1.put(30, 300) // reuses free_list slot
    assert c1.len() == 1
    assert c1.get_or(30, -1) == 300

    // Exact LRU eviction order with capacity 3
    var c = LruCache.new(3)
    c.put(1, 10) // order MRU->LRU: [1]
    c.put(2, 20) // [2, 1]
    c.put(3, 30) // [3, 2, 1]
    assert c.len() == 3

    // peek_or must NOT promote 1
    assert c.peek_or(1, -1) == 10
    assert c.peek_or(999, -7) == -7

    // Insert 4 -> must evict 1 (since peek_or didn't promote 1!)
    c.put(4, 40) // [4, 3, 2]
    assert c.len() == 3
    assert !c.contains(1)
    assert c.contains(2)
    assert c.contains(3)
    assert c.contains(4)

    // get_or(2) MUST promote 2 to MRU head -> [2, 4, 3]
    assert c.get_or(2, -1) == 20
    c.put(5, 50) // evicts 3 -> [5, 2, 4]
    assert !c.contains(3)
    assert c.contains(2)
    assert c.contains(4)
    assert c.contains(5)

    // Updating existing key 4 promotes 4 to MRU -> [4, 5, 2]
    c.put(4, 444)
    assert c.peek_or(4, -1) == 444
    c.put(6, 60) // evicts 2 -> [6, 4, 5]
    assert !c.contains(2)
    assert c.contains(4)
    assert c.contains(5)
    assert c.contains(6)

    // Remove middle element 4 -> [6, 5], free_list gets 1 slot
    assert c.remove(4)
    assert !c.remove(4)
    assert c.len() == 2
    assert !c.contains(4)

    // Insert 7 (reuses freed slot) -> [7, 6, 5], then 8 evicts 5 -> [8, 7, 6]
    c.put(7, 70)
    assert c.len() == 3
    c.put(8, 80)
    assert !c.contains(5)
    assert c.contains(6)
    assert c.contains(7)
    assert c.contains(8)

    c.clear()
    assert c.len() == 0
    assert c.is_empty()
    assert !c.contains(8)

    // High-churn stress test: capacity 128, 20,000 mixed puts/gets/peeks/removes
    var sc = LruCache.new(128)
    var rng: i64 = 424242
    var step: i64 = 0
    while step < 20000 {
        rng = next_rng(rng)
        let k = (rng & 0x7FFFFFFFFFFFFFFF) % 256
        let op = step % 5
        if op == 0 || op == 1 {
            sc.put(k, k * 10 + 1)
        } else if op == 2 {
            let v = sc.get_or(k, -1)
            if v != -1 {
                assert v == k * 10 + 1
            }
        } else if op == 3 {
            let v = sc.peek_or(k, -1)
            if v != -1 {
                assert v == k * 10 + 1
            }
        } else {
            let _ = sc.remove(k)
        }
        assert sc.len() <= 128
        step += 1
    }
    // Verify every key still present has its exact value
    var k: i64 = 0
    var seen: i64 = 0
    while k < 256 {
        if sc.contains(k) {
            assert sc.peek_or(k, -1) == k * 10 + 1
            seen += 1
        }
        k += 1
    }
    assert seen == sc.len()
}

// ---------------------------------------------------------------------------
// 4. RingBuf Tests (Power-of-2 Rounding, Wrap-Around, Double-Ended, Random Access, Grow)
// ---------------------------------------------------------------------------

test "RingBuf: power-of-2 capacity, wrap-around, get/set, push/pop both ends & auto-grow" {
    // Power-of-2 rounding
    var r0 = RingBuf.with_capacity(5)
    assert r0.capacity() == 8
    assert r0.is_empty()
    assert !r0.is_full()
    assert r0.len() == 0

    // Fill exactly to capacity 8
    var i: i64 = 0
    while i < 8 {
        r0.push_back(i * 10)
        i += 1
    }
    assert r0.len() == 8
    assert r0.is_full()
    assert !r0.is_empty()
    assert !r0.try_push_back(999)
    assert !r0.try_push_front(999)
    assert r0.peek_front() == 0
    assert r0.peek_back() == 70

    // Heavy wrap-around without reallocating (1,000 cycles across mask 7!)
    var next_v: i64 = 80
    i = 0
    while i < 1000 {
        let popped = r0.pop_front()
        assert popped == i * 10
        assert !r0.is_full()
        r0.push_back(next_v)
        assert r0.is_full()
        assert r0.capacity() == 8 // zero reallocation!
        next_v += 10
        i += 1
    }
    // Logical contents must now be [10000, 10010, ..., 10070]
    i = 0
    while i < 8 {
        assert r0.get(i) == (1000 + i) * 10
        i += 1
    }
    // Random-access set while wrapped around
    r0.set(3, -333)
    assert r0.get(3) == -333
    r0.set(3, 10030)

    // Now trigger auto-grow WHILE wrapped around (head != 0)!
    r0.push_back(10080)
    assert r0.capacity() == 16
    assert r0.len() == 9
    assert !r0.is_full()
    i = 0
    while i < 9 {
        assert r0.get(i) == (1000 + i) * 10
        i += 1
    }

    // Push front across wrap boundary & grow again
    r0.push_front(9990)
    r0.push_front(9980)
    assert r0.len() == 11
    assert r0.peek_front() == 9980
    assert r0.peek_back() == 10080
    assert r0.pop_front() == 9980
    assert r0.pop_back() == 10080
    assert r0.len() == 9

    // Drain completely
    while !r0.is_empty() {
        let _ = r0.pop_front()
    }
    assert r0.len() == 0
    assert r0.pop_front() == 0
    assert r0.pop_back() == 0

    // Push front wrap-around stress with multiple doublings from cap=2
    var r2 = RingBuf.with_capacity(2)
    assert r2.capacity() == 2
    i = 0
    while i < 500 {
        r2.push_front(i)
        i += 1
    }
    assert r2.len() == 500
    assert r2.capacity() == 512
    i = 0
    while i < 500 {
        assert r2.get(i) == 499 - i
        i += 1
    }
    i = 0
    while i < 500 {
        assert r2.pop_back() == i
        i += 1
    }
    assert r2.is_empty()

    r2.push_back(42)
    r2.clear()
    assert r2.is_empty()
    assert r2.len() == 0
}

// ---------------------------------------------------------------------------
// 5. BloomFilter Tests (Zero False Negatives, Low FP Rate < 2%, i64 & str, Clear)
// ---------------------------------------------------------------------------

test "BloomFilter: optimal k, zero false negatives & low false-positive rate (<2%)" {
    let n_items: i64 = 5000
    var bf = BloomFilter.new(n_items, 10)
    assert bf.bit_count() >= n_items * 10
    assert bf.hash_count() == 7 // round(10 * ln(2)) = 7

    // Insert 5,000 integers
    var i: i64 = 0
    while i < n_items {
        bf.insert_i64(i * 17 - 50000)
        i += 1
    }

    // 100% zero false negatives check
    i = 0
    while i < n_items {
        assert bf.might_contain_i64(i * 17 - 50000)
        i += 1
    }

    // Query 10,000 completely disjoint integers -> FP rate should be ~0.82%, strictly < 2% (< 200)
    var fp_i64: i64 = 0
    i = 0
    while i < 10000 {
        if bf.might_contain_i64(10000000 + i * 31) {
            fp_i64 += 1
        }
        i += 1
    }
    assert fp_i64 < 200

    // Clear resets everything cleanly
    bf.clear()
    var after_clear_hits: i64 = 0
    i = 0
    while i < 500 {
        if bf.might_contain_i64(i * 17 - 50000) {
            after_clear_hits += 1
        }
        i += 1
    }
    assert after_clear_hits == 0

    // String BloomFilter test (2,000 inserted strings, 5,000 disjoint probe strings)
    var bfs = BloomFilter.new(2000, 12)
    assert bfs.hash_count() == 8 // round(12 * ln(2)) = 8
    i = 0
    while i < 2000 {
        let s = str.concat("grace-key-", str.from_i64(i))
        bfs.insert_str(s)
        i += 1
    }
    // Zero false negatives on strings
    i = 0
    while i < 2000 {
        let s = str.concat("grace-key-", str.from_i64(i))
        assert bfs.might_contain_str(s)
        i += 1
    }
    // False positive rate on 5,000 unseen strings (expected ~0.31%, assert strictly < 2% i.e. < 100)
    var fp_str: i64 = 0
    i = 0
    while i < 5000 {
        let s = str.concat("other-probe-", str.from_i64(i))
        if bfs.might_contain_str(s) {
            fp_str += 1
        }
        i += 1
    }
    assert fp_str < 100
}

// ---------------------------------------------------------------------------
// 6. DynBitSet Tests (Dynamic Resize, popcnt/ctz/clz, Tail Masking & Complete Set Algebra)
// ---------------------------------------------------------------------------

test "DynBitSet: set/clear/toggle, bit 63 boundary, next_set/prev_set, resize & set algebra" {
    var b = DynBitSet.new(70)
    assert b.bit_len() == 70
    assert b.count() == 0
    assert b.next_set(0) == -1
    assert b.prev_set(69) == -1
    assert b.to_vec_ones().len() == 0

    // Exercise word boundaries: 0, 1, 62, 63, 64, 69
    b.set(0)
    b.set(1)
    b.set(62)
    b.set(63)
    b.set(64)
    b.set(69)
    assert b.count() == 6
    assert b.test(0)
    assert b.test(63)
    assert b.test(64)
    assert b.test(69)
    assert !b.test(61)
    assert !b.test(70)
    assert !b.test(-1)

    // next_set forward scan across word boundary (63 -> 64)
    assert b.next_set(-10) == 0
    assert b.next_set(0) == 0
    assert b.next_set(1) == 1
    assert b.next_set(2) == 62
    assert b.next_set(63) == 63
    assert b.next_set(64) == 64
    assert b.next_set(65) == 69
    assert b.next_set(70) == -1

    // prev_set backward scan across word boundary (64 -> 63)
    assert b.prev_set(999) == 69
    assert b.prev_set(69) == 69
    assert b.prev_set(68) == 64
    assert b.prev_set(64) == 64
    assert b.prev_set(63) == 63
    assert b.prev_set(62) == 62
    assert b.prev_set(61) == 1
    assert b.prev_set(0) == 0
    assert b.prev_set(-1) == -1

    // to_vec_ones exact output
    let ones = b.to_vec_ones()
    assert ones.len() == 6
    assert ones[0] == 0
    assert ones[1] == 1
    assert ones[2] == 62
    assert ones[3] == 63
    assert ones[4] == 64
    assert ones[5] == 69

    // Toggle & clear
    b.toggle(63)
    assert !b.test(63)
    assert b.count() == 5
    b.toggle(63)
    assert b.test(63)
    b.clear(1)
    assert !b.test(1)
    assert b.count() == 5

    // Invert must respect nbits = 70 (tail bits 70..127 MUST remain 0!)
    b.invert()
    assert b.count() == 70 - 5
    assert !b.test(0)
    assert b.test(1)
    assert !b.test(69)
    assert b.prev_set(100) == 68
    assert b.next_set(69) == -1

    // Shrink resize within word (70 -> 65) and across words (65 -> 30)
    // Remember: before invert(), {0, 62, 63, 64, 69} were set -> after invert(), {1..61, 65..68} are set!
    b.resize(65)
    assert b.bit_len() == 65
    assert !b.test(65)
    assert !b.test(68)
    assert b.prev_set(100) == 61 // bits 62, 63, 64 were cleared by invert, and 65..68 truncated!

    b.resize(30)
    assert b.bit_len() == 30
    assert b.count() == 29 // bits 1..29 all set, bit 0 clear
    assert b.prev_set(100) == 29

    // Dynamic auto-grow via set() beyond current nbits
    b.set(200)
    assert b.bit_len() == 201
    assert b.test(200)
    assert !b.test(199)
    assert b.count() == 30
    assert b.prev_set(500) == 200
    assert b.next_set(30) == 200

    b.clear_all()
    assert b.count() == 0
    assert b.bit_len() == 201

    // Complete set algebra: union, intersect, xor, difference (including mismatched sizes!)
    var x = DynBitSet.new(100)
    var y = DynBitSet.new(200)
    // x = multiples of 3 in [0..100)
    var i: i64 = 0
    while i < 100 {
        if (i % 3) == 0 { x.set(i) }
        i += 1
    }
    // y = multiples of 5 in [0..200)
    i = 0
    while i < 200 {
        if (i % 5) == 0 { y.set(i) }
        i += 1
    }

    // Union (grows x from 100 to 200!)
    var u = DynBitSet.new(100)
    u.union_with(x)
    u.union_with(y)
    assert u.bit_len() == 200
    i = 0
    while i < 200 {
        let in_x = i < 100 && (i % 3) == 0
        let in_y = (i % 5) == 0
        assert u.test(i) == (in_x || in_y)
        i += 1
    }

    // Intersection (y is larger than x; also test larger &= smaller)
    var inter = DynBitSet.new(200)
    inter.union_with(y)
    inter.intersect_with(x) // bits 100..199 MUST become 0!
    i = 0
    while i < 200 {
        let expected = i < 100 && (i % 15) == 0
        assert inter.test(i) == expected
        i += 1
    }
    assert inter.count() == 7 // 0, 15, 30, 45, 60, 75, 90

    // XOR (symmetric difference)
    var xr = DynBitSet.new(100)
    xr.union_with(x)
    xr.xor_with(y)
    assert xr.bit_len() == 200
    i = 0
    while i < 200 {
        let in_x = i < 100 && (i % 3) == 0
        let in_y = (i % 5) == 0
        assert xr.test(i) == (in_x != in_y)
        i += 1
    }

    // Difference: x \ y
    var diff = DynBitSet.new(100)
    diff.union_with(x)
    diff.difference_with(y)
    i = 0
    while i < 100 {
        let expected = (i % 3) == 0 && (i % 5) != 0
        assert diff.test(i) == expected
        i += 1
    }

    // Verify original operands x and y were never mutated or consumed
    assert x.bit_len() == 100
    assert y.bit_len() == 200
    assert x.count() == 34
    assert y.count() == 40
}

test "Edge cases: i64 MIN/MAX in BTreeMap, RingBuf cap=1 & mixed ops, BloomFilter UTF-8 & pow2, DynBitSet 0/63/64/65" {
    // BTreeMap extreme i64 boundaries
    let i64_min: i64 = -9223372036854775807 - 1
    let i64_max: i64 = 9223372036854775807
    var bm = BTreeMap.new()
    assert bm.insert(i64_max, 1)
    assert bm.insert(i64_min, 2)
    assert bm.insert(0, 3)
    assert bm.insert(-1, 4)
    assert bm.min_key() == i64_min
    assert bm.min_val() == 2
    assert bm.max_key() == i64_max
    assert bm.max_val() == 1
    assert bm.lower_bound_key(i64_min) == i64_min
    assert bm.lower_bound_key(i64_min + 1) == -1
    assert bm.lower_bound_key(1) == i64_max
    let all_ext = bm.range_keys(i64_min, i64_max)
    assert all_ext.len() == 4
    assert all_ext[0] == i64_min
    assert all_ext[1] == -1
    assert all_ext[2] == 0
    assert all_ext[3] == i64_max
    assert bm.verify_invariants()
    assert bm.remove(i64_min)
    assert bm.remove(i64_max)
    assert bm.len() == 2
    assert bm.verify_invariants()

    // BTreeMap 3,000 interleaved random insert/update/delete ops verified against ground-truth array
    var rm = BTreeMap.new()
    var ref_present = Vec[i64].zeroed(600)
    var ref_val = Vec[i64].zeroed(600)
    var ref_count: i64 = 0
    var rng: i64 = 7777777
    var step: i64 = 0
    while step < 3000 {
        rng = next_rng(rng)
        let k = (rng & 0x7FFFFFFFFFFFFFFF) % 600
        rng = next_rng(rng)
        let op = (rng & 0x7FFFFFFFFFFFFFFF) % 3
        let key = k - 300
        if op == 0 || op == 1 {
            let v = step * 3 + k
            let is_new = rm.insert(key, v)
            if ref_present[k] == 0 {
                assert is_new
                ref_present[k] = 1
                ref_count += 1
            } else {
                assert !is_new
            }
            ref_val[k] = v
        } else {
            let was = rm.remove(key)
            if ref_present[k] != 0 {
                assert was
                ref_present[k] = 0
                ref_count -= 1
            } else {
                assert !was
            }
        }
        assert rm.len() == ref_count
        if (step % 300) == 0 {
            assert rm.verify_invariants()
        }
        step += 1
    }
    assert rm.verify_invariants()
    var idx: i64 = 0
    while idx < 600 {
        let key = idx - 300
        if ref_present[idx] != 0 {
            assert rm.contains(key)
            assert rm.get_or(key, -999999) == ref_val[idx]
        } else {
            assert !rm.contains(key)
        }
        idx += 1
    }

    // RingBuf cap=0, cap=1, cap=16 (exact pow2), and mixed front/back operations
    var rb0 = RingBuf.with_capacity(0)
    assert rb0.capacity() == 1
    assert rb0.is_empty()
    rb0.push_back(77)
    assert rb0.is_full()
    assert rb0.peek_front() == 77
    assert rb0.peek_back() == 77
    rb0.push_front(66) // grows 1 -> 2
    assert rb0.capacity() == 2
    assert rb0.get(0) == 66
    assert rb0.get(1) == 77

    var rb16 = RingBuf.with_capacity(16)
    assert rb16.capacity() == 16
    var rbd = RingBuf.new()
    assert rbd.capacity() == 16
    var k: i64 = 0
    while k < 100 {
        rbd.push_back(k)
        rbd.push_front(-k - 1)
        k += 1
    }
    assert rbd.len() == 200
    assert rbd.peek_front() == -100
    assert rbd.peek_back() == 99
    k = 0
    while k < 100 {
        assert rbd.pop_front() == -100 + k
        assert rbd.pop_back() == 99 - k
        k += 1
    }
    assert rbd.is_empty()

    // BloomFilter edge sizes (0, power-of-2 bit count), UTF-8 strings, extreme i64s
    var bf0 = BloomFilter.new(0, 0)
    assert bf0.bit_count() >= 64
    assert bf0.hash_count() >= 1
    bf0.insert_i64(i64_min)
    bf0.insert_i64(i64_max)
    bf0.insert_i64(0)
    bf0.insert_str("")
    bf0.insert_str("Grace UTF-8 ✓")
    assert bf0.might_contain_i64(i64_min)
    assert bf0.might_contain_i64(i64_max)
    assert bf0.might_contain_i64(0)
    assert bf0.might_contain_str("")
    assert bf0.might_contain_str("Grace UTF-8 ✓")

    var bfp2 = BloomFilter.new(1024, 10)
    var pi: i64 = 0
    while pi < 1024 {
        bfp2.insert_i64(pi)
        pi += 1
    }
    pi = 0
    while pi < 1024 {
        assert bfp2.might_contain_i64(pi)
        pi += 1
    }
    var fp_p2: i64 = 0
    pi = 0
    while pi < 2000 {
        if bfp2.might_contain_i64(500000 + pi) {
            fp_p2 += 1
        }
        pi += 1
    }
    assert fp_p2 < 40 // < 2%

    // DynBitSet 0, 63, 64, 65 boundary lengths & auto-grow via toggle()
    var db0 = DynBitSet.new(0)
    assert db0.bit_len() == 0
    assert db0.count() == 0
    assert db0.next_set(0) == -1
    assert db0.prev_set(0) == -1
    db0.invert()
    assert db0.count() == 0
    db0.toggle(129) // auto-grow to 130
    assert db0.bit_len() == 130
    assert db0.test(129)
    assert db0.count() == 1
    db0.resize(0)
    assert db0.bit_len() == 0
    assert db0.count() == 0

    var db64 = DynBitSet.new(64)
    db64.invert()
    assert db64.count() == 64
    assert db64.next_set(63) == 63
    assert db64.prev_set(63) == 63
    assert db64.next_set(64) == -1

    var db63 = DynBitSet.new(63)
    db63.invert()
    assert db63.count() == 63
    assert !db63.test(63)
    assert db63.prev_set(63) == 62

    var db65 = DynBitSet.new(65)
    db65.invert()
    assert db65.count() == 65
    assert db65.test(64)
    assert !db65.test(65)
    assert db65.prev_set(127) == 64
}
