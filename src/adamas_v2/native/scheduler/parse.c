/* ParseError ordinals follow the nominal variants in payloads.cr. */
enum { AD_PARSE_INVALID, AD_PARSE_OVERFLOW, AD_PARSE_UNDERFLOW };

static void ad_parse_error(int32_t *out, int tag, int offset)
{
    out[0] = 1;
    out[1] = tag;
    out[2] = offset;
}

static int ad_digit(uint8_t byte)
{
    return byte >= '0' && byte <= '9';
}

#if AD_PARSE_FLOAT
static int ad_big_bits(const ad_big *x)
{
    int bits = 32 * (x->count - 1);
    for (uint32_t n = x->limb[x->count - 1]; n; n >>= 1) ++bits;
    return bits;
}

/* Every positive binary64 rounding boundary has at most 768 significant
 * decimal digits. Its odd numerator is below 2^54 and its denominator at
 * most 2^1075, so the scaled integer is below 2^54 * 5^1075 < 10^768.
 * A nonzero discarded suffix can therefore only break an exact tie.
 * After range checks, scale lies in [-1091, 308]. The normalized ratio
 * and doubled remainder fit in the same fixed storage as the coefficient. */
static void ad_binary64(ad_big *a, int scale, int sticky, int negative, int n, int32_t *out)
{
    ad_big b;
    ad_big_set(&b, 1);
    ad_big *power = scale < 0 ? &b : a;
    int steps = scale < 0 ? -scale : scale;
    while (steps >= 12) {
        ad_big_mul(power, 244140625u, 0);
        steps -= 12;
    }
    while (steps-- > 0) ad_big_mul(power, 5, 0);

    int delta = ad_big_bits(a) - ad_big_bits(&b);
    int e = scale + delta;
    if (delta < 0) ad_big_shift(a, -delta);
    else ad_big_shift(&b, delta);
    if (ad_big_cmp(a, &b) < 0) {
        ad_big_mul(a, 2, 0);
        --e;
    }
    if (e > 1023) {
        ad_parse_error(out, AD_PARSE_OVERFLOW, n);
        return;
    }
    if (e < -1075) {
        ad_parse_error(out, AD_PARSE_UNDERFLOW, n);
        return;
    }

    /* 1 <= a/b < 2. Subnormals retain only the bits down to 2^-1074.
     * When e is -1075 the quotient is zero and a/b is twice the tail. */
    int count = e >= -1022 ? 53 : e + 1075;
    uint64_t m = 0;
    for (int i = 0; i < count; ++i) {
        m <<= 1;
        if (ad_big_cmp(a, &b) >= 0) {
            ad_big_sub(a, &b);
            ++m;
        }
        ad_big_mul(a, 2, 0);
    }
    int cmp = ad_big_cmp(a, &b);
    if (cmp > 0 || (cmp == 0 && (sticky || (m & 1)))) ++m;
    if (!m) {
        ad_parse_error(out, AD_PARSE_UNDERFLOW, n);
        return;
    }
    /* Include the implicit bit in the addition so rounding may carry
     * into a new exponent, including the smallest normal and infinity. */
    if (e >= -1022) m += (uint64_t)(e + 1022) << 52;
    if (m >= UINT64_C(0x7ff0000000000000)) {
        ad_parse_error(out, AD_PARSE_OVERFLOW, n);
        return;
    }
    m |= (uint64_t)negative << 63;
    out[0] = 0;
    out[1] = (int32_t)m;
    out[2] = (int32_t)(m >> 32);
}

static void ad_parse_float(const uint8_t *s, int n, int i, int negative, int32_t *out)
{
    ad_big a;
    ad_big_set(&a, 0);
    int leading = 0, kept = 0, sticky = 0, integral = 0;
    for (int part = 0; part < 2; ++part) {
        int start = i;
        while (i < n && ad_digit(s[i])) {
            int digit = s[i++] - '0';
            if (!kept && !digit) ++leading;
            else if (kept < 768) {
                ad_big_mul(&a, 10, digit);
                ++kept;
            } else if (digit) sticky = 1;
        }
        if (i == start) {
            ad_parse_error(out, AD_PARSE_INVALID, i);
            return;
        }
        if (part) break;
        integral = i - start;
        if (i == n || s[i] != '.') break;
        ++i;
    }
    int64_t exponent = 0;
    if (i < n && (s[i] == 'e' || s[i] == 'E')) {
        ++i;
        int minus = i < n && s[i] == '-';
        if (minus || (i < n && s[i] == '+')) ++i;
        if (i == n || !ad_digit(s[i])) {
            ad_parse_error(out, AD_PARSE_INVALID, i);
            return;
        }
        while (i < n && ad_digit(s[i])) {
            /* Beyond this point even an INT32_MAX-byte mantissa cannot
             * cancel the exponent. Still validate the entire suffix. */
            if (exponent < INT64_C(10000000000)) exponent = exponent * 10 + (s[i] - '0');
            ++i;
        }
        if (minus) exponent = -exponent;
    }
    if (i != n) {
        ad_parse_error(out, AD_PARSE_INVALID, i);
        return;
    }
    if (!kept) {
        /* Scheduled equality uses canonical words for zero. */
        out[0] = out[1] = out[2] = 0;
        return;
    }
    int64_t order = exponent + integral - leading - 1;
    if (order > 308) {
        ad_parse_error(out, AD_PARSE_OVERFLOW, n);
        return;
    }
    if (order < -324) {
        ad_parse_error(out, AD_PARSE_UNDERFLOW, n);
        return;
    }
    ad_binary64(&a, (int)order + 1 - kept, sticky, negative, n, out);
}
#endif

static void ad_parse_number(const uint8_t *s, int n, int floating, int32_t *out)
{
    int negative = n && s[0] == '-';
    int i = negative || (n && s[0] == '+');
#if AD_PARSE_FLOAT
    if (floating) {
        ad_parse_float(s, n, i, negative, out);
        return;
    }
#endif
    if (i == n) {
        ad_parse_error(out, AD_PARSE_INVALID, i);
        return;
    }
    uint32_t magnitude = 0, limit = 2147483647u + negative;
    int overflow = -1;
    for (; i < n; ++i) {
        if (!ad_digit(s[i])) {
            ad_parse_error(out, AD_PARSE_INVALID, i);
            return;
        }
        uint32_t digit = s[i] - '0';
        if (overflow >= 0) continue;
        if (magnitude > (limit - digit) / 10) overflow = i;
        else magnitude = magnitude * 10 + digit;
    }
    if (overflow >= 0) {
        ad_parse_error(out, AD_PARSE_OVERFLOW, overflow);
        return;
    }
    out[0] = out[2] = 0;
    out[1] = (int32_t)(negative ? 0u - magnitude : magnitude);
}

/* On AArch64 LLVM 22 may reuse the entry canary at a second tail
 * exit. Keep a single checked return visible to the Linux ELF proof. */
#if defined(__linux__) && defined(__aarch64__) && AD_NO_ALLOC
#define AD_PARSE_DISPATCH __attribute__((disable_tail_calls))
#else
#define AD_PARSE_DISPATCH
#endif

#if AD_HAS_READ_BUFFER
/* Resolve the view for this turn only. Validate against the initialized
 * prefix before adding offsets, including null plus zero at the C ABI. */
AD_PARSE_DISPATCH static void ad_parse_slice(ad_run *r, ad_task *t, int base, int size, int floating, int dst)
{
    if (!ad_local(dst) || dst > AD_LOCALS - 3 || base < 0 || base > t->read_count ||
        size < 0 || size > t->read_count - base) {
        ad_fail(r, AD_INVALID, base);
        return;
    }
#if AD_BORROWED_INPUT
    const uint8_t *p = r->input;
#else
    if (t->read_count > t->read_capacity) {
        ad_fail(r, AD_INVALID, size);
        return;
    }
    const uint8_t *p;
#if AD_HAS_OWNED_BUFFER
    if (t->owned_buffer) p = t->owned_buffer;
    else
#endif
    {
        if (t->read_capacity > 4096 || t->read_base < AD_POOL_WORDS - r->read_words ||
            t->read_base > AD_POOL_WORDS - (t->read_capacity + 3) / 4) {
            ad_fail(r, AD_INVALID, t->read_base);
            return;
        }
        p = (const uint8_t *)&r->pool + 4 * t->read_base;
    }
#endif
    ad_parse_number(size ? p + base : NULL, size, floating, &t->v[dst]);
}
#endif
