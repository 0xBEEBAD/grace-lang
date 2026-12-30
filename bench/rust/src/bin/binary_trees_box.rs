enum Tree {
    Leaf,
    Node(Box<Tree>, Box<Tree>),
}

fn make_tree(depth: i64) -> Tree {
    if depth <= 0 {
        Tree::Leaf
    } else {
        Tree::Node(Box::new(make_tree(depth - 1)), Box::new(make_tree(depth - 1)))
    }
}

fn check_tree(t: &Tree) -> i64 {
    match t {
        Tree::Leaf => 1,
        Tree::Node(l, r) => 1 + check_tree(l) + check_tree(r),
    }
}

fn main() {
    let min_depth: i64 = 4;
    let max_depth: i64 = 18;
    let mut total: i64 = 0;

    {
        let stretch = make_tree(max_depth + 1);
        total += check_tree(&stretch);
    }

    let long_lived = make_tree(max_depth);
    let mut depth = min_depth;
    while depth <= max_depth {
        let iters = 1i64 << (max_depth - depth + min_depth);
        let mut sum = 0i64;
        for _ in 0..iters {
            let t = make_tree(depth);
            sum += check_tree(&t);
        }
        total += sum;
        depth += 2;
    }
    total += check_tree(&long_lived);
    println!("{}", total);
}
