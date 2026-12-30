use bumpalo::Bump;

struct Node<'a> {
    left: Option<&'a Node<'a>>,
    right: Option<&'a Node<'a>>,
}

fn make_tree<'a>(arena: &'a Bump, depth: i64) -> Option<&'a Node<'a>> {
    if depth <= 0 {
        None
    } else {
        let left = make_tree(arena, depth - 1);
        let right = make_tree(arena, depth - 1);
        Some(arena.alloc(Node { left, right }))
    }
}

fn check_tree(t: Option<&Node<'_>>) -> i64 {
    match t {
        None => 1,
        Some(n) => 1 + check_tree(n.left) + check_tree(n.right),
    }
}

fn main() {
    let min_depth: i64 = 4;
    let max_depth: i64 = 18;
    let mut total: i64 = 0;

    {
        let arena = Bump::new();
        let stretch = make_tree(&arena, max_depth + 1);
        total += check_tree(stretch);
    }

    {
        let long_arena = Bump::new();
        let long_lived = make_tree(&long_arena, max_depth);

        let mut depth = min_depth;
        while depth <= max_depth {
            let iters = 1i64 << (max_depth - depth + min_depth);
            let mut sum = 0i64;
            for _ in 0..iters {
                let arena = Bump::new();
                let t = make_tree(&arena, depth);
                sum += check_tree(t);
            }
            total += sum;
            depth += 2;
        }
        total += check_tree(long_lived);
    }

    println!("{}", total);
}
