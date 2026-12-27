// Bounded ARM64 matrix-vector product. Binary16 row-major coefficients
// stay mapped. The input, products, sums and output are all binary32.
#ifndef QWEN_HALF_ROWS_H
#define QWEN_HALF_ROWS_H
#include <arm_neon.h>
#include <stddef.h>
#include <stdint.h>

static inline void qwen_add8(const uint8_t *p, float32x4_t x, float32x4_t y,
                             float32x4_t *a, float32x4_t *b) {
    const float16x8_t w = vreinterpretq_f16_u8(vld1q_u8(p));
    *a = vfmaq_f32(*a, x, vcvt_f32_f16(vget_low_f16(w)));
    *b = vfmaq_f32(*b, y, vcvt_high_f32_f16(w));
}

static inline int qwen_half_rows(const uint8_t *storage, size_t bytes,
                                  const float *input, size_t cols,
                                  float *result, size_t rows) {
    if (!storage || !input || !result || !rows || rows > 6144 || rows % 4 ||
        !cols || cols > 3072 || cols % 8 || bytes != 2 * rows * cols) {
        return 0;
    }
    const size_t stride = 2 * cols;
    for (size_t r = 0; r < rows; r += 4) {
        const uint8_t *base = storage + stride * r;
        float32x4_t a0 = vdupq_n_f32(0), b0 = a0, a1 = a0, b1 = a0;
        float32x4_t a2 = a0, b2 = a0, a3 = a0, b3 = a0;
        for (size_t c = 0; c < cols; c += 8) {
            const float32x4_t x = vld1q_f32(input + c);
            const float32x4_t y = vld1q_f32(input + c + 4);
            const uint8_t *p = base + 2 * c;
            qwen_add8(p,              x, y, &a0, &b0);
            qwen_add8(p + stride,     x, y, &a1, &b1);
            qwen_add8(p + 2 * stride, x, y, &a2, &b2);
            qwen_add8(p + 3 * stride, x, y, &a3, &b3);
        }
        const float32x4_t t0 = vpaddq_f32(vaddq_f32(a0,b0),vaddq_f32(a1,b1));
        const float32x4_t t1 = vpaddq_f32(vaddq_f32(a2,b2),vaddq_f32(a3,b3));
        vst1q_f32(result + r,vpaddq_f32(t0,t1));
    }
    return 1;
}
#endif

// Numeric host experiment only. The serial operation owns all arithmetic.
#include <dispatch/dispatch.h>

typedef struct {
    const uint8_t *data;
    size_t size;
    const float *x;
    size_t cols;
    float *out;
    size_t rows;
    int ok[2];
} QwenSlices;

static void qwen_slice(void *context, size_t index) {
    QwenSlices *part = context;
    part->ok[index] = qwen_half_rows(part->data + index * part->size,
                                    part->size, part->x, part->cols,
                                    part->out + index * part->rows, part->rows);
}

// dispatch_apply_f waits for both disjoint output ranges before returning.
// Only the calling thread owns this stack record. No queue or data is retained.
static inline int qwen_two_slices(const uint8_t *storage, size_t bytes,
                                  const float *input, size_t cols,
                                  float *result, size_t rows) {
    if (!storage || !input || !result || rows < 1024 || rows > 6144 || rows % 8 ||
        cols < 1024 || cols > 3072 || cols % 8 || bytes != 2 * rows * cols) {
        return qwen_half_rows(storage, bytes, input, cols, result, rows);
    }
    QwenSlices halves = {storage,bytes/2,input,cols,result,rows/2,{0,0}};
    dispatch_apply_f(2, DISPATCH_APPLY_AUTO, &halves, qwen_slice);
    return halves.ok[0] && halves.ok[1];
}
