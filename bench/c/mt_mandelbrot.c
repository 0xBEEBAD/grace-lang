#include <pthread.h>
#include <stdint.h>
#include <stdio.h>

typedef struct {
    int64_t y_start;
    int64_t y_end;
    int64_t y_step;
    int64_t result;
} StripArg;

static int64_t mandel_rows(int64_t y_start, int64_t y_end, int64_t y_step) {
    const double scale = 1.0 / 4000.0;
    const int64_t bytes_per_row = 500;
    int64_t strip_sum = 0;
    for (int64_t y = y_start; y < y_end; y += y_step) {
        double ci = (double)(y * 2 - 4000) * scale;
        int64_t row_hash = (y + 1) & 2147483647;
        int64_t row_bits = 0;
        for (int64_t xb = 0; xb < bytes_per_row; xb++) {
            int64_t x0 = xb * 8;
            int64_t byte_acc = 0;
            for (int64_t b = 0; b < 8; b++) {
                double cr = (double)((x0 + b) * 2 - 6000) * scale;
                double zr = 0.0;
                double zi = 0.0;
                double zr2 = 0.0;
                double zi2 = 0.0;
                int64_t in_set = 1;
                for (int64_t it = 0; it < 50; it++) {
                    double t = zr * zi;
                    zi = (t + t) + ci;
                    zr = (zr2 - zi2) + cr;
                    zr2 = zr * zr;
                    zi2 = zi * zi;
                    if (zr2 + zi2 > 4.0) {
                        in_set = 0;
                        break;
                    }
                }
                byte_acc = (byte_acc << 1) | in_set;
                row_bits += in_set;
            }
            row_hash = (row_hash * 131 + byte_acc) & 2147483647;
        }
        strip_sum += (row_hash << 12) + row_bits;
    }
    return strip_sum;
}

static void *worker(void *arg) {
    StripArg *a = (StripArg *)arg;
    a->result = mandel_rows(a->y_start, a->y_end, a->y_step);
    return NULL;
}

int main(void) {
    pthread_t threads[8];
    StripArg args[8];
    for (int i = 0; i < 8; i++) {
        args[i].y_start = (int64_t)i;
        args[i].y_end = 4000;
        args[i].y_step = 8;
        args[i].result = 0;
        if (pthread_create(&threads[i], NULL, worker, &args[i]) != 0) {
            return 1;
        }
    }
    int64_t total = 0;
    for (int i = 0; i < 8; i++) {
        pthread_join(threads[i], NULL);
        total += args[i].result;
    }
    printf("%lld\n", (long long)total);
    return 0;
}
