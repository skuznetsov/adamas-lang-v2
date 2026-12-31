/* Unsigned, little-endian base 2^32. Only the active limbs are live.
 * Decimal input needs at most 2552 bits before normalization, plus
 * one comparison bit. Float output needs fewer than 1200 bits. */
typedef struct {
    uint32_t limb[96];
    int count;
} ad_big;

static void ad_big_set(ad_big *x, uint64_t n)
{
    x->limb[0] = (uint32_t)n;
    x->limb[1] = (uint32_t)(n >> 32);
    x->count = x->limb[1] ? 2 : 1;
}

static void ad_big_copy(ad_big *dst, const ad_big *src)
{
    /* Keep the freestanding object independent of memcpy. */
    volatile uint32_t *p = dst->limb;
    for (int i = 0; i < src->count; ++i) p[i] = src->limb[i];
    dst->count = src->count;
}

/* factor is positive. Callers bound the full result before scaling. */
static void ad_big_mul(ad_big *x, uint32_t factor, uint32_t add)
{
    uint64_t carry = add;
    for (int i = 0; i < x->count; ++i) {
        carry += (uint64_t)x->limb[i] * factor;
        x->limb[i] = (uint32_t)carry;
        carry >>= 32;
    }
    if (carry) x->limb[x->count++] = (uint32_t)carry;
}

static void ad_big_shift(ad_big *x, int bits)
{
    while (bits >= 30) {
        ad_big_mul(x, 1u << 30, 0);
        bits -= 30;
    }
    if (bits) ad_big_mul(x, 1u << bits, 0);
}

static int ad_big_cmp(const ad_big *a, const ad_big *b)
{
    if (a->count != b->count) return a->count - b->count;
    for (int i = a->count - 1; i >= 0; --i) {
        if (a->limb[i] != b->limb[i]) return a->limb[i] > b->limb[i] ? 1 : -1;
    }
    return 0;
}

/* Requires a >= b. */
static void ad_big_sub(ad_big *a, const ad_big *b)
{
    uint64_t borrow = 0;
    for (int i = 0; i < a->count; ++i) {
        uint64_t diff = (uint64_t)a->limb[i] - borrow;
        if (i < b->count) diff -= b->limb[i];
        a->limb[i] = (uint32_t)diff;
        borrow = diff >> 63;
    }
    while (a->count > 1 && !a->limb[a->count - 1]) --a->count;
}
