#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct Node {
    struct Node *left;
    struct Node *right;
} Node;

static Node *make_tree(int64_t depth) {
    if (depth <= 0) return NULL;
    Node *n = (Node *)malloc(sizeof(Node));
    n->left = make_tree(depth - 1);
    n->right = make_tree(depth - 1);
    return n;
}

static int64_t check_tree(const Node *n) {
    if (!n) return 1;
    return 1 + check_tree(n->left) + check_tree(n->right);
}

static void free_tree(Node *n) {
    if (!n) return;
    free_tree(n->left);
    free_tree(n->right);
    free(n);
}

int main(void) {
    const int64_t min_depth = 4;
    const int64_t max_depth = 18;
    int64_t total = 0;

    Node *stretch = make_tree(max_depth + 1);
    total += check_tree(stretch);
    free_tree(stretch);

    Node *long_lived = make_tree(max_depth);

    for (int64_t depth = min_depth; depth <= max_depth; depth += 2) {
        int64_t iters = 1LL << (max_depth - depth + min_depth);
        int64_t check = 0;
        for (int64_t i = 0; i < iters; i++) {
            Node *t = make_tree(depth);
            check += check_tree(t);
            free_tree(t);
        }
        total += check;
    }

    total += check_tree(long_lived);
    free_tree(long_lived);
    printf("%lld\n", (long long)total);
    return 0;
}
