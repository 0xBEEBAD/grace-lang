#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

typedef struct Node {
    struct Node *left;
    struct Node *right;
} Node;

typedef struct Slab {
    struct Slab *next;
    uint8_t *buf;
} Slab;

typedef struct Arena {
    Slab *slabs;
    uint8_t *cur;
    uint8_t *end;
    int64_t next_cap;
} Arena;

static void arena_init(Arena *a) {
    a->slabs = NULL;
    a->cur = NULL;
    a->end = NULL;
    a->next_cap = 4096;
}

static Node *arena_alloc(Arena *a) {
    if (a->cur + sizeof(Node) <= a->end) {
        Node *n = (Node *)a->cur;
        a->cur += sizeof(Node);
        return n;
    }
    int64_t cap = a->next_cap;
    Slab *s = (Slab *)malloc(sizeof(Slab));
    s->buf = (uint8_t *)malloc((size_t)cap);
    s->next = a->slabs;
    a->slabs = s;
    a->cur = s->buf + sizeof(Node);
    a->end = s->buf + cap;
    if (a->next_cap < 4194304) a->next_cap *= 2;
    return (Node *)s->buf;
}

static void arena_free(Arena *a) {
    Slab *s = a->slabs;
    while (s) {
        Slab *n = s->next;
        free(s->buf);
        free(s);
        s = n;
    }
}

static Node *make_tree(Arena *a, int64_t depth) {
    if (depth <= 0) return NULL;
    Node *l = make_tree(a, depth - 1);
    Node *r = make_tree(a, depth - 1);
    Node *n = arena_alloc(a);
    n->left = l;
    n->right = r;
    return n;
}

static int64_t check_tree(const Node *n) {
    if (!n) return 1;
    return 1 + check_tree(n->left) + check_tree(n->right);
}

int main(void) {
    const int64_t min_depth = 4;
    const int64_t max_depth = 18;
    int64_t total = 0;

    Arena stretch_arena;
    arena_init(&stretch_arena);
    Node *stretch = make_tree(&stretch_arena, max_depth + 1);
    total += check_tree(stretch);
    arena_free(&stretch_arena);

    Arena long_arena;
    arena_init(&long_arena);
    Node *long_lived = make_tree(&long_arena, max_depth);

    for (int64_t depth = min_depth; depth <= max_depth; depth += 2) {
        int64_t iters = 1LL << (max_depth - depth + min_depth);
        int64_t check = 0;
        for (int64_t i = 0; i < iters; i++) {
            Arena a;
            arena_init(&a);
            Node *t = make_tree(&a, depth);
            check += check_tree(t);
            arena_free(&a);
        }
        total += check;
    }

    total += check_tree(long_lived);
    arena_free(&long_arena);
    printf("%lld\n", (long long)total);
    return 0;
}
