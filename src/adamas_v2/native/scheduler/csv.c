enum { AD_CSV = -2 };
enum { AD_CSV_START, AD_CSV_BARE, AD_CSV_QUOTED, AD_CSV_CLOSE, AD_CSV_CR,
       AD_CSV_ROW_END, AD_CSV_BAD };
enum { AD_CSV_TOO_LONG, AD_CSV_FAILED, AD_CSV_INVALID, AD_CSV_UNCLOSED };

static int ad_csv_error(int32_t *out, int tag, int at)
{
    out[0] = AD_RECORD_ERROR;
    out[1] = tag;
    out[2] = at;
    out[3] = 0;
    return 1;
}

/* Whole rows and fragments share the grammar. START after a byte means
 * a field ended. QUOTED carries data except on the opening quote. */
static int ad_csv_transition(int state, int b)
{
    if (state == AD_CSV_QUOTED) return b == '"' ? AD_CSV_CLOSE : AD_CSV_QUOTED;
    if (b == '\n') return AD_CSV_ROW_END;
    if (state == AD_CSV_CR) return AD_CSV_BAD;
    if (b == '\r') return AD_CSV_CR;
    if (b == ',') return AD_CSV_START;
    if (b == '"') return state == AD_CSV_BARE ? AD_CSV_BAD : AD_CSV_QUOTED;
    return state == AD_CSV_CLOSE ? AD_CSV_BAD : AD_CSV_BARE;
}

#if AD_HAS_CSV
/* Use the record reader's four outcome words. During a partial read
 * out[1] identifies CSV and out[2] holds the state at the next byte.
 * After validation the same words hold the unconsumed row extent.
 *
 * Validate a complete row before exposing even its first field. The
 * scanned prefix can move to index zero for a refill. Offsets reported
 * to callers are always relative to the start of this logical row. */
static int ad_csv_scan(const uint8_t *data, int base, int scan, int size, int32_t *out)
{
    int state = scan == base ? AD_CSV_START : out[2];
    for (int i = scan; i < size; ++i) {
        int next = ad_csv_transition(state, data[i]);
        if (next == AD_CSV_ROW_END) {
            out[0] = AD_RECORD_ITEM;
            out[1] = base;
            out[2] = i - base - (state == AD_CSV_CR);
            out[3] = i + 1;
            return 1;
        }
        if (next == AD_CSV_BAD)
            return ad_csv_error(out, AD_CSV_INVALID, i - base - (state == AD_CSV_CR));
        state = next;
    }
    out[2] = state;
    return 0;
}

/* EOF or one byte of lookahead beyond a full buffer. A quoted newline
 * counts against capacity. Only an external terminator is free. */
static int ad_csv_tail(ad_task *t, const uint8_t *data, int n, int32_t *out)
{
    int state = out[2], have = t->have;
    if (state == AD_CSV_CR) {
        if (!n || *data != '\n') return ad_csv_error(out, AD_CSV_INVALID, have - 1);
        --have;
    } else if (!n) {
        if (state == AD_CSV_QUOTED) return ad_csv_error(out, AD_CSV_UNCLOSED, have);
    } else if (state != AD_CSV_QUOTED && *data == '\r') {
        ++t->have;
        out[2] = AD_CSV_CR;
        return 0;
    } else if (state == AD_CSV_QUOTED || *data != '\n') {
        return ad_csv_error(out, AD_CSV_TOO_LONG, t->read_capacity);
    }
    out[0] = n || have ? AD_RECORD_ITEM : AD_RECORD_END;
    out[1] = 0;
    out[2] = have;
    out[3] = n ? t->read_capacity : -1;
    return 1;
}

/* Decode only the current field. Doubled quotes compact towards the
 * start of that field. Earlier loans and prefetched rows stay intact.
 * Advancing the cursor before yielding also makes break resumable. */
static int ad_csv_field(ad_run *r, ad_task *t, int cursor, int dst)
{
    if (!ad_local(cursor) || cursor >= AD_LOCALS - 1 || !ad_local(dst) || dst >= AD_LOCALS - 1) {
        ad_fail(r, AD_INVALID, cursor);
        return 0;
    }
    int base = t->v[cursor], size = t->v[cursor + 1];
    if (size == -1) return 0;
    const uint8_t *p = ad_slice_data(r, t, base, size);
    if (r->error) return 0;
    int i = 0, start = 0, len = 0;
    if (size && p[0] == '"') {
        volatile uint8_t *bytes = (uint8_t *)&r->pool + 4 * t->read_base + base;
        start = i = 1;
        for (;;) {
            if (i == size) {
                ad_fail(r, AD_INVALID, base);
                return 0;
            }
            uint8_t b = p[i++];
            if (b == '"') {
                if (i == size || p[i] != '"') break;
                ++i;
            }
            if (start + len != i - 1) bytes[start + len] = b;
            ++len;
        }
    } else {
        while (i < size && p[i] != ',') ++i;
        len = i;
    }
    t->v[dst] = base + start;
    t->v[dst + 1] = len;
    if (i == size) {
        t->v[cursor + 1] = -1;
    } else {
        t->v[cursor] = base + i + 1;
        t->v[cursor + 1] = size - i - 1;
    }
    return 1;
}
#endif
