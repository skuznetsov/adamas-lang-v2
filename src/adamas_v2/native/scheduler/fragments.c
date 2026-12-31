/* Four outcome words, the row flag, then a pointer-free continuation.
 * The position also saves the initialized extent of the same pool buffer.
 * Counts are diagnostics only. They never size a read or index the pool. */
enum { FR_NEXT = 5, FR_STATE, FR_RAW, FR_SEPARATOR, AD_FRAGMENT_WORDS };
enum { FR_RESTORE = 256 };

static void ad_fragment_start(ad_task *t, int dst, int separator, int next, int extent)
{
    int32_t *out = &t->v[dst];
    out[0] = AD_RECORD_ITEM;
    out[FR_NEXT] = next;
    out[FR_STATE] = out[FR_RAW] = 0;
    out[FR_SEPARATOR] = separator;
    t->read_count = extent;
}

static void ad_fragment_save(ad_task *t, int dst, int slot)
{
    for (int i = 0; i < 4; ++i) t->v[slot + i] = t->v[dst + FR_NEXT + i];
    t->v[slot + 4] = t->read_count;
    t->read_count = 0;
}

static void ad_fragment_resume(ad_task *t, int dst, int slot)
{
    t->v[dst] = AD_RECORD_ITEM;
    for (int i = 0; i < 4; ++i) t->v[dst + FR_NEXT + i] = t->v[slot + i];
    t->read_count = t->v[slot + 4];
}

static int ad_fragment_count(int raw, int extra)
{
    return extra > INT32_MAX - raw ? INT32_MAX : raw + extra;
}

/* The scanner is the read's successor even when the descriptor parks.
 * A pending external CR is counted only once its meaning is known. */
static void ad_fragment_refill(ad_run *r, ad_task *t, int n, int error)
{
    int32_t *out = &t->v[t->dst];
    if (error) {
        out[0] = AD_RECORD_ERROR;
        out[1] = AD_CSV_FAILED; /* Shared with RecordError::Failed. */
        out[2] = error;
        out[3] = ad_fragment_count(out[FR_RAW], out[FR_STATE] == AD_CSV_CR);
    } else {
        t->read_count = n;
        out[FR_NEXT] = n ? 0 : -1;
    }
    t->io_id = -1;
    ad_wake(r, t);
}

static int ad_fragment_item(int32_t *out, int base, int length, int last, int row)
{
    out[0] = AD_RECORD_ITEM;
    out[1] = base;
    out[2] = length;
    out[3] = last;
    out[4] = row;
    if (row) out[FR_STATE] = out[FR_RAW] = 0;
    return 1;
}

/* Decode forwards, only writing to positions already consumed. Stop at
 * each field boundary. Delay a late syntax error until any preceding
 * decoded prefix has been delivered, regardless of the read partition. */
static int ad_csv_fragment(volatile uint8_t *p, int size, int32_t *out)
{
    int base = out[FR_NEXT], i = base, len = 0;
    int state = out[FR_STATE], raw = out[FR_RAW];
    while (i < size) {
        int b = p[i], next = ad_csv_transition(state, b);
        if (next == AD_CSV_BAD) {
            if (len) break;
            return ad_csv_error(out, AD_CSV_INVALID, raw);
        }
        ++i;
        if (next == AD_CSV_ROW_END) {
            out[FR_NEXT] = i;
            return ad_fragment_item(out, base, len, 1, 1);
        }
        if (next != AD_CSV_CR) raw = ad_fragment_count(raw, 1);
        if (next == AD_CSV_START) {
            out[FR_NEXT] = i;
            out[FR_STATE] = next;
            out[FR_RAW] = raw;
            return ad_fragment_item(out, base, len, 1, 0);
        }
        if (next == AD_CSV_BARE || (next == AD_CSV_QUOTED && state != AD_CSV_START)) {
            if (base + len != i - 1) p[base + len] = (uint8_t)b;
            ++len;
        }
        state = next;
    }
    out[FR_NEXT] = i;
    out[FR_STATE] = state;
    out[FR_RAW] = raw;
    return len && ad_fragment_item(out, base, len, 0, 0);
}

static int ad_record_fragment(volatile uint8_t *p, int size, int32_t *out)
{
    int base = out[FR_NEXT], separator = out[FR_SEPARATOR];
    if (out[FR_STATE] == AD_CSV_CR) {
        if (p[base] == '\n') {
            out[FR_NEXT] = base + 1;
            return ad_fragment_item(out, base, 0, 1, 1);
        }
        /* Even a one-byte window can lend the pending CR. Keep its
         * displaced byte in the continuation until this loan ends. */
        out[FR_STATE] = FR_RESTORE + p[base];
        p[base] = '\r';
        out[FR_RAW] = ad_fragment_count(out[FR_RAW], 1);
        return ad_fragment_item(out, base, 1, 0, 0);
    }
    if (out[FR_STATE] >= FR_RESTORE) {
        p[base] = (uint8_t)(out[FR_STATE] - FR_RESTORE);
        out[FR_STATE] = 0;
    }
    int i = base, stop = separator < 0 ? '\n' : separator;
    while (i < size && p[i] != stop) ++i;
    int cr = separator < 0 && i > base && p[i - 1] == '\r';
    int len = i - base - cr;
    out[FR_NEXT] = i + (i < size);
    if (i < size) return ad_fragment_item(out, base, len, 1, 1);
    out[FR_RAW] = ad_fragment_count(out[FR_RAW], len);
    if (cr) out[FR_STATE] = AD_CSV_CR;
    return len && ad_fragment_item(out, base, len, 0, 0);
}

/* Return zero only to request one ordinary nonblocking buffer refill.
 * Resolve the buffer on every turn because task cleanup can move it. */
static int ad_fragment_scan(ad_run *r, ad_task *t, int dst)
{
    if (!ad_local(dst) || dst > AD_LOCALS - AD_FRAGMENT_WORDS || t->read_capacity < 1
#if AD_HAS_OWNED_BUFFER
        || t->owned_buffer
#endif
    ) {
        ad_fail(r, AD_INVALID, dst);
        return 1;
    }
    int32_t *out = &t->v[dst];
    if (out[0] == AD_RECORD_ERROR) return 1;
    int size = t->read_count, next = out[FR_NEXT], separator = out[FR_SEPARATOR];
    if (next < -1 || next > size || separator < AD_CSV || separator > 255) {
        ad_fail(r, AD_INVALID, next);
        return 1;
    }
    ad_slice_data(r, t, 0, size);
    if (r->error) return 1;
    volatile uint8_t *p = (uint8_t *)&r->pool + 4 * t->read_base;
    if (next == -1) {
        int raw = out[FR_RAW], state = out[FR_STATE];
        if (state == AD_CSV_QUOTED) return ad_csv_error(out, AD_CSV_UNCLOSED, raw);
        if (state == AD_CSV_CR) {
            if (separator == AD_CSV) return ad_csv_error(out, AD_CSV_INVALID, raw);
            p[0] = '\r';
            t->read_count = 1;
            return ad_fragment_item(out, 0, 1, 1, 1);
        }
        if (raw) return ad_fragment_item(out, 0, 0, 1, 1);
        out[0] = AD_RECORD_END;
        return 1;
    }
    if (next == size) return 0;
    return separator == AD_CSV ? ad_csv_fragment(p, size, out) : ad_record_fragment(p, size, out);
}
